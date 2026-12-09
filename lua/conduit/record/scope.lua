--- Which entries a list shows: a scope (this buffer or the whole project) and a query.
local M = {}

---@alias conduit.HistoryScope "buffer"|"project"

---Whether `entry` belongs in `scope`: everything for "project", only `file`'s
---entries for "buffer".
---@param entry conduit.HistoryEntry
---@param scope conduit.HistoryScope
---@param file? string
---@return boolean
function M.in_scope(entry, scope, file)
    return scope == "project" or entry.file == file
end

---The scope to open on when none is asked for: `file`'s entries when it has
---any, else the whole project.
---@param entries conduit.HistoryEntry[]
---@param file? string
---@return conduit.HistoryScope
function M.default_scope(entries, file)
    for _, e in ipairs(entries) do
        if e.file == file then
            return "buffer"
        end
    end
    return "project"
end

---The entries in `scope` (default: `default_scope`).
---@param entries conduit.HistoryEntry[]
---@param file? string
---@param scope? conduit.HistoryScope
---@return conduit.HistoryEntry[]
function M.entries_in_scope(entries, file, scope)
    scope = scope or M.default_scope(entries, file)
    return vim.tbl_filter(function(e)
        return M.in_scope(e, scope, file)
    end, entries)
end

---Whether `entry` matches a lowercase filter: its prompt, file, text or diff
---contains it, or it's the entry's kind.
---@param entry conduit.HistoryEntry
---@param q string Lowercase; "" matches everything
---@return boolean
function M.matches_query(entry, q)
    return q == ""
        or entry.prompt:lower():find(q, 1, true) ~= nil
        or entry.file:lower():find(q, 1, true) ~= nil
        or (entry.text or ""):lower():find(q, 1, true) ~= nil
        or (entry.diff or ""):lower():find(q, 1, true) ~= nil
        or entry.kind == q
end

---The entry `count` places after the one with `id` (or after the start when
---it isn't in the list), clamped to the list.
---@param entries conduit.HistoryEntry[]
---@param id? string
---@param count integer
---@return conduit.HistoryEntry?
function M.step_entry(entries, id, count)
    local at = 0
    for i, e in ipairs(entries) do
        if e.id == id then
            at = i
            break
        end
    end
    return entries[math.max(1, math.min(#entries, at + count))]
end

return M
