--- Colours as 0xRRGGBB integers (what `nvim_get_hl` returns). Pure.
local M = {}

---`top` drawn over `below` at `blend` percent transparency, the way Neovim
---blends floats ('winblend'): 0 is all `top`, 100 all `below`.
---@param top integer
---@param below integer
---@param blend integer
---@return integer
function M.blend(top, below, blend)
    local out = 0
    for shift = 16, 0, -8 do
        local a = math.floor(top / 2 ^ shift) % 256
        local b = math.floor(below / 2 ^ shift) % 256
        out = out * 256 + math.floor((a * (100 - blend) + b * blend) / 100)
    end
    return out
end

return M
