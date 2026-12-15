--- Icons for mentions (chips and conduit's completion popup), from the user's
--- icon plugin: nvim-web-devicons, mini.icons, or a function (`ui.file_icons`).
--- Plugins that replace devicons' icons (nvim-material-icon, nonicons) and
--- mini.icons' devicons mock work through these too. Without one, conduit's
--- own glyphs (`ui.icons`).
local config = require("conduit.config")
local hl = require("conduit.ui.hl")
local model = require("conduit.model")

local M = {}

---@alias conduit.IconKind "file"|"dir"|"image"|"special"

---@type table<string, { [1]: string, [2]: string? }>
local cache = {}

---Which icon plugins are loaded. `"auto"` only uses one that is: conduit never
---loads them itself.
---@return { devicons: boolean, mini: boolean }
function M.loaded()
    return {
        devicons = package.loaded["nvim-web-devicons"] ~= nil,
        mini = package.loaded["mini.icons"] ~= nil or rawget(_G, "MiniIcons") ~= nil,
    }
end

---Where icons come from: "devicons", "mini", "custom" (a function) or false.
---@return "devicons"|"mini"|"custom"|false
function M.provider()
    return model.pick_icon_provider(config.options.ui.file_icons, M.loaded())
end

---The icon plugin's icon for a path, if it has one.
---@param provider string "devicons" or "mini"
---@param name string
---@param kind conduit.IconKind
---@return string? icon, string? hl
local function plugin_icon(provider, name, kind)
    if provider == "devicons" then
        if kind == "dir" then
            return nil -- devicons has no directory icons.
        end
        -- Already loaded, or named in `ui.file_icons` (which loads it, e.g. through lazy.nvim).
        local ok, devicons = pcall(require, "nvim-web-devicons")
        if not ok then
            return nil
        end
        local got, icon, group = pcall(devicons.get_icon, vim.fs.basename(name), nil, { default = true })
        if got then
            return icon, group
        end
        return nil
    end
    local mini = rawget(_G, "MiniIcons")
    if not mini then
        local ok, mod = pcall(require, "mini.icons")
        mini = ok and mod or nil
    end
    if not mini then
        return nil
    end
    -- MiniIcons.get errors until mini.icons' setup() has run.
    local got, icon, group = pcall(mini.get, kind == "dir" and "directory" or "file", name)
    if got then
        return icon, group
    end
    return nil
end

---conduit's own glyph for a mention. With an icon plugin, the user has a Nerd
---Font, so its glyphs are used unless `ui.icons = false`.
---@param name string
---@param kind conduit.IconKind
---@param provider string|false
---@return string icon, string? hl
local function own_glyph(name, kind, provider)
    local set = provider and config.options.ui.icons ~= false and "nerd" or nil
    if kind == "special" then
        local glyph = hl.glyph("mention_" .. name, set)
        return glyph ~= "" and glyph or hl.glyph("mention_special", set), "Special"
    end
    return hl.glyph("mention_" .. kind, set), kind == "dir" and "Directory" or nil
end

---The icon and its highlight group for a mention: `name` is a path (relative
---or absolute) or a special's name. The icon is "" when there's none.
---@param name string
---@param kind conduit.IconKind
---@return string icon, string? hl
function M.get(name, kind)
    local provider = M.provider()
    local configured = config.options.ui.file_icons
    local key =
        table.concat({ tostring(configured), tostring(provider), tostring(config.options.ui.icons), kind, name }, "\0")
    local hit = cache[key]
    if hit then
        return hit[1], hit[2]
    end
    local icon, group ---@type string?, string?
    if provider == "custom" then
        local ok, i, g = pcall(configured --[[@as function]], name, kind)
        if ok and type(i) == "string" then
            icon, group = i, type(g) == "string" and g or nil
        end
    elseif provider and kind ~= "special" then
        icon, group = plugin_icon(provider, name, kind)
    end
    if not icon then
        icon, group = own_glyph(name, kind, provider)
    end
    cache[key] = { icon, group }
    return icon, group
end

---Forget looked-up icons (after changing icon plugins).
function M.clear_cache()
    cache = {}
end

---What gives icons (for `:checkhealth`).
---@return string
function M.describe()
    local provider = M.provider()
    if provider == "custom" then
        return "ui.file_icons function"
    elseif provider == "devicons" then
        return "nvim-web-devicons"
    elseif provider == "mini" then
        return "mini.icons"
    end
    return "conduit's own glyphs (no icon plugin loaded)"
end

return M
