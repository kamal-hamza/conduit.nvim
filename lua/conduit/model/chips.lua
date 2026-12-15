--- Mention chips without the editor: their labels, their colours from the
--- theme's, and which icon plugin draws their icons. Pure.
local color = require("conduit.model.color")

local M = {}

-- How much of the background shows through a chip's accent colour: a light tint.
M.TINT = 80

---What a mention in the prompt refers to.
---@class conduit.ChipTarget
---@field kind "file"|"dir"|"image"|"special"
---@field name string The special's name, or the path relative to the root
---@field summary? string A few words on what a special will send (`3`, `picker.lua:12-30`)
---@field empty? boolean Nothing would be sent (no selection, a closed buffer)
---@field icon_name? string File whose icon a special borrows (`@buffer`'s file)

---@param path string
---@return string[]
local function path_parts(path)
    return vim.split((path:gsub("/+$", "")), "/", { plain = true, trimempty = true })
end

---@param parts string[]
---@param n integer
---@return string
local function tail(parts, n)
    return table.concat(parts, "/", math.max(1, #parts - n + 1))
end

---Short labels for chips: a special's name (with its summary), or the last part
---of a path, plus as many parent directories as it takes to tell paths apart
---(`mentions/init.lua` and `input/init.lua`). Directories end in `/`.
---@param targets conduit.ChipTarget[]
---@return string[]
function M.chip_labels(targets)
    -- Each path's parts, by index, with its name to tell the same path from a clash.
    local paths = {} ---@type table<integer, { name: string, parts: string[] }>
    for i, t in ipairs(targets) do
        if t.kind ~= "special" then
            paths[i] = { name = t.name, parts = path_parts(t.name) }
        end
    end
    local labels = {} ---@type string[]
    for i, t in ipairs(targets) do
        local mine = paths[i]
        if not mine then
            labels[i] = t.summary and t.summary ~= "" and (t.name .. " · " .. t.summary) or t.name
        else
            local n = 1
            local function clashes()
                for j, other in pairs(paths) do
                    if j ~= i and other.name ~= mine.name and tail(other.parts, n) == tail(mine.parts, n) then
                        return true
                    end
                end
                return false
            end
            while n < #mine.parts and clashes() do
                n = n + 1
            end
            labels[i] = tail(mine.parts, n) .. (t.kind == "dir" and "/" or "")
        end
    end
    return labels
end

---Highlight attributes, as `nvim_get_hl` returns them.
---@class conduit.HlAttrs
---@field fg? integer
---@field bg? integer
---@field ctermfg? integer
---@field ctermbg? integer

---A chip's highlight, for `nvim_set_hl`.
---@class conduit.ChipColors: conduit.HlAttrs
---@field underline? boolean
---@field cterm? { underline?: boolean }

---A chip's colours from its accent group: the accent's text on a tint of it
---over the prompt's background `bg`. An accent with a background of its own
---(set by the user) is kept as it is; one that only repeats a plain background
---(`plain`, e.g. the editor's: many themes set it on every group) isn't its
---own. Without a background to tint (transparent floats) the chip is
---underlined instead; so it is without 'termguicolors'.
---@param accent conduit.HlAttrs
---@param bg? integer
---@param plain? integer[] Backgrounds that don't count as the accent's own
---@return conduit.ChipColors
function M.chip_colors(accent, bg, plain)
    local own_bg = accent.bg
    if own_bg and (own_bg == bg or vim.tbl_contains(plain or {}, own_bg)) then
        own_bg = nil
    end
    local out = { fg = accent.fg, ctermfg = accent.ctermfg, ctermbg = accent.ctermbg } ---@type conduit.ChipColors
    if not accent.ctermbg then
        out.cterm = { underline = true }
    end
    if own_bg then
        out.bg = own_bg
    elseif accent.fg and bg then
        out.bg = color.blend(accent.fg, bg, M.TINT)
    else
        out.underline = true
    end
    return out
end

---An icon's colours on a chip: its own text colour (from the icon plugin) on
---the chip's background.
---@param icon conduit.HlAttrs
---@param chip conduit.ChipColors From `chip_colors`
---@return conduit.ChipColors
function M.chip_icon_colors(icon, chip)
    return vim.tbl_extend("force", chip, {
        fg = icon.fg or chip.fg,
        ctermfg = icon.ctermfg or chip.ctermfg,
    })
end

---Which icon plugin gives file icons: the configured one, or under `"auto"`
---the first one loaded. `loaded` says which are (`devicons`, `mini`).
---@param configured string|false|function `ui.file_icons`
---@param loaded { devicons?: boolean, mini?: boolean }
---@return "devicons"|"mini"|"custom"|false
function M.pick_icon_provider(configured, loaded)
    if type(configured) == "function" then
        return "custom"
    elseif configured == "devicons" or configured == "mini" then
        return configured
    elseif configured ~= "auto" and configured ~= nil then
        return false
    end
    if loaded.devicons then
        return "devicons"
    elseif loaded.mini then
        return "mini"
    end
    return false
end

return M
