--- A small floating prompt with `@` mention completion, used instead of
--- vim.ui.input for inline requests.
local acp = require("conduit.acp")
local backdrop = require("conduit.ui.backdrop")
local completion = require("conduit.mentions.completion")
local component = require("conduit.ui.component")
local hl = require("conduit.ui.hl")
local input = require("conduit.input")
local status = require("conduit.ui.status")
local surface = require("conduit.ui.surface")

local M = {}

---@alias conduit.InlineMode "auto"|"edit"|"ask"

local modes = { "auto", "edit", "ask" }

-- One line of text plus the border: the least room the float needs.
local MIN_ROOM = 3
local MAX_HEIGHT = 8

---@class conduit.PromptAnchor
---@field win integer Window showing the range
---@field first integer 0-based first row of the range
---@field last integer 0-based last row of the range

---@class conduit.PromptOpts
---@field mode? conduit.InlineMode Initial mode; omit for a prompt without modes
---@field anchor? conduit.PromptAnchor Range to open next to; defaults to the cursor
---@field modal? boolean Centre the prompt in the editor over a darkened backdrop (`:Conduit`)
---@field commands? fun(): conduit.Command[] Agent commands to complete after a leading `/`
---@field options? fun(): conduit.Option[] Session options the request will use (model and effort
---are shown in the title)
---@field on_submit fun(text: string, mode?: conduit.InlineMode)

---Accept the open completion item, if any.
---@return boolean accepted
local function accept_completion()
    local ok, cmp = pcall(require, "blink.cmp")
    if ok and package.loaded["blink.cmp"] and cmp.is_menu_visible() then
        cmp.accept()
        return true
    end
    if vim.fn.pumvisible() == 1 then
        vim.api.nvim_feedkeys(vim.keycode("<C-y>"), "n", false)
        return true
    end
    return false
end

---A leading `?` forces ask mode and `!` forces edit mode.
M.parse_prefix = input.parse_prefix

---Window-relative screen row (1-based) of 0-based buffer `row`, if visible.
---@param win integer
---@param row integer
---@return integer?
local function win_row(win, row)
    local pos = vim.fn.screenpos(win, row + 1, 1)
    if pos.row == 0 then
        return nil
    end
    return math.floor(pos.row - vim.fn.win_screenpos(win)[1] + 1)
end

---Where to open: under the range, else over it, else at the cursor. Opening
---at the cursor alone often covers the very lines the request is about.
---@param anchor? conduit.PromptAnchor
---@return vim.api.keyset.win_config
function M.float_placement(anchor)
    if anchor and vim.api.nvim_win_is_valid(anchor.win) then
        local height = vim.api.nvim_win_get_height(anchor.win)
        local below = win_row(anchor.win, anchor.last)
        if below and height - below >= MIN_ROOM then
            return { relative = "win", win = anchor.win, bufpos = { anchor.last, 0 }, row = 1, col = 0 }
        end
        local above = win_row(anchor.win, anchor.first)
        if above and above - 1 >= MIN_ROOM then
            return {
                relative = "win",
                win = anchor.win,
                bufpos = { anchor.first, 0 },
                row = 0,
                col = 0,
                anchor = "SW",
            }
        end
    end
    return { relative = "cursor", row = 1, col = 0 }
end

