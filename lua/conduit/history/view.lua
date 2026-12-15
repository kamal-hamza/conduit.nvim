--- Showing history entries: their files, labels, markdown for the sidebar,
--- scopes (this buffer or the whole project) and the quickfix list.
local record = require("conduit.record")

local M = {}

---@param path string
---@return string
local function display(path)
    return vim.fn.fnamemodify(path, ":~:.")
end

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
    return record.location_label(entry, display)
end

---The entry as markdown, for the sidebar and previews.
---@param entry conduit.HistoryEntry
---@return string
function M.entry_markdown(entry)
    return record.entry_markdown(entry, display)
end

M.in_scope = record.in_scope
M.default_scope = record.default_scope
M.entries_in_scope = record.entries_in_scope

M.QF_TITLE = "conduit history"

---Send entries to the quickfix list, then open it the user's way: fire
---QuickFixCmdPost (pattern `conduit`, like `:make` and `:grep` do), so
---`cwindow`-style autocmds run, and if none of them showed the list, open it
---per `history.quickfix`. A plain `:copen`, so the user's own quickfix
---window (quicker, bqf, trouble's replacement) and its placement apply.
---@param entries conduit.HistoryEntry[]
function M.open_qf(entries)
    vim.fn.setqflist({}, " ", { title = M.QF_TITLE, items = record.qf_items(entries) })
    vim.api.nvim_exec_autocmds("QuickFixCmdPost", { pattern = "conduit", modeline = false })
    if vim.fn.getqflist({ winid = 0 }).winid ~= 0 then
        return
    end
    local open = require("conduit.config").options.history.quickfix
    if open == false then
        return
    elseif type(open) == "function" then
        local ok, err = pcall(open, M.QF_TITLE)
        if not ok then
            require("conduit.log").warn("history.quickfix failed: " .. tostring(err))
        end
        return
    end
    vim.cmd("copen")
end

return M
