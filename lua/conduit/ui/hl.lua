--- Highlight groups and small helpers shared by conduit's floats and inline
--- decorations: window borders, title badges and key hints.
local config = require("conduit.config")
local model = require("conduit.model")

local M = {}

---@type table<string, vim.api.keyset.highlight>
local GROUPS = {
    ConduitNormal = { link = "NormalFloat" },
    ConduitBorder = { link = "FloatBorder" },
    ConduitTitle = { link = "FloatTitle" },
    ConduitAgent = { link = "Title" },
    ConduitContext = { link = "Comment" },
    ConduitHintKey = { link = "Special" },
    ConduitHintDesc = { link = "Comment" },
    ConduitPlaceholder = { link = "Comment" },
    ConduitSpinner = { link = "DiagnosticInfo" },
    ConduitInlinePending = { link = "CursorLine" },
    ConduitInlineSign = { link = "DiagnosticInfo" },
    ConduitInlineStatus = { link = "Comment" },
    ConduitMuted = { link = "Comment" },
    ConduitTitleText = { link = "Title" },
    ConduitInlineAdded = { link = "DiffAdd" },
    ConduitBackdrop = { bg = "#000000", ctermbg = 0 },
    -- The prompt's header row (model, effort, mode), inside its border.
    ConduitPromptHeader = { link = "ConduitNormal" },
    ConduitPromptInfo = { link = "ConduitMuted" },
    ConduitPickerCursor = { link = "CursorLine" },
    ConduitPickerCurrent = { link = "Special" },
    ConduitPickerIndex = { link = "Comment" },
    ConduitHistoryAnswer = { link = "DiagnosticInfo" },
    ConduitHistoryEdit = { link = "DiagnosticWarn" },
    ConduitHistoryChange = { link = "DiagnosticHint" },
}

---Glyph sets: `ui.icons = true` (Unicode, in most fonts), `false` (ASCII) or
---`"nerd"` (Nerd Font glyphs where they exist, Unicode for the rest).
local GLYPHS = {
    unicode = {
        model = "◆",
        thought_level = "◐",
        effort = "◐",
        mode = "⏵",
        current = "●",
        pending = "○",
        in_progress = "◐",
        completed = "✓",
        failed = "✗",
        answer = "?",
        edit = "~",
        change = "±",
    },
    ascii = {
        model = "",
        thought_level = "",
        effort = "",
        mode = "",
        current = "*",
        pending = "o",
        in_progress = "~",
        completed = "+",
        failed = "x",
        answer = "?",
        edit = "~",
        change = "+",
    },
    nerd = {
        model = "󰚩",
        effort = "󰓅",
        thought_level = "󰓅",
        mode = "󰘳",
    },
}

---The glyph for `name` in the configured set.
---@param name string
---@return string
function M.glyph(name)
    local icons = config.options.ui.icons
    if icons == false then
        return GLYPHS.ascii[name] or ""
    elseif icons == "nerd" then
        return GLYPHS.nerd[name] or GLYPHS.unicode[name] or ""
    end
    return GLYPHS.unicode[name] or ""
end

local function apply_highlights()
    for name, spec in pairs(GROUPS) do
        vim.api.nvim_set_hl(0, name, vim.tbl_extend("force", spec, { default = true }))
    end
end

local did_setup = false

---Define the highlight groups, and redefine them after `:colorscheme` (which
---clears everything, `default` links included). Idempotent.
function M.setup()
    if did_setup then
        return
    end
    did_setup = true
    apply_highlights()
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("conduit.hl", { clear = true }),
        callback = apply_highlights,
    })
end

---`winhighlight` for conduit floats, so they can be themed separately.
M.WINHIGHLIGHT = "NormalFloat:ConduitNormal,FloatBorder:ConduitBorder,FloatTitle:ConduitTitle"

---The highlight for a prompt's border and title. A border cell is a whole
---cell: with the float's own background it shows as a band around the line.
---Its background is what surrounds the prompt instead (the editor's, dimmed
---by the backdrop for modals), so the line itself is the prompt's edge.
---Without a known background (transparent terminals) it keeps the float's.
---@param modal? boolean
---@return string group
function M.prompt_border(modal)
    M.setup()
    local name = modal and "ConduitModalBorder" or "ConduitInlineBorder"
    local border = vim.api.nvim_get_hl(0, { name = "ConduitBorder", link = false })
    local bg = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).bg
    local backdrop = config.options.ui.modal.backdrop
    if modal and bg and backdrop ~= false then
        local shade = vim.api.nvim_get_hl(0, { name = "ConduitBackdrop", link = false }).bg or 0
        bg = model.blend(shade, bg, math.floor(math.max(0, math.min(100, tonumber(backdrop) or 60))))
    end
    vim.api.nvim_set_hl(0, name, {
        fg = border.fg,
        ctermfg = border.ctermfg,
        bg = bg or border.bg,
        bold = border.bold,
    })
    return name
end

-- Borders without a top edge can't hold a title (nvim_open_win errors).
local NO_TITLE = { [""] = true, none = true, shadow = true }

---Border for floats with a title (prompts, pickers): `ui.border` when set, else
---the user's 'winborder', else rounded.
---@return conduit.Border?
function M.border()
    local border = config.options.ui.border
    if border then
        return border
    end
    return NO_TITLE[vim.o.winborder] and "rounded" or nil
end

---Border for content floats (history list, help): none unless `ui.border` is set.
---@return conduit.Border
function M.content_border()
    return config.options.ui.border or "none"
end

---Width of an inline prompt shown over `win`: `ui.inline.width` clamped to the
---window, and never wider than the editor.
---@param win integer
---@return integer
function M.prompt_width(win)
    local avail = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_width(win) - 4 or vim.o.columns
    return model.prompt_width(config.options.ui.inline.width, avail, vim.o.columns)
end

---Placement of the modal prompt with `height` text lines: centred in `win`, or
---in the editor when `win` is gone. Relative to `win` when it's given.
---@param height integer
---@param win? integer
---@return { row: integer, col: integer, width: integer }
function M.modal_placement(height, win)
    local limits = config.options.ui.modal.width
    if win and vim.api.nvim_win_is_valid(win) then
        local w, h = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
        return model.modal_placement(limits, height, w, h)
    end
    return model.modal_placement(limits, height, vim.o.columns, vim.o.lines - vim.o.cmdheight)
end

---Footer chunks for key hints, e.g. `{ { "<CR>", "send" }, { "q", "close" } }`.
M.key_hint_chunks = model.key_hint_chunks

return M
