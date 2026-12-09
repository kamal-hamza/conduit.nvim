--- Undoing an agent's reported edits on the text it left, to recover what was
--- there before (the agent can write a file before its tool call reaches us).
local text = require("conduit.text")

local M = {}

---An edit as an agent reports it in a tool call's `diff` content.
---@class conduit.ReportedEdit
---@field old_text? string Nil when the edit created the file
---@field new_text string

---Undo `edits` (in the order they were made) on `current`. Returns the text
---before them, or `created` when the first undone edit created the file.
---An edit is undone only when its new text appears exactly once: undoing
---another copy would corrupt the file.
---@param current string
---@param edits conduit.ReportedEdit[]
---@return string? before Nil when nothing could be undone
---@return boolean created
function M.undo_edits(current, edits)
    local out, undone = current, false
    for i = #edits, 1, -1 do
        local e = edits[i]
        local new = text.strip_trailing_newline(e.new_text)
        if e.old_text == nil then
            if out == new then
                return nil, true
            end
        elseif e.old_text ~= e.new_text then
            local s, f = out:find(new, 1, true)
            if s and f and not out:find(new, f + 1, true) then
                out = out:sub(1, s - 1) .. text.strip_trailing_newline(e.old_text) .. out:sub(f + 1)
                undone = true
            end
        end
    end
    return undone and out or nil, false
end

return M
