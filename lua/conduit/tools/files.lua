--- conduit's file tools at work: `read`, `edit` and `write` on the user's
--- buffers instead of the disk. A file the user has open (loaded in a buffer)
--- is changed in that buffer and left for them to save; any other file is
--- changed on disk directly, since nobody is editing it.
---
--- An edit is claimed when its permission request arrives: the lines it will
--- replace are locked (`ui.lock`) and show what's coming. When the call
--- itself arrives the lock is released and the change applied, after the user
--- leaves insert mode in that buffer, so the agent's change never lands in the
--- middle of their typing.
local config = require("conduit.config")
local edits = require("conduit.edits")
local fs = require("conduit.fs")
local history = require("conduit.history")
local lock = require("conduit.ui.lock")
local log = require("conduit.log")
local sandbox = require("conduit.sandbox")
local sandbox_paths = require("conduit.sandbox.paths")

local replace = edits.replace

local M = {}

local preview_ns = vim.api.nvim_create_namespace("conduit.edits.preview")

-- Most lines of new text shown under a claimed edit.
local PREVIEW_LINES = 12
-- Most lines of the changed text sent back to the agent.
local SNIPPET_LINES = 30

---An edit waiting for its tool call: the lines it will replace, locked.
---@class conduit.EditClaim
---@field buf integer
---@field lock integer
---@field preview? integer Extmark showing the new text
---@field handler? conduit.SessionHandler

---Claims by tool call id.
---@type table<string, conduit.EditClaim>
local claims = {}

---What a tool call runs for.
---@class conduit.ToolCallCtx
---@field agent { name: string }
---@field handler? conduit.SessionHandler The session the call belongs to
---@field tool_call_id? string
---@field cwd? string

---@param path string
---@return string
local function shown(path)
    return vim.fn.fnamemodify(path, ":~:.")
end

---The file's text as the user sees it, its lines, and the buffer holding it.
---@param path string Canonical
---@return { text: string, lines: string[], eol: boolean, buf?: integer }? file, string? err
local function current_file(path)
    local buf = fs.find_buf(path)
    if buf then
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local eol = vim.bo[buf].eol or vim.bo[buf].fixeol
        if #lines == 1 and lines[1] == "" then
            lines = {}
        end
        return { text = replace.join(lines, eol), lines = lines, eol = eol, buf = buf }
    end
    local stat = vim.uv.fs_stat(path)
    if not stat then
        return nil
    elseif stat.type ~= "file" then
        return nil, ("%s is not a file"):format(shown(path))
    end
    local f, err = io.open(path, "rb")
    if not f then
        return nil, tostring(err)
    end
    local text = f:read("*a")
    f:close()
    local lines, eol = replace.split(text)
    if text == "" then
        lines = {}
    end
    return { text = text, lines = lines, eol = eol }
end

---Check the path with the sandbox, asking the user when it says so.
---@param ctx conduit.ToolCallCtx
---@param path string Canonical
---@param what string e.g. "edit foo.lua"
---@param cb fun(err: string?)
local function check_path(ctx, path, what, cb)
    local decision, reason = sandbox_paths.check_paths({ path }, ctx.cwd)
    if decision == "allow" then
        return cb(nil)
    elseif decision == "deny" then
        return cb(("blocked by the conduit sandbox: %s"):format(reason or what))
    end
    sandbox.ask_user(ctx.agent.name, what, reason, function(allowed)
        cb(not allowed and ("the user refused to let you %s"):format(what) or nil)
    end)
end

---Run `fn` once the user isn't typing in `buf`: an edit landing in the middle
---of an insert would join their undo step and move text under the cursor.
---@param buf integer
---@param fn fun()
local function when_not_typing(buf, fn)
    local mode = vim.api.nvim_get_mode().mode
    if vim.api.nvim_get_current_buf() ~= buf or not mode:match("^[iR]") then
        return fn()
    end
    local done = false
    local function run()
        if not done then
            done = true
            fn()
        end
    end
    vim.api.nvim_create_autocmd("InsertLeave", {
        buffer = buf,
        once = true,
        callback = function()
            vim.schedule(run)
        end,
    })
    vim.defer_fn(run, config.options.edits.max_wait)
end

---@param id? string
local function release(id)
    local claim = id and claims[id]
    if not claim then
        return
    end
    claims[id] = nil
    lock.unlock(claim.buf, claim.lock)
    if claim.preview and vim.api.nvim_buf_is_valid(claim.buf) then
        pcall(vim.api.nvim_buf_del_extmark, claim.buf, preview_ns, claim.preview)
    end
