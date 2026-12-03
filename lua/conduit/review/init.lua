--- Review of agent edits. Most agents (Claude, Codex) write files themselves, so
--- edits can't be held back for approval. Instead each file's content is saved
--- before the agent first touches it (its baseline), and the difference between
--- that and the file now is shown as hunks to accept or reject: accepting moves
--- the baseline forward, rejecting puts the baseline's lines back.
local config = require("conduit.config")
local fs = require("conduit.fs")
local history = require("conduit.history")
local review_lines = require("conduit.review.lines")

local M = {}

---A change between the baseline and the current text, as `vim.text.diff` indices.
---@class conduit.ReviewHunk
---@field old_start integer 1-based first baseline line; with `old_count` 0, the line the new lines follow
---@field old_count integer
---@field new_start integer 1-based first current line; with `new_count` 0, the line the removed lines followed
---@field new_count integer

---Who made a change: a session handler and one of its tool calls.
---@class conduit.ReviewSource
---@field handler conduit.SessionHandler
---@field id string Tool call id, or "inline" for inline replies

---@class conduit.ReviewFile
---@field path string Canonical path
---@field existed boolean Whether the file existed before the agent touched it
---@field baseline string[] Lines before the agent's edits (accepted hunks included)
---@field eol boolean The baseline ended with a newline
---@field exists boolean Whether the file exists now
---@field hunks conduit.ReviewHunk[]
---@field pending table<string, true> Running tool calls that touch the file, by key
---@field sources table<string, conduit.ReviewSource> Tool calls that touched the file, by key
---@field conflict? boolean The agent changed the file on disk under unsaved changes in its buffer
---@field gone? boolean The file was deleted on disk while its buffer is loaded
---@field original string[] The baseline when the file was first snapshotted (accepting doesn't move it)
---@field history_id? string The file's entry in the history
---@field outcomes table<string, true> What was done to its hunks: accepted, rejected

---@type table<string, conduit.ReviewFile>
M.files = {}

-- Short ids for handlers, so tool call keys are strings.
local handler_ids = setmetatable({}, { __mode = "k" }) ---@type table<conduit.SessionHandler, integer>
local handler_count = 0

---Key for a source in `file.sources` and for tool calls in flight: "<handler id>/<id>".
---@param handler conduit.SessionHandler
---@param id string
---@return string
function M.source_key(handler, id)
    local hid = handler_ids[handler]
    if not hid then
        handler_count = handler_count + 1
        hid = handler_count
        handler_ids[handler] = hid
    end
    return ("%d/%s"):format(hid, id)
end

---Whether agent edits are reviewed at all.
---@param _? conduit.SessionHandler
---@return boolean
function M.reviews_agent_edits(_)
    local opts = config.options.review
    return opts ~= nil and opts.enabled == true
end

---Whether inline replies (the rewritten selection) are reviewed.
---@return boolean
function M.reviews_inline_replies()
    return M.reviews_agent_edits() and config.options.review.replies ~= false
end

---Turn review on or off.
---@return boolean enabled The new state
function M.toggle()
    local opts = config.options.review
    opts.enabled = not opts.enabled
    vim.notify(("[conduit] review of agent edits %s"):format(opts.enabled and "on" or "off"), vim.log.levels.INFO)
    return opts.enabled
end

---@param file conduit.ReviewFile
---@return conduit.ReviewHunk[]
local function compute_hunks(file)
    local lines, exists = review_lines.current_lines(file)
    file.exists = exists
    local diff_fn = vim.text.diff or rawget(vim, "diff")
    local a = file.existed and review_lines.join_lines(file.baseline) or ""
    local b = exists and review_lines.join_lines(lines) or ""
    if a == b then
        return {}
    end
    local indices = diff_fn(a, b, { result_type = "indices" }) --[[@as integer[][] ]]
    local hunks = {} ---@type conduit.ReviewHunk[]
    for _, h in ipairs(indices) do
        table.insert(hunks, { old_start = h[1], old_count = h[2], new_start = h[3], new_count = h[4] })
    end
    return hunks
end

---Whether the file has something to review.
---@param file conduit.ReviewFile
---@return boolean
local function has_changes(file)
    return #file.hunks > 0 or file.existed ~= file.exists
end

---@param file conduit.ReviewFile
local function notify_review_changed(file)
    for _, src in pairs(file.sources) do
        local fn = src.handler.review_changed
        if fn then
            fn(src.handler, src.id)
        end
    end
    vim.api.nvim_exec_autocmds("User", { pattern = "ConduitReviewChanged", data = { path = file.path } })
end

-- Required on use: conduit.ui.review requires this module.
local function review_ui()
    return require("conduit.ui.review")
end

---The change between the file's original text and now, as a unified diff.
---@param file conduit.ReviewFile
---@return string
local function net_diff(file)
    local lines, exists = review_lines.current_lines(file)
    local a = file.existed and review_lines.join_lines(file.original) or ""
    local b = exists and review_lines.join_lines(lines) or ""
    if a == b then
        return ""
    end
    local diff_fn = vim.text.diff or rawget(vim, "diff")
    return diff_fn(a, b, { result_type = "unified", ctxlen = 3 }) --[[@as string]]
end

---Record (or update) the file's entry in the history, while its changes wait for review.
---@param file conduit.ReviewFile
---@param handler? conduit.SessionHandler
function M.record_pending(file, handler)
    local diff = net_diff(file)
    if file.history_id then
        return history.patch_entry(
            file.history_id,
            { diff = diff, deleted_file = file.existed and not file.exists or nil },
            file.path
        )
    end
    local h = handler --[[@as { history?: { text: string }[], agent?: { name: string } }?]]
    file.history_id = history.record_change({
        file = file.path,
        diff = diff,
        before = file.existed and review_lines.join_lines(file.original) or nil,
        created = not file.existed,
        deleted_file = file.existed and not file.exists,
        prompt = h and h.history and h.history[1] and h.history[1].text or nil,
        agent = h and h.agent and h.agent.name or nil,
    })
end

---@param file conduit.ReviewFile
local function forget_file(file)
    if file.history_id then
        local kept = net_diff(file)
        local outcome = kept == "" and "rejected" or file.outcomes.rejected and "partial" or "accepted"
        history.patch_entry(file.history_id, { outcome = outcome, kept = kept })
    end
    M.files[file.path] = nil
    local buf = fs.find_buf(file.path)
    if buf then
        review_ui().detach(buf)
    end
    notify_review_changed(file)
end

---Draw (or clear) the overlay in the file's buffer.
---@param file conduit.ReviewFile
local function redraw_overlay(file)
    local buf = fs.find_buf(file.path)
    if not buf then
        return
    end
    if #file.hunks > 0 and file.exists and not file.conflict and not file.gone then
        review_ui().attach(buf, file)
    else
        review_ui().detach(buf)
    end
end

local augroup ---@type integer?
-- Set while `sync` reloads a buffer, whose BufReadPost must not refresh mid-refresh.
local reloading = false

---Refresh files when their buffers are opened or written. Idempotent.
local function watch_buffers()
    if augroup then
        return
    end
    augroup = vim.api.nvim_create_augroup("conduit.review", { clear = true })
    vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
        group = augroup,
        callback = function(ev)
            local name = vim.api.nvim_buf_get_name(ev.buf)
            local file = name ~= "" and M.files[fs.canonical_path(name)]
            if file and not reloading then
                if ev.event == "BufWritePost" then
                    -- The buffer and the disk agree again.
                    file.conflict, file.gone = nil, nil
                end
                M.refresh_file(file.path)
            end
        end,
    })
