--- Undo history entries: put a file back as it was before an edit or change,
--- but only while it still holds what the agent wrote.
local fs = require("conduit.fs")
local history = require("conduit.history")
local review = require("conduit.review")
local view = require("conduit.history.view")

local M = {}

---@param path string
---@param text string
---@return boolean ok
local function write_file_text(path, text)
    local _, err = fs.write_text_file({ path = path, content = text })
    return err == nil
end

---Put a change's file back as it was, if it still holds what the agent wrote.
---@param entry conduit.HistoryEntry
---@return boolean reverted
local function revert_change(entry)
    if entry.deleted_file then
        if not entry.before then
            vim.notify("[conduit] the file was too large to keep; restore it with git", vim.log.levels.WARN)
            return false
        elseif vim.uv.fs_stat(entry.file) then
            vim.notify("[conduit] the file exists again; not reverting", vim.log.levels.WARN)
            return false
        end
        return write_file_text(entry.file, entry.before)
    end
    if entry.after == nil or (not entry.created and entry.before == nil) then
        vim.notify("[conduit] the file was too large to keep; revert it with git", vim.log.levels.WARN)
        return false
    end
    if fs.current_text(entry.file) ~= entry.after then
        vim.notify("[conduit] the file changed since the agent's edit; not reverting", vim.log.levels.WARN)
        return false
    end
    if entry.created then
        local buf = fs.find_buf(entry.file)
        os.remove(entry.file)
        if buf then
            vim.api.nvim_buf_delete(buf, { force = true })
        end
        return true
    end
    return write_file_text(entry.file, assert(entry.before))
end

---Undo an edit or change, if the file still holds what it wrote.
---@param entry conduit.HistoryEntry
---@return boolean reverted
function M.revert_entry(entry)
    if entry.outcome == "reverted" then
        vim.notify("[conduit] already reverted", vim.log.levels.INFO)
        return false
    elseif entry.kind == "change" then
        if not revert_change(entry) then
            return false
        end
        -- A change still under review is done with.
        local file = review.files[fs.canonical_path(entry.file)] ---@type conduit.ReviewFile?
        if file then
            review.refresh_file(entry.file)
        end
    elseif entry.old then
        local buf = view.load_entry_buf(entry)
        local new, old = entry.new or {}, entry.old or {}
        if not buf then
            return false
        end
        local first = entry.line1 - 1
        local current = vim.api.nvim_buf_get_lines(buf, first, first + #new, false)
        if not vim.deep_equal(current, new) then
            vim.notify("[conduit] those lines changed since the edit; not reverting", vim.log.levels.WARN)
            return false
        end
        vim.api.nvim_buf_set_lines(buf, first, first + #new, false, old)
    else
        vim.notify("[conduit] only edits and changes can be reverted", vim.log.levels.WARN)
        return false
    end
    history.set_entry_outcome(entry.id, "reverted")
    entry.outcome = "reverted"
    return true
end

return M