end

---The request text of the job behind a session, for the history.
---@param handler? conduit.SessionHandler
---@return string?
local function request_text(handler)
    if not handler then
        return nil
    end
    local turns = rawget(handler, "history")
    local first = type(turns) == "table" and turns[1] or nil
    if type(first) ~= "table" or type(first.text) ~= "string" then
        return nil
    end
    return first.text
end

---Lines `first`.. of `lines` (0-based), at most `max` of them, numbered.
---@param lines string[]
---@param first integer
---@param count integer
---@return string
local function snippet(lines, first, count)
    local stop = math.min(first + count, first + SNIPPET_LINES, #lines)
    local text = replace.numbered(vim.list_slice(lines, first + 1, stop), first + 1)
    if first + count > stop then
        text = text .. ("\n… %d more changed lines"):format(first + count - stop)
    end
    return text
end

---Put the new text of a file in place: in its buffer when it's open, else on disk.
---@param path string Canonical
---@param file { text: string, lines: string[], eol: boolean, buf?: integer }? What it holds now (nil: missing)
---@param new_text string
---@param ctx conduit.ToolCallCtx
---@return string? result, string? err For the agent
local function apply(path, file, new_text, ctx)
    local new_lines = replace.split(new_text)
    if new_text == "" then
        new_lines = {}
    end
    local old_lines = file and file.lines or {}
    local first, old_stop, new_stop = replace.changed_rows(old_lines, new_lines)
    if not first or not old_stop or not new_stop then
        return ("%s already holds that text; nothing changed."):format(shown(path))
    end
    local old = vim.list_slice(old_lines, first + 1, old_stop)
    local new = vim.list_slice(new_lines, first + 1, new_stop)
    local buf = file and file.buf
    if buf then
        lock.as_conduit(function()
            if #old_lines == 0 then
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, new_lines)
            else
                vim.api.nvim_buf_set_lines(buf, first, old_stop, false, new)
            end
        end)
        -- Other pending edits in the buffer now guard what's there.
        lock.refresh(buf)
        vim.b[buf].conduit_agent_edits = (vim.b[buf].conduit_agent_edits or 0) + 1
        require("conduit.inline.job").flash_rows(buf, first, first + #new - 1)
    else
        vim.fn.mkdir(vim.fs.dirname(path), "p")
        local f, err = io.open(path, "wb")
        if not f then
            return nil, ("could not write %s: %s"):format(shown(path), tostring(err))
        end
        f:write(new_text)
        f:close()
    end
    history.record_agent_edit({
        file = path,
        first = first,
        old = old,
        new = new,
        created = file == nil or nil,
        prompt = request_text(ctx.handler),
        agent = ctx.agent.name,
    })
    local where = buf and "in the user's buffer (unsaved: they save it)" or "on disk"
    local verb = file and "Edited" or "Created"
    return ("%s %s %s. Lines %d-%d now read:\n%s"):format(
        verb,
        shown(path),
        where,
        first + 1,
        first + math.max(#new, 1),
        snippet(new_lines, first, #new)
    )
end

---@param args { file_path: string, offset?: integer, limit?: integer }
---@param ctx conduit.ToolCallCtx
---@param done fun(text: string, is_error?: boolean)
local function read(args, ctx, done)
    local path = sandbox_paths.absolute_path(args.file_path, ctx.cwd)
    check_path(ctx, path, "read " .. shown(path), function(err)
        if err then
            return done(err, true)
        end
        local file, ferr = current_file(path)
        if not file then
            return done(ferr or ("%s does not exist"):format(shown(path)), true)
        end
        local first = math.max(1, args.offset or 1)
        local stop = args.limit and (first + args.limit - 1) or #file.lines
        if #file.lines == 0 then
            return done(("%s is empty"):format(shown(path)))
        end
        done(replace.numbered(vim.list_slice(file.lines, first, stop), first))
    end)
end

---@param path string
---@param ctx conduit.ToolCallCtx
---@param compute fun(file: { text: string, lines: string[], eol: boolean, buf?: integer }?): string?, string?
---@param done fun(text: string, is_error?: boolean)
local function change(path, ctx, compute, done)
    check_path(ctx, path, "edit " .. shown(path), function(err)
        if err then
            release(ctx.tool_call_id)
            return done(err, true)
        end
        local buf = fs.find_buf(path) or (ctx.tool_call_id and claims[ctx.tool_call_id] or {}).buf
        local function run()
            release(ctx.tool_call_id)
            local file, ferr = current_file(path)
            if ferr then
                return done(ferr, true)
            end
            local new_text, cerr = compute(file)
            if not new_text then
                return done(cerr or "nothing to change", true)
            end
            local ok, result, aerr = pcall(apply, path, file, new_text, ctx)
            if not ok then
                log.warn(("edit of %s failed: %s"):format(path, tostring(result)))
                return done(("the edit failed: %s"):format(tostring(result)), true)
            end
            done(result or aerr or "", result == nil)
        end
        if buf and vim.api.nvim_buf_is_valid(buf) then
            return when_not_typing(buf, run)
        end
        run()
    end)
end

---@param args { file_path: string, old_string: string, new_string: string, replace_all?: boolean }
---@param ctx conduit.ToolCallCtx
---@param done fun(text: string, is_error?: boolean)
local function edit(args, ctx, done)
    local path = sandbox_paths.absolute_path(args.file_path, ctx.cwd)
    change(path, ctx, function(file)
        if not file and args.old_string ~= "" then
            return nil, ("%s does not exist; create it with write"):format(shown(path))
        end
        return replace.replace(file and file.text or "", args.old_string, args.new_string, args.replace_all)
    end, done)
end

---@param args { file_path: string, content: string }
---@param ctx conduit.ToolCallCtx
---@param done fun(text: string, is_error?: boolean)
local function write(args, ctx, done)
    local path = sandbox_paths.absolute_path(args.file_path, ctx.cwd)
    change(path, ctx, function()
        return args.content
    end, done)
end

local RUN = { read = read, edit = edit, write = write }

---Run one of conduit's tools. `done` gets the text for the agent.
---@param name string Short name (`edit`)
---@param args table Checked against the tool's schema
---@param ctx conduit.ToolCallCtx
---@param done fun(text: string, is_error?: boolean)
function M.call(name, args, ctx, done)
    local run = RUN[name]
    if not run then
        return done(("unknown tool %s"):format(name), true)
    end
    run(args, ctx, done)
end

---Claim the lines an edit will replace, as its permission request arrives:
---lock them, and show the new text under them. Only for files open in a
---buffer; nobody is editing the others.
---@param id string Tool call id
---@param name string Short tool name
---@param input table The call's input (`rawInput`)
---@param ctx conduit.ToolCallCtx
function M.claim(id, name, input, ctx)
    if claims[id] or type(input.file_path) ~= "string" then
        return
    end
    local path = sandbox_paths.absolute_path(input.file_path, ctx.cwd)
    local buf = fs.find_buf(path)
    if not buf then
        return
    end
    local file = assert(current_file(path))
    local first, last, new
    if name == "edit" and type(input.old_string) == "string" and type(input.new_string) == "string" then
        first, last = replace.rows_of(file.text, input.old_string)
        new = input.new_string
    elseif name == "write" and type(input.content) == "string" then
        first, last = 0, math.max(#file.lines - 1, 0)
        new = input.content
    end
    if not first or not last or not new then
        return
    end
    local claim = { buf = buf, lock = lock.lock(buf, first, last), handler = ctx.handler } ---@type conduit.EditClaim
    local preview = {}
    local new_lines = vim.split((new:gsub("\n$", "")), "\n", { plain = true })
    for i = 1, math.min(#new_lines, PREVIEW_LINES) do
        table.insert(preview, { { "+ " .. new_lines[i], "ConduitEditPreview" } })
    end
    if #new_lines > PREVIEW_LINES then
        table.insert(preview, { { ("+ … %d more lines"):format(#new_lines - PREVIEW_LINES), "ConduitMuted" } })
    end
    if new == "" then
        preview = { { { "− (removed)", "ConduitMuted" } } }
    end
    claim.preview = vim.api.nvim_buf_set_extmark(buf, preview_ns, last, 0, { virt_lines = preview })
    claims[id] = claim
end

---Drop a claim whose call won't run (refused, failed or cancelled).
---@param id string
function M.release(id)
    release(id)
end

---Drop every claim of a session: its turn ended.
---@param handler conduit.SessionHandler
function M.release_session(handler)
    for id, claim in pairs(claims) do
        if claim.handler == handler then
            release(id)
        end
    end
end

---Whether an edit is waiting on lines (tests).
---@param id string
---@return boolean
function M.is_claimed(id)
    return claims[id] ~= nil
end

return M