end

---Save the file's baseline unless it already has one, and note who's touching it.
---@param path string
---@param src? conduit.ReviewSource
---@param pending? boolean The source is a tool call that's still running
---@return conduit.ReviewFile
function M.snapshot_file(path, src, pending)
    path = fs.canonical_path(path)
    local file = M.files[path] ---@type conduit.ReviewFile?
    if not file then
        file = {
            path = path,
            existed = false,
            baseline = {},
            eol = true,
            exists = false,
            hunks = {},
            pending = {},
            sources = {},
            original = {},
            outcomes = {},
        }
        local lines, exists, buf = review_lines.current_lines(file)
        file.existed, file.exists, file.baseline = exists, exists, lines
        file.original = vim.deepcopy(lines)
        if buf then
            file.eol = vim.bo[buf].eol
        elseif exists then
            local _, eol = review_lines.read_disk(path)
            file.eol = eol
        end
        M.files[path] = file
        watch_buffers()
    end
    if src then
        local key = M.source_key(src.handler, src.id)
        file.sources[key] = src
        if pending then
            file.pending[key] = true
        end
    end
    return file
end

---Bring the buffer up to date with the disk after the agent wrote the file.
---Unsaved changes are left alone and the file is marked as a conflict.
---@param file conduit.ReviewFile
local function sync_buf_from_disk(file)
    local was_conflict = file.conflict
    file.conflict, file.gone = nil, nil
    local buf = fs.find_buf(file.path)
    if not buf then
        return
    end
    local disk = review_lines.read_disk(file.path)
    if not disk then
        file.gone = true
        return
    end
    if vim.deep_equal(review_lines.buf_lines(buf), disk) then
        return
    end
    if vim.bo[buf].modified then
        file.conflict = true
        if not was_conflict then
            vim.notify(
                ("[conduit] the agent changed %s on disk, but its buffer has unsaved changes; see :Conduit review"):format(
                    vim.fn.fnamemodify(file.path, ":~:.")
                ),
                vim.log.levels.WARN
            )
        end
        return
    end
    reloading = true
    pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd("silent! edit!")
    end)
    reloading = false
