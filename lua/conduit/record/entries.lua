--- Building and merging history entries.
local text = require("conduit.text")

local M = {}

---Entries from the stored JSONL lines, newest first: a line with a known id is
---a patch whose fields override the entry's, and removed entries are dropped.
---@param lines string[]
---@return conduit.HistoryEntry[]
function M.merge_records(lines)
    local by_id, order = {}, {} ---@type table<string, conduit.HistoryEntry>, string[]
    for _, line in ipairs(lines) do
        local ok, record = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
        if ok and type(record) == "table" and type(record.id) == "string" then
            local entry = by_id[record.id]
            if entry then
                for k, v in pairs(record) do
                    entry[k] = v
                end
            elseif record.kind then
                by_id[record.id] = record
                table.insert(order, record.id)
            end
        end
    end
    local out = {}
    for _, id in ipairs(order) do
        local entry = by_id[id]
        if not entry.removed then
            table.insert(out, entry)
        end
    end
    table.sort(out, function(a, b)
        return a.time > b.time or (a.time == b.time and a.id > b.id)
    end)
    return out
end

---The history file name for a working directory, its path made safe as a file name.
---@param cwd string
---@return string
function M.project_file_name(cwd)
    return (cwd:gsub("[^%w%-_.]", "%%")) .. ".jsonl"
end

---The first changed line of a unified diff (1 when it has none).
---@param diff string
---@return integer
function M.change_line(diff)
    return math.max(1, math.floor(tonumber(diff:match("@@ %-%d+,?%d* %+(%d+)")) or 1))
end

---1-based lines of an edit that put `new` at row `first` (0-based).
---@param first integer
---@param new string[]
---@return integer line1, integer line2
function M.edit_range(first, new)
    return first + 1, first + math.max(1, #new)
end

---A terminal as far as the history cares.
---@class conduit.RecordTerminal
---@field command? string
---@field decision? string
---@field isolated? boolean
---@field refused? string
---@field exit? table
---@field exit_description fun(self): string?

---What a request did besides replying: its tool calls and terminal commands.
---@param order string[] Tool call ids in the order they started
---@param tools table<string, table> Tool calls by id
---@param terminals conduit.RecordTerminal[]
---@return { tools?: conduit.HistoryTool[], commands?: conduit.HistoryCommand[] }
function M.activity(order, tools, terminals)
    local out_tools = {} ---@type conduit.HistoryTool[]
    for _, id in ipairs(order) do
        local t = tools[id] or {}
        local title = type(t.title) == "string" and text.first_line(t.title) or ""
        table.insert(out_tools, {
            id = id,
            kind = t.kind,
            title = title ~= "" and title or (t.kind or "tool"),
            status = t.status,
            decision = t.decision,
            reason = t.reason,
        })
    end
    local commands = {} ---@type conduit.HistoryCommand[]
    for _, term in ipairs(terminals) do
        table.insert(commands, {
            command = term.command or "",
            decision = term.decision,
            isolated = term.isolated,
            refused = term.refused,
            exit = term.exit and (term:exit_description() or "ok") or nil,
        })
    end
    return { tools = #out_tools > 0 and out_tools or nil, commands = #commands > 0 and commands or nil }
end

return M