---@param opts conduit.PromptOpts
---@return integer buf, integer win
function M.open(opts)
    hl.setup()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].filetype = "conduit_input"
    vim.diagnostic.enable(false, { bufnr = buf })
    pcall(vim.treesitter.start, buf, "markdown")
    completion.attach_completion(buf, { commands = opts.commands })

    local mode = opts.mode

    ---The mode the request will be sent in, after any `?`/`!` prefix.
    ---@return conduit.InlineMode?
    local function effective_mode()
        local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
        if mode and opts.commands and input.split_command(first) then
            -- Agent commands run as-is and answer in a float (see `inline.run`).
            return "ask"
        end
        return select(2, M.parse_prefix(first, mode))
    end

    ---@return conduit.Chunks? chunks Nil when there's nothing to show (follow-ups)
    local function title_chunks()
        local list = opts.options and opts.options() or {}
        local function current_choice(key)
            local option = acp.options.find_option(list, key)
            return option and option.current and acp.options.current_choice_name(option) or nil
        end
        local shown = effective_mode()
        local spans = component.render("PromptTitle", {
            mode = shown,
            model = current_choice("model"),
            effort = current_choice("thought_level"),
        })
        local chunks = surface.chunks(spans)
        return #chunks > 0 and chunks or nil
    end

    local anchor_win = opts.anchor and opts.anchor.win or vim.api.nvim_get_current_win()
    ---Centred in the window the prompt was opened from (the editor if it's gone),
    ---for modal prompts with `height` lines.
    ---@param height integer
    ---@return vim.api.keyset.win_config
    local function modal_config(height)
        if vim.api.nvim_win_is_valid(anchor_win) and vim.api.nvim_win_get_config(anchor_win).relative == "" then
            local place = hl.modal_placement(height, anchor_win)
            return { relative = "win", win = anchor_win, row = place.row, col = place.col, width = place.width }
        end
        local place = hl.modal_placement(height)
        return { relative = "editor", row = place.row, col = place.col, width = place.width }
    end
    local placement = opts.modal and modal_config(1)
        or vim.tbl_extend("force", M.float_placement(opts.anchor), { width = hl.prompt_width(anchor_win) })
    local win_opts = vim.tbl_extend("force", placement, {
        height = 1,
        style = "minimal",
        border = hl.border(),
    })
    local shade = opts.modal and backdrop.open() or nil
    local title = title_chunks()
    if title then
        win_opts.title, win_opts.title_pos = title, "left"
    end
    local win = vim.api.nvim_open_win(buf, true, win_opts)
    vim.wo[win].wrap = true
    vim.wo[win].winhighlight = hl.WINHIGHLIGHT

    local shown_mode = effective_mode()
    local function update_title()
        shown_mode = effective_mode()
        local chunks = title_chunks()
        if chunks and vim.api.nvim_win_is_valid(win) then
            vim.api.nvim_win_set_config(win, { title = chunks, title_pos = "left" })
        end
    end
    -- The model and effort arrive once the agent has opened a session.
    local status_sub = status.subscribe(update_title)
    local resize_au ---@type integer?
    vim.api.nvim_create_autocmd("BufWipeout", {
        buffer = buf,
        once = true,
        callback = function()
            status.unsubscribe(status_sub)
            backdrop.close(shade)
            if resize_au then
                pcall(vim.api.nvim_del_autocmd, resize_au)
            end
        end,
    })
    local function refresh()
        if not vim.api.nvim_win_is_valid(win) then
            return
        end
        if effective_mode() ~= shown_mode then
            update_title()
        end
        -- Grow with the text.
        local height = vim.api.nvim_win_text_height(win, {}).all
        height = math.max(1, math.min(MAX_HEIGHT, height))
        if opts.modal then
            -- Stay centred as it grows.
            vim.api.nvim_win_set_config(win, vim.tbl_extend("force", modal_config(height), { height = height }))
        else
            vim.api.nvim_win_set_height(win, height)
        end
    end
    if opts.modal then
        -- Editor resizes and split resizes both move the window it's centred in.
        resize_au = vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
            callback = function()
                if shade then
                    backdrop.resize(shade)
                end
                refresh()
            end,
        })
    end

    local function close()
        if vim.api.nvim_win_is_valid(win) then
            vim.api.nvim_win_close(win, true)
        end
        backdrop.close(shade)
    end
    local function submit()
        local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
        vim.cmd.stopinsert()
        close()
        local final, final_mode = M.parse_prefix(text, mode)
        if final ~= "" then
            -- Leave the float before acting, so edits land in the original window.
            vim.schedule(function()
                opts.on_submit(final, final_mode)
            end)
        end
    end

    ---@param modes_ string|string[]
    ---@param lhs string
    ---@param fn fun()
    ---@param desc string
    local function map(modes_, lhs, fn, desc)
        vim.keymap.set(modes_, lhs, fn, { buffer = buf, nowait = true, desc = "conduit: " .. desc })
    end
    map({ "i", "n" }, "<CR>", function()
        if not accept_completion() then
            submit()
        end
    end, "send")
    map("i", "<S-CR>", function()
        vim.api.nvim_put({ "", "" }, "c", false, true)
    end, "new line")
    if mode then
        map({ "i", "n" }, "<C-t>", function()
            local i = (vim.fn.index(modes, mode) + 1) % #modes
            mode = modes[i + 1]
            update_title()
        end, "cycle mode")
    end
    map("n", "<Esc>", close, "close")
    map("n", "q", close, "close")
    map("i", "<C-c>", function()
        vim.cmd.stopinsert()
        close()
    end, "cancel")

    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { buffer = buf, callback = refresh })
    vim.api.nvim_create_autocmd("WinLeave", {
        buffer = buf,
        callback = function()
            -- Leaving for another window closes the prompt; floats (completion docs, ...) don't.
            vim.schedule(function()
                local cur = vim.api.nvim_get_current_win()
                if cur ~= win and vim.api.nvim_win_get_config(cur).relative == "" then
                    close()
                end
            end)
        end,
    })

    refresh()
    vim.cmd.startinsert()
    return buf, win
end

return M
