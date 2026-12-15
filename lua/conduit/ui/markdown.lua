--- Markdown in the answer sidebar, through whatever the user already has.
--- conduit doesn't render markdown itself and knows no renderer by API: the
--- sidebar is a markdown buffer, so renderers, ftplugins and previewers attach
--- the way they do to any markdown file, with the user's own config. Without
--- one, answers stay raw markdown (with treesitter highlighting).
---
--- Two things differ from a file, and this module covers them:
--- - Text is written programmatically into a buffer that isn't current, which
---   fires no TextChanged; `changed()` fires it for the buffer (debounced).
--- - Some plugins skip `nofile` buffers by default. `GATES` lists those, with
---   the one call that attaches them when the user's config would otherwise
---   include the buffer. It's a convenience, not a dependency.
local config = require("conduit.config")

local M = {}

---How long to wait after a write before telling renderers, in ms.
M.DEBOUNCE = 50

---Plugins that skip `nofile` buffers by default.
---@type { module: string, attach: fun(buf: integer, ft: string) }[]
local GATES = {
    {
        module = "markview",
        attach = function(buf, ft)
            ---@diagnostic disable-next-line: unresolved-require
            local spec = require("markview.spec")
            local filetypes = spec.get({ "preview", "filetypes" }, { fallback = {}, ignore_enable = true })
            if not vim.list_contains(filetypes, ft) then
                return
            end
            -- attach() keeps the user's `preview.enable`, modes and hybrid mode.
            ---@diagnostic disable-next-line: unresolved-require
            require("markview.actions").attach(buf)
        end,
    },
}

---@type table<integer, uv.uv_timer_t>
local timers = {}

---The sidebar's filetype.
---@return string
function M.filetype()
    return config.options.ui.sidebar.filetype
end

---Set the buffer's filetype from inside `win`, so ftplugins (and FileType
---autocmds) that set window options set them on the sidebar, not on the
---window that happens to be current. Runs again each time the sidebar opens:
---window options don't follow a buffer into a new window.
---@param buf integer
---@param win integer
function M.setup(buf, win)
    local ft = M.filetype()
    vim.api.nvim_win_call(win, function()
        vim.bo[buf].filetype = ft
    end)
    if ft ~= "markdown" then
        -- Only markdown's ftplugin starts treesitter; the parser is registered
        -- for `conduit` in plugin/conduit.lua.
        pcall(vim.treesitter.start, buf, "markdown")
    end
    for _, gate in ipairs(GATES) do
        if package.loaded[gate.module] then
            local ok, err = pcall(gate.attach, buf, ft)
            if not ok then
                require("conduit.log").debug(("markdown: attaching %s failed: %s"):format(gate.module, err))
            end
        end
    end
end

---Tell renderers that `buf` changed (debounced). Writes from code to a buffer
---that isn't current fire no TextChanged; plugins that use nvim_buf_attach
---see them anyway, the rest listen for TextChanged.
---@param buf integer
function M.changed(buf)
    local timer = timers[buf]
    if not timer then
        timer = assert(vim.uv.new_timer())
        timers[buf] = timer
    end
    timer:stop()
    timer:start(
        M.DEBOUNCE,
        0,
        vim.schedule_wrap(function()
            if not vim.api.nvim_buf_is_valid(buf) then
                timer:close()
                timers[buf] = nil
                return
            end
            -- Only while it's shown: renderers draw again on BufWinEnter.
            if #vim.fn.win_findbuf(buf) == 0 then
                return
            end
            vim.api.nvim_buf_call(buf, function()
                vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf, modeline = false })
            end)
        end)
    )
end

return M
