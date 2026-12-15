--- The agent's own file changes, kept in the history. Agents (Claude, Codex)
--- edit files themselves, so a file is snapshotted when a running edit tool call
--- (or a permission request, or an fs write) first names it, and when the call
--- finishes the difference is recorded as a `change` entry. Buffers showing the
--- file are reloaded from disk, unless they have unsaved changes.
local acp = require("conduit.acp")
local diff = require("conduit.diff")
local edits = require("conduit.edits")
local fs = require("conduit.fs")
local history = require("conduit.history")

local M = {}

---A file the agent is changing this turn.
---@class conduit.ChangedFile
---@field path string Canonical path
---@field before? string Its text before the agent's first edit this turn; nil when it didn't exist
---@field handler conduit.SessionHandler
---@field history_id? string Its `change` entry, once recorded
---@field warned? boolean Warned that its buffer has unsaved changes

---A tool call in flight, as far as changes care.
---@class conduit.ChangeTool
---@field kind? string
---@field status? string
---@field content? table[]
---@field locations? table[]
---@field paths table<string, true> Canonical paths snapshotted for it
---@field own? boolean One of conduit's own tools

---@type table<string, conduit.ChangedFile>
local files = {}

-- Tool calls in flight, per handler and tool call id.
---@type table<conduit.SessionHandler, table<string, conduit.ChangeTool>>
local tools = setmetatable({}, { __mode = "k" })

-- What a call says it edits: its locations and diffs, not its raw input.
local EDITED = { location = true, diff = true }

---@param path string
---@return string? text Nil when the file doesn't exist
local function read_disk(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a") or ""
    f:close()
    return text
end

---@param handler conduit.SessionHandler
---@param path string
---@return string
local function canonical(handler, path)
    if not vim.startswith(path, "/") and not path:match("^%a:[/\\]") then
        path = vim.fs.joinpath(handler.cwd or vim.fn.getcwd(), path)
    end
    return fs.canonical_path(path)
end

---Save the file's text before the agent changes it, once per turn.
---@param handler conduit.SessionHandler
---@param path string Canonical
local function snapshot(handler, path)
    if not files[path] then
        files[path] = { path = path, before = read_disk(path), handler = handler }
    end
end

---Reload buffers showing the file from disk. Unsaved changes are left alone, with a warning.
---@param file conduit.ChangedFile
---@param text? string The file on disk
local function reload_buffer(file, text)
    local buf = fs.find_buf(file.path)
    if not buf or text == nil then
        return
    end
    local lines = vim.split((text:gsub("\n$", "")), "\n", { plain = true })
    if vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), lines) then
        return
    end
    if vim.bo[buf].modified then
        if not file.warned then
            file.warned = true
            vim.notify(
                ("[conduit] the agent changed %s on disk, but its buffer has unsaved changes"):format(
                    vim.fn.fnamemodify(file.path, ":~:.")
                ),
                vim.log.levels.WARN
            )
        end
        return
    end
    pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd("silent! edit!")
    end)
end

---The text before `tool`'s edits, rebuilt from its reported diffs: the agent can
---write the file before its tool call reaches us, so the snapshot already has them.
---@param handler conduit.SessionHandler
---@param path string
---@param tool conduit.ChangeTool
---@param current string
---@return string? before, boolean created
local function undo_reported_edits(handler, path, tool, current)
    local edits = {} ---@type conduit.ReportedEdit[]
    for _, d in ipairs(acp.tool.diffs(tool)) do
        if type(d.path) == "string" and type(d.newText) == "string" and canonical(handler, d.path) == path then
            table.insert(edits, { old_text = type(d.oldText) == "string" and d.oldText or nil, new_text = d.newText })
        end
    end
    return diff.undo_edits(current, edits)
end

