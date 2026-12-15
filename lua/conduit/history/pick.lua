--- `:Conduit history`: lists the entries the way `history.picker` says, in
--- conduit's own float, through `vim.ui.select` (so whatever picker the user
--- routes that to), or by handing items and actions to the user's function.
local config = require("conduit.config")
local log = require("conduit.log")

local M = {}

---@param path string
---@return string
local function display(path)
    return vim.fn.fnamemodify(path, ":~:.")
end

---The entries in `scope` as picker items, newest first.
---@param opts? { scope?: conduit.HistoryScope }
---@return conduit.HistoryItem[] items, conduit.HistoryScope scope, string file
function M.items(opts)
    local history = require("conduit.history")
    local record = require("conduit.record")
    local file = vim.api.nvim_buf_get_name(0)
    local entries = history.load()
    local scope = opts and opts.scope or record.default_scope(entries, file)
    local now = os.time()
    local items = {} ---@type conduit.HistoryItem[]
    for _, entry in ipairs(record.entries_in_scope(entries, file, scope)) do
        items[#items + 1] = {
            entry = entry,
            text = record.entry_label(entry, now, display),
            preview = record.entry_markdown(entry, display),
            filename = entry.file,
            lnum = entry.line1 or 1,
            end_lnum = entry.line2 or entry.line1 or 1,
        }
    end
    return items, scope, file
end

---@param items conduit.HistoryItem[]
---@param ctx conduit.HistoryPickerCtx
local function select(items, ctx)
    if #items == 0 then
        local where = ctx.scope == "buffer" and "this buffer" or "this project"
        return vim.notify(("[conduit] no history for %s"):format(where), vim.log.levels.INFO)
    end
    vim.ui.select(items, {
        prompt = "conduit history",
        kind = "conduit_history",
        format_item = function(item)
            return item.text
        end,
    }, function(item)
        if item then
            ctx.actions.show(item.entry)
        end
    end)
end

---Open the history list (the current buffer's entries, or the project's when
---it has none).
---@param opts? { scope?: conduit.HistoryScope }
function M.open(opts)
    local picker = config.options.history.picker
    if picker == "float" or picker == nil then
        return require("conduit.ui.history_float").open(opts)
    end
    local origin = vim.api.nvim_get_current_win()
    local items, scope, file = M.items(opts)
    ---@type conduit.HistoryPickerCtx
    local ctx = { scope = scope, file = file, actions = require("conduit.history.actions").new(origin) }
    if picker == "select" then
        return select(items, ctx)
    elseif type(picker) == "function" then
        local ok, err = pcall(picker, items, ctx)
        if ok then
            return
        end
        log.warn(("history.picker failed (%s); using conduit's list"):format(tostring(err)))
    else
        log.warn(("unknown history.picker %q; using conduit's list"):format(tostring(picker)))
    end
    return require("conduit.ui.history_float").open(opts)
end

return M