end

---Recompute a file's hunks and redraw it. Files left with nothing to review
---(and no running tool calls) are dropped.
---@param path string
---@param opts? { sync?: boolean, rebuild?: fun(file: conduit.ReviewFile): boolean } `sync`: the agent may have
---written the disk; `rebuild`: fix the baseline when the write beat the snapshot
function M.refresh_file(path, opts)
    opts = opts or {}
    local file = M.files[fs.canonical_path(path)] ---@type conduit.ReviewFile?
    if not file then
        return
    end
    if opts.sync then
        sync_buf_from_disk(file)
    end
    file.hunks = compute_hunks(file)
    if not has_changes(file) and opts.rebuild and opts.rebuild(file) then
        file.hunks = compute_hunks(file)
    end
    if not has_changes(file) and next(file.pending) == nil then
        return forget_file(file)
    end
    redraw_overlay(file)
    notify_review_changed(file)
end

---Snapshot a buffer's file before conduit itself edits it for `handler` (inline replies).
---@param handler conduit.SessionHandler
---@param buf integer
---@return string? path Nil when the buffer has no file
function M.snapshot_buf(handler, buf)
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" or vim.bo[buf].buftype ~= "" then
        return nil
    end
    return M.snapshot_file(name, { handler = handler, id = "inline" }).path
end

---Tie an inline reply's history entry to the file it changed, so reviewing
---the file updates the entry's outcome.
---@param path string
---@param id? string
function M.link_history_entry(path, id)
    local file = M.files[fs.canonical_path(path)] ---@type conduit.ReviewFile?
    if file and id then
        file.history_id = id
    end
end

---@param file conduit.ReviewFile
---@param outcome "accepted"|"rejected"
local function mark_outcome(file, outcome)
    file.outcomes[outcome] = true
end

---The hunk at line `lnum` of the file, or the nearest one after it.
---@param path string
---@param lnum integer 1-based
---@return conduit.ReviewHunk?
function M.hunk_at(path, lnum)
    local file = M.files[fs.canonical_path(path)] ---@type conduit.ReviewFile?
    if not file then
        return nil
    end
    for _, h in ipairs(file.hunks) do
        local first = math.max(h.new_start, 1)
        local last = h.new_count > 0 and h.new_start + h.new_count - 1 or first
        if lnum >= first and lnum <= last then
            return h
        end
    end
end

---Accept a hunk, or the whole file: the agent's text becomes the baseline.
---@param path string
---@param hunk? conduit.ReviewHunk
function M.accept(path, hunk)
    local file = M.files[fs.canonical_path(path)] ---@type conduit.ReviewFile?
    if not file then
        return
    end
    mark_outcome(file, "accepted")
    if not hunk or file.existed ~= file.exists then
        return forget_file(file)
    end
    local lines = review_lines.current_lines(file)
    local new = vim.list_slice(lines, hunk.new_start, hunk.new_start + hunk.new_count - 1)
    -- With no old lines, `old_start` is the line the new ones follow.
    local at = hunk.old_count > 0 and hunk.old_start or hunk.old_start + 1
    for _ = 1, hunk.old_count do
        table.remove(file.baseline, at)
    end
    for i, line in ipairs(new) do
        table.insert(file.baseline, at + i - 1, line)
    end
    M.refresh_file(file.path)
end

---Put the whole baseline back: rewrite, recreate or delete the file.
---@param file conduit.ReviewFile
local function restore_baseline(file)
    local buf = fs.find_buf(file.path)
    if not file.existed then
        os.remove(file.path)
        if buf then
            vim.api.nvim_buf_delete(buf, { force = true })
        end
    elseif buf and not file.conflict then
        local modified = vim.bo[buf].modified
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, file.baseline)
        -- A buffer that matched the disk is saved; unsaved edits (inline replies) stay unsaved.
        if not modified or file.gone then
            review_lines.write_buf_to_disk(buf)
        end
    else
        review_lines.write_disk(file.path, file.baseline, file.eol)
    end
    forget_file(file)
