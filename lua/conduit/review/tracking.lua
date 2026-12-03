--- Follows the agent's tool calls to know which files it's about to change:
--- each file is snapshotted before a running edit first names it, and reviewed
--- once the call finishes. Agents write files themselves, so this is the only
--- way to keep the text from before their edits.
local fs = require("conduit.fs")
local review = require("conduit.review")
local review_lines = require("conduit.review.lines")

local M = {}

---A tool call as far as review cares: what it touches and how it's going.
---@class conduit.ReviewTool
---@field handler conduit.SessionHandler
---@field id string
---@field kind? string
---@field status? string
---@field content? table[]
---@field locations? table[]
---@field paths table<string, true> Canonical paths already snapshotted for it

-- Tool calls in flight, by key.
---@type table<string, conduit.ReviewTool>
local tools = {}

local EDIT_KINDS = { edit = true, delete = true, move = true } ---@type table<string, true?>
local DONE = { completed = true, failed = true } ---@type table<string, true?>

---@param handler conduit.SessionHandler
---@param path string
---@return string
local function absolute_canonical_path(handler, path)
    if not vim.startswith(path, "/") and not path:match("^%a:[/\\]") then
        path = vim.fs.joinpath(handler.cwd or vim.fn.getcwd(), path)
    end
    return fs.canonical_path(path)
end

---Paths a tool call touches: its locations and diffs.
---@param tool conduit.ReviewTool
---@return string[]
local function tool_paths(tool)
    local out = {} ---@type string[]
    for _, loc in ipairs(type(tool.locations) == "table" and tool.locations or {}) do
        if type(loc) == "table" and type(loc.path) == "string" and loc.path ~= "" then
            table.insert(out, absolute_canonical_path(tool.handler, loc.path))
        end
    end
    for _, item in ipairs(type(tool.content) == "table" and tool.content or {}) do
        if type(item) == "table" and item.type == "diff" and type(item.path) == "string" then
            table.insert(out, absolute_canonical_path(tool.handler, item.path))
        end
    end
    return out
end

---@param tool conduit.ReviewTool
---@return boolean
local function is_edit_tool(tool)
    if tool.kind and EDIT_KINDS[tool.kind] then
        return true
    end
    for _, item in ipairs(type(tool.content) == "table" and tool.content or {}) do
        if type(item) == "table" and item.type == "diff" then
            return true
        end
    end
    return false
end

---@param text string
---@return string
local function strip_trailing_newline(text)
    return (text:gsub("\n$", ""))
end

---The baseline was taken after the agent wrote the file (it can write before
---its tool call reaches us). Rebuild it by undoing the call's reported diffs on
---the current text.
---@param file conduit.ReviewFile
---@param tool conduit.ReviewTool
---@return boolean rebuilt
local function rebuild_baseline(file, tool)
    local lines = review_lines.current_lines(file)
    local text = table.concat(lines, "\n")
    local rebuilt = false
    local content = type(tool.content) == "table" and tool.content or {}
    for i = #content, 1, -1 do
        local d = content[i]
        if
            type(d) == "table"
            and d.type == "diff"
            and type(d.path) == "string"
            and type(d.newText) == "string"
            and absolute_canonical_path(tool.handler, d.path) == file.path
        then
            local new = strip_trailing_newline(d.newText)
            if type(d.oldText) ~= "string" then
                -- The call created the file.
                if text == new then
                    file.existed, file.baseline = false, {}
                    return true
                end
            elseif d.oldText ~= d.newText then
                local s, e = text:find(new, 1, true)
                -- Only when the new text is there once: undoing another copy would corrupt the file.
                if s and e and not text:find(new, e + 1, true) then
                    text = text:sub(1, s - 1) .. strip_trailing_newline(d.oldText) .. text:sub(e + 1)
                    rebuilt = true
                end
            end
        end
    end
    if rebuilt then
        file.baseline = review_lines.split_lines(text .. "\n")
    end
    return rebuilt
end

---@param tool conduit.ReviewTool
local function finish_tool(tool)
    local key = review.source_key(tool.handler, tool.id)
    tools[key] = nil
    for path in pairs(tool.paths) do
        local file = review.files[path] ---@type conduit.ReviewFile?
        if file then
            file.pending[key] = nil
            review.refresh_file(path, {
                sync = true,
                rebuild = function(f)
                    return rebuild_baseline(f, tool)
                end,
            })
            if review.files[path] == file then
                review.record_pending(file, tool.handler)
            end
        end
    end
end

---@param tool conduit.ReviewTool
local function track_tool(tool)
    if not is_edit_tool(tool) then
        return
    end
    local running = not (tool.status and DONE[tool.status])
    for _, path in ipairs(tool_paths(tool)) do
        if not tool.paths[path] and (running or review.files[path]) then
            tool.paths[path] = true
            review.snapshot_file(path, { handler = tool.handler, id = tool.id }, running)
        end
    end
end

---@param handler conduit.SessionHandler
---@param call table ACP ToolCall or ToolCallUpdate
---@return conduit.ReviewTool
local function merge_tool_call(handler, call)
    local key = review.source_key(handler, call.toolCallId)
    local tool = tools[key] or { handler = handler, id = call.toolCallId, paths = {} }
    tools[key] = tool
    for _, field in ipairs({ "kind", "status", "content", "locations" }) do
        if call[field] ~= nil then
            tool[field] = call[field]
        end
    end
    return tool
end

---Watch a session update for edits: snapshot files before running tool calls
---change them, and review them when the calls finish.
---@param handler conduit.SessionHandler
---@param update table ACP SessionUpdate
function M.on_update(handler, update)
    local kind = update.sessionUpdate
    if kind ~= "tool_call" and kind ~= "tool_call_update" then
        return
    end
    if type(update.toolCallId) ~= "string" or not review.reviews_agent_edits(handler) then
        return
    end
    local tool = merge_tool_call(handler, update)
    track_tool(tool)
    if tool.status and DONE[tool.status] then
        finish_tool(tool)
    end
end

---A permission request comes before its tool call runs: snapshot what it touches.
---@param handler conduit.SessionHandler
---@param call? table The request's `toolCall`
function M.on_permission(handler, call)
    if type(call) ~= "table" or type(call.toolCallId) ~= "string" or not review.reviews_agent_edits(handler) then
        return
    end
    track_tool(merge_tool_call(handler, call))
end

---Before an `fs/write_text_file`: snapshot the file.
---@param handler conduit.SessionHandler
---@param path string
function M.before_write(handler, path)
    if review.reviews_agent_edits(handler) then
        review.snapshot_file(absolute_canonical_path(handler, path), { handler = handler, id = "fs" })
    end
end

---After an `fs/write_text_file`: show the change right away.
---@param path string
function M.after_write(path)
    if review.files[fs.canonical_path(path)] ~= nil then
        review.refresh_file(path)
    end
end

---A turn ended: tool calls that never finished (cancelled) don't hold files any longer.
---@param handler conduit.SessionHandler
function M.on_turn_done(handler)
    -- Keys are "<handler id>/<tool call id>", so the handler's own calls share this prefix.
    local prefix = review.source_key(handler, "")
    for key, tool in pairs(tools) do
        if vim.startswith(key, prefix) then
            finish_tool(tool)
        end
    end
end

---Forget tool calls in flight (tests).
function M.reset()
    tools = {}
end

return M
