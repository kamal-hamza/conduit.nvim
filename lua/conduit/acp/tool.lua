--- Tool calls: the files they name and whether they edit.
local text = require("conduit.text")

local M = {}

-- Tool kinds that change files.
M.EDIT_KINDS = { edit = true, delete = true, move = true } ---@type table<string, true?>
-- Statuses of a finished call.
M.DONE = { completed = true, failed = true } ---@type table<string, true?>

---A path a tool call names, and where it came from.
---@class conduit.ToolPath
---@field path string As the agent sent it (maybe relative)
---@field line? integer
---@field from "location"|"diff"|"input" `locations`, a `diff` content item, or `rawInput`

---Every path a tool call names, in order: its locations, its diffs, then
---`rawInput.file_path`/`path`/`notebook_path`. Callers pick the sources they trust.
---@param call table ACP ToolCall (or update)
---@return conduit.ToolPath[]
function M.paths(call)
    local out = {} ---@type conduit.ToolPath[]
    for _, loc in ipairs(type(call.locations) == "table" and call.locations or {}) do
        if type(loc) == "table" and type(loc.path) == "string" and loc.path ~= "" then
            local line = type(loc.line) == "number" and loc.line or nil
            table.insert(out, { path = loc.path, line = line, from = "location" })
        end
    end
    for _, item in ipairs(type(call.content) == "table" and call.content or {}) do
        if type(item) == "table" and item.type == "diff" and type(item.path) == "string" and item.path ~= "" then
            table.insert(out, { path = item.path, from = "diff" })
        end
    end
    local raw = type(call.rawInput) == "table" and call.rawInput or {}
    for _, key in ipairs({ "file_path", "path", "notebook_path" }) do
        if type(raw[key]) == "string" and raw[key] ~= "" then
            table.insert(out, { path = raw[key], from = "input" })
        end
    end
    return out
end

---The paths from the given sources only.
---@param call table
---@param from table<string, true> e.g. `{ location = true, diff = true }`
---@return string[]
function M.paths_from(call, from)
    local out = {} ---@type string[]
    for _, p in ipairs(M.paths(call)) do
        if from[p.from] then
            table.insert(out, p.path)
        end
    end
    return out
end

---The `diff` content items of a call.
---@param call table
---@return table[]
function M.diffs(call)
    local out = {}
    for _, item in ipairs(type(call.content) == "table" and call.content or {}) do
        if type(item) == "table" and item.type == "diff" then
            table.insert(out, item)
        end
    end
    return out
end

---Whether the call changes files: an edit kind, or a diff in its content.
---@param call table
---@return boolean
function M.is_edit(call)
    if call.kind and M.EDIT_KINDS[call.kind] then
        return true
    end
    return #M.diffs(call) > 0
end

---The call's title as one line ("" when it has none).
---@param call table
---@return string
function M.title_line(call)
    return type(call.title) == "string" and text.first_line(call.title) or ""
end

---What's known about a call, with `call`'s fields over it. Agents often send
---just the id in later messages.
---@param known table?
---@param call table?
---@return table
function M.merge(known, call)
    local merged = vim.tbl_extend("force", known or {}, call or {})
    -- Bookkeeping, not part of the tool call.
    merged.decision, merged.reason = nil, nil
    return merged
end

return M