end

---Reject a hunk, or the whole file: put the baseline's lines back.
---@param path string
---@param hunk? conduit.ReviewHunk
function M.reject(path, hunk)
    local file = M.files[fs.canonical_path(path)] ---@type conduit.ReviewFile?
    if not file then
        return
    end
    mark_outcome(file, "rejected")
    if not hunk or file.existed ~= file.exists or file.conflict or file.gone then
        return restore_baseline(file)
    end
    local old = vim.list_slice(file.baseline, hunk.old_start, hunk.old_start + hunk.old_count - 1)
    -- With no new lines, `new_start` is the line the removed ones followed.
    local first = hunk.new_count > 0 and hunk.new_start - 1 or hunk.new_start
    local lines, _, buf = review_lines.current_lines(file)
    if buf then
        local modified = vim.bo[buf].modified
        vim.api.nvim_buf_set_lines(buf, first, first + hunk.new_count, false, old)
        if not modified then
            review_lines.write_buf_to_disk(buf)
        end
    else
        local _, eol = review_lines.read_disk(file.path)
        for _ = 1, hunk.new_count do
            table.remove(lines, first + 1)
        end
        for i, line in ipairs(old) do
            table.insert(lines, first + i, line)
        end
        review_lines.write_disk(file.path, lines, eol)
    end
    M.refresh_file(file.path)
end

---Files with changes to review, sorted by path.
---@return conduit.ReviewFile[]
function M.changed_files()
    local out = {} ---@type conduit.ReviewFile[]
    for _, file in pairs(M.files) do
        if has_changes(file) then
            table.insert(out, file)
        end
    end
    table.sort(out, function(a, b)
        return a.path < b.path
    end)
    return out
end

function M.accept_all()
    for _, file in ipairs(M.changed_files()) do
        M.accept(file.path)
    end
end

function M.reject_all()
    for _, file in ipairs(M.changed_files()) do
        M.reject(file.path)
    end
end

---The reviewed path of buffer `buf`'s file; notifies when it has no changes.
---@param buf integer
---@return string?
local function buf_path(buf)
    local name = vim.api.nvim_buf_get_name(buf)
    local path = name ~= "" and fs.canonical_path(name) or nil
    if not path or not M.files[path] then
        vim.notify("[conduit] no agent changes to review in this buffer", vim.log.levels.INFO)
        return nil
    end
    return path
end

---Accept the agent's changes to buffer `buf`'s file.
---@param buf integer 0 for the current buffer
function M.accept_buf(buf)
    local path = buf_path(buf)
    if path then
        M.accept(path)
    end
end

---Reject the agent's changes to buffer `buf`'s file.
---@param buf integer 0 for the current buffer
function M.reject_buf(buf)
    local path = buf_path(buf)
    if path then
        M.reject(path)
    end
end

---Quickfix items: one per hunk, or one per created or deleted file.
---@return vim.quickfix.entry[]
function M.qf_items()
    local items = {} ---@type vim.quickfix.entry[]
    for _, file in ipairs(M.changed_files()) do
        local note = file.conflict and " (conflict: the buffer has unsaved changes)" or ""
        if file.existed ~= file.exists then
            local what = file.exists and "created by the agent" or "deleted by the agent"
            table.insert(items, { filename = file.path, lnum = 1, text = what .. note })
        else
            for _, h in ipairs(file.hunks) do
                table.insert(items, {
                    filename = file.path,
                    lnum = math.max(h.new_start, 1),
                    text = ("+%d −%d%s"):format(h.new_count, h.old_count, note),
                })
            end
        end
    end
    return items
end

---Open the changes waiting for review in the quickfix list.
function M.open_qf()
    local items = M.qf_items()
    if #items == 0 then
        return vim.notify("[conduit] no agent changes to review", vim.log.levels.INFO)
    end
    vim.fn.setqflist({}, " ", { title = "conduit review", items = items })
    vim.cmd("botright copen")
end

---Forget every reviewed file (tests). Files are left as they are.
function M.reset()
    for _, file in pairs(M.files) do
        local buf = fs.find_buf(file.path)
        if buf then
            review_ui().detach(buf)
        end
    end
    M.files = {}
end

return M
