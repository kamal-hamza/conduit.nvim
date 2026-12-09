--- Diffs between versions of a file: unified diffs for the history, and undoing
--- an agent's reported edits. Pure.
local undo = require("conduit.diff.undo")

local M = {}

local diff_fn = vim.text and vim.text.diff or rawget(vim, "diff")

---Text `a` to text `b` as a unified diff ("" when they're equal).
---@param a string
---@param b string
---@param ctxlen? integer Lines of context (default 3)
---@return string
function M.unified(a, b, ctxlen)
    if a == b then
        return ""
    end
    return diff_fn(a, b, { result_type = "unified", ctxlen = ctxlen or 3 }) --[[@as string]]
end

M.undo_edits = undo.undo_edits

return M
