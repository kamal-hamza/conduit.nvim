--- Reviewed files as records: what became of them, and quickfix items.
local M = {}

---What became of a reviewed file once it's done with.
---@param kept string The diff between the original and what's left ("" when nothing is)
---@param outcomes table<string, true> What was done to its hunks: accepted, rejected
---@return "accepted"|"rejected"|"partial"
function M.file_outcome(kept, outcomes)
    if kept == "" then
        return "rejected"
    end
    return outcomes.rejected and "partial" or "accepted"
end

---Quickfix items: one per hunk, or one per created or deleted file.
---@param files { path: string, existed: boolean, exists: boolean, conflict?: boolean, hunks: conduit.ReviewHunk[] }[]
---@return vim.quickfix.entry[]
function M.review_qf_items(files)
    local items = {} ---@type vim.quickfix.entry[]
    for _, file in ipairs(files) do
        local note = file.conflict and " (conflict: the buffer has unsaved changes)" or ""
        if file.existed ~= file.exists then
            local what = file.exists and "created by the agent" or "deleted by the agent"
            table.insert(items, { filename = file.path, lnum = 1, text = what .. note })
        else
            for _, h in ipairs(file.hunks) do
                table.insert(items, {
                    filename = file.path,
                    lnum = math.max(h.new_start, 1),
                    text = ("+%d −%d%s"):format(h.new_count, h.old_count, note),
                })
            end
        end
    end
    return items
end

return M