---Record the file's change in the history (or update its entry), and reload its buffer.
---@param path string Canonical
---@param tool? conduit.ChangeTool The call that changed it, to rebuild a late snapshot
local function record(path, tool)
    local file = files[path]
    if not file then
        return
    end
    local after = read_disk(path)
    reload_buffer(file, after)
    if file.before == after and tool and after then
        local before, created = undo_reported_edits(file.handler, path, tool, after)
        if created then
            file.before = nil
        elseif before then
            file.before = before
        end
    end
    if file.before == after then
        return
    end
    local changes = diff.unified(file.before or "", after or "")
    local deleted = file.before ~= nil and after == nil
    if file.history_id then
        return history.patch_entry(file.history_id, { diff = changes, deleted_file = deleted or nil }, path)
    end
    local h = file.handler --[[@as { history?: { text: string }[], agent?: { name: string } }]]
    file.history_id = history.record_change({
        file = path,
        diff = changes,
        before = file.before,
        created = file.before == nil,
        deleted_file = deleted,
        prompt = h.history and h.history[1] and h.history[1].text or nil,
        agent = h.agent and h.agent.name or nil,
    })
end

---Merge a tool call (or update) into what's known about it, and snapshot the
---files a running edit names.
---@param handler conduit.SessionHandler
---@param call table ACP ToolCall or ToolCallUpdate
---@return conduit.ChangeTool
local function track(handler, call)
    local mine = tools[handler] or {}
    tools[handler] = mine
    local tool = mine[call.toolCallId] or { paths = {} }
    mine[call.toolCallId] = tool
    -- conduit's own tools put their edits in buffers and record them themselves.
    tool.own = tool.own or edits.tools.tool_of_call(call) ~= nil
    if tool.own then
        return tool
    end
    for _, field in ipairs({ "kind", "status", "content", "locations" }) do
        if call[field] ~= nil then
            tool[field] = call[field]
        end
    end
    if acp.tool.is_edit(tool) then
        local running = not (tool.status and acp.tool.DONE[tool.status])
        for _, path in ipairs(acp.tool.paths_from(tool, EDITED)) do
            path = canonical(handler, path)
            -- A call that's already done changed the file before we could snapshot it.
            if not tool.paths[path] and (running or files[path]) then
                tool.paths[path] = true
                snapshot(handler, path)
            end
        end
    end
    return tool
end

---@param handler conduit.SessionHandler
---@param id string
local function finish(handler, id)
    local tool = tools[handler] and tools[handler][id]
    if not tool then
        return
    end
    tools[handler][id] = nil
    for path in pairs(tool.paths) do
        record(path, tool)
    end
end

---Follow a session update: snapshot files before edits, record them when the call finishes.
---@param handler conduit.SessionHandler
---@param update table ACP SessionUpdate
function M.on_update(handler, update)
    local kind = update.sessionUpdate
    if (kind ~= "tool_call" and kind ~= "tool_call_update") or type(update.toolCallId) ~= "string" then
        return
    end
    local tool = track(handler, update)
    if tool.status and acp.tool.DONE[tool.status] then
        finish(handler, update.toolCallId)
    end
end

---A permission request comes before its tool call runs: snapshot what it touches.
---@param handler conduit.SessionHandler
---@param call? table The request's `toolCall`
function M.on_permission(handler, call)
    if type(call) == "table" and type(call.toolCallId) == "string" then
        track(handler, call)
    end
end

---Before an `fs/write_text_file`: snapshot the file.
---@param handler conduit.SessionHandler
---@param path string
function M.before_write(handler, path)
    snapshot(handler, canonical(handler, path))
end

---After an `fs/write_text_file`: record the change.
---@param handler conduit.SessionHandler
---@param path string
function M.after_write(handler, path)
    record(canonical(handler, path))
end

---A turn ended: finish calls that never did (cancelled), and start the next
---turn's changes afresh.
---@param handler conduit.SessionHandler
function M.on_turn_done(handler)
    for id in pairs(tools[handler] or {}) do
        finish(handler, id)
    end
    tools[handler] = nil
    for path, file in pairs(files) do
        if file.handler == handler then
            files[path] = nil
        end
    end
end

---Forget everything in flight (tests).
function M.reset()
    files = {}
    tools = setmetatable({}, { __mode = "k" })
end

return M
