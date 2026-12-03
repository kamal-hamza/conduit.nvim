--- Showing history entries: their files, labels, markdown for the sidebar,
--- scopes (this buffer or the whole project) and the quickfix list.
local M = {}

---The buffer of `entry`'s file, loaded.
---@param entry conduit.HistoryEntry
---@return integer?
function M.load_entry_buf(entry)
    if entry.file == "" or (vim.fn.filereadable(entry.file) == 0 and vim.fn.bufexists(entry.file) == 0) then
        return nil
    end
    local buf = vim.fn.bufadd(entry.file)
    vim.fn.bufload(buf)
    return buf
end

---Open `entry`'s file at its range in `win` (default: the current window).
---@param entry conduit.HistoryEntry
---@param win? integer
function M.jump_to_entry(entry, win)
    local buf = M.load_entry_buf(entry)
    if not buf then
        return vim.notify("[conduit] that entry's file is gone", vim.log.levels.WARN)
    end
    win = win or vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    local line = math.max(1, math.min(entry.line1 or 1, vim.api.nvim_buf_line_count(buf)))
    vim.api.nvim_win_set_cursor(win, { line, 0 })
end

---Where an entry applies, for lists.
---@param entry conduit.HistoryEntry
---@return string
function M.location_label(entry)
    local name = entry.file ~= "" and vim.fn.fnamemodify(entry.file, ":~:.") or "[No Name]"
    if entry.kind == "change" then
        return name
    end
    return ("%s:%d-%d"):format(name, entry.line1, entry.line2)
end

---@param entry conduit.HistoryEntry
---@return string[]
local function activity_lines(entry)
    local out = {} ---@type string[]
    for _, t in ipairs(entry.tools or {}) do
        local note = t.decision and (" (%s)"):format(t.decision) or ""
        table.insert(
            out,
            ("- %s `%s`%s%s"):format(t.kind or "tool", t.title, t.status and (" " .. t.status) or "", note)
        )
    end
    for _, c in ipairs(entry.commands or {}) do
        local note ---@type string
        if c.refused then
            note = "refused: " .. c.refused
        else
            local bits = { c.decision, c.isolated and "isolated" or "not isolated", c.exit }
            note = table.concat(
                vim.tbl_filter(function(s)
                    return s ~= nil
                end, bits),
                ", "
            )
        end
        table.insert(out, ("- ran `%s` (%s)"):format(c.command, note))
    end
    return out
end

---The entry as markdown, for the sidebar and previews.
---@param entry conduit.HistoryEntry
---@return string
function M.entry_markdown(entry)
    local prompt = (entry.prompt:gsub("\n.*", ""))
    local parts = {
        prompt ~= "" and ("**%s** · %s"):format(prompt, M.location_label(entry))
            or ("**%s**"):format(M.location_label(entry)),
    }
    if entry.outcome and entry.outcome ~= "pending" then
        table.insert(parts, "_" .. entry.outcome .. "_")
    end
    if entry.text then
        table.insert(parts, entry.text)
    end
    if entry.old or entry.new then
        local diff = {}
        for _, l in ipairs(entry.old or {}) do
            table.insert(diff, "-" .. l)
        end
        for _, l in ipairs(entry.new or {}) do
            table.insert(diff, "+" .. l)
        end
        table.insert(parts, "```diff\n" .. table.concat(diff, "\n") .. "\n```")
    end
    if entry.diff and entry.diff ~= "" then
        local what = entry.created and "Created" or entry.deleted_file and "Deleted" or "Changed"
        table.insert(parts, ("%s by %s:"):format(what, entry.agent or "the agent"))
        table.insert(parts, "```diff\n" .. entry.diff:gsub("\n$", "") .. "\n```")
    end
    local activity = activity_lines(entry)
    if #activity > 0 then
        table.insert(parts, "Tools:\n" .. table.concat(activity, "\n"))
    end
    return table.concat(parts, "\n\n")
end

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

---Send entries to the quickfix list.
---@param entries conduit.HistoryEntry[]
function M.open_qf(entries)
    local items = {}
    for _, e in ipairs(entries) do
        table.insert(items, {
            filename = e.file,
            lnum = e.line1 or 1,
            end_lnum = e.line2,
            text = ("%s: %s"):format(e.kind, (e.prompt:gsub("\n.*", ""))),
        })
    end
    vim.fn.setqflist({}, " ", { title = "conduit history", items = items })
    vim.cmd("botright copen")
end

return M
