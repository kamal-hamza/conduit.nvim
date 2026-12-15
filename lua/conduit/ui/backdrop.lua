--- A dark layer over the whole editor, under a modal float: the editor stays
--- visible through it (`ui.modal.backdrop`), dimmed, the way web modals do it.
local config = require("conduit.config")
local hl = require("conduit.ui.hl")

local M = {}

-- Under the prompt (48, floats default to 50) and over everything else.
local ZINDEX = 45

---@return vim.api.keyset.win_config
local function editor_config()
    return {
        relative = "editor",
        row = 0,
        col = 0,
        width = vim.o.columns,
        -- Leave the command line visible.
        height = math.max(1, vim.o.lines - vim.o.cmdheight),
    }
end

---Open a backdrop, unless `ui.modal.backdrop` is false.
---@return integer? win
function M.open()
    local blend = config.options.ui.modal.backdrop
    if blend == false then
        return nil
    end
    hl.setup()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    local win = vim.api.nvim_open_win(
        buf,
        false,
        vim.tbl_extend("force", editor_config(), {
            style = "minimal",
            border = "none",
            focusable = false,
            zindex = ZINDEX,
            noautocmd = true,
        })
    )
    vim.wo[win].winhighlight = "Normal:ConduitBackdrop,NormalFloat:ConduitBackdrop"
    vim.wo[win].winblend = math.floor(math.max(0, math.min(100, tonumber(blend) or 60)))
    return win
end

---Fit `win` to the editor again (after a resize).
---@param win integer
function M.resize(win)
    if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_set_config(win, editor_config())
    end
end

---@param win? integer
function M.close(win)
    if win and vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
    end
end

return M
