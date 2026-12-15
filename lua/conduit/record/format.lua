--- History entries as text: labels, markdown and quickfix items.
local text = require("conduit.text")

local M = {}

---@param path string
---@return string
local function as_is(path)
    return path
end

---Where an entry applies, for lists.
---@param entry conduit.HistoryEntry
---@param display? fun(path: string): string How to show the file (default: as is)
---@return string
function M.location_label(entry, display)
    local name = entry.file ~= "" and (display or as_is)(entry.file) or "[No Name]"
    if entry.kind == "change" or entry.project then
        -- Project requests are about the whole file (and beyond), not lines.
        return name
    end
    return ("%s:%d-%d"):format(name, entry.line1, entry.line2)
end

---What an entry was about, in one line: its prompt's first line, and for
---changes whether the file was created, deleted or changed.
---@param entry conduit.HistoryEntry
---@return string
function M.entry_summary(entry)
    local prompt = (entry.prompt:gsub("\n.*", ""))
    if entry.kind == "change" then
        local what = entry.created and "created" or entry.deleted_file and "deleted" or "changed"
        return prompt ~= "" and ("%s · %s"):format(what, prompt) or what
    end
    return prompt
end

---An entry as one line of plain text, for pickers (`vim.ui.select` and the
---like): kind, where, what, outcome and age.
---@param entry conduit.HistoryEntry
---@param now integer Unix time
---@param display? fun(path: string): string
---@return string
function M.entry_label(entry, now, display)
    local name = entry.file ~= "" and (display or as_is)(entry.file) or "[No Name]"
    local where = (entry.kind == "change" or entry.project) and name or ("%s:%d"):format(name, entry.line1 or 1)
    local outcome = entry.outcome and entry.outcome ~= "pending" and (" (%s)"):format(entry.outcome) or ""
    local age = text.age(math.floor(math.max(0, now - entry.time)))
    return ("%-6s %s  %s%s · %s"):format(entry.kind, where, M.entry_summary(entry), outcome, age)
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
---@param display? fun(path: string): string
---@return string
function M.entry_markdown(entry, display)
    local prompt = (entry.prompt:gsub("\n.*", ""))
    local where = M.location_label(entry, display)
    local parts = {
        prompt ~= "" and ("**%s** · %s"):format(prompt, where) or ("**%s**"):format(where),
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

---Quickfix items for entries.
---@param entries conduit.HistoryEntry[]
---@return vim.quickfix.entry[]
function M.qf_items(entries)
    local items = {} ---@type vim.quickfix.entry[]
    for _, e in ipairs(entries) do
        table.insert(items, {
            filename = e.file,
            lnum = e.line1 or 1,
            end_lnum = e.line2,
            text = ("%s: %s"):format(e.kind, (e.prompt:gsub("\n.*", ""))),
        })
    end
    return items
end

return M
