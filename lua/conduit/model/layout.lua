--- Sizes of conduit's windows, from the config and the editor's size.
local M = {}

---The sidebar's width: `width` columns, or a share of the editor when <= 1,
---leaving at least 20 columns on either side.
---@param width number
---@param columns integer The editor's width
---@return integer
function M.sidebar_width(width, columns)
    if width <= 1 then
        width = math.floor(columns * width)
    end
    return math.max(20, math.min(math.floor(width), columns - 20))
end

---An inline prompt's width: `limits` clamped to the room in its window, and
---never wider than the editor.
---@param limits { min: integer, max: integer }
---@param avail integer Room in the window
---@param columns integer The editor's width
---@return integer
function M.prompt_width(limits, avail, columns)
    local width = math.max(limits.min, math.min(limits.max, avail))
    return math.max(1, math.min(width, columns - 4))
end

---Where the modal prompt goes: centred in an area (a window, or the editor),
---`limits` wide where it fits, and never wider than the area.
---@param limits { min: integer, max: integer }
---@param height integer Text lines, without the border
---@param columns integer Width of the area
---@param lines integer Height of the area
---@return { row: integer, col: integer, width: integer }
function M.modal_placement(limits, height, columns, lines)
    -- The border takes a column on each side.
    local width = math.max(1, math.min(M.prompt_width(limits, columns - 8, columns), columns - 2))
    -- The border adds a cell on each side.
    local row = math.max(0, math.floor((lines - height - 2) / 2))
    local col = math.max(0, math.floor((columns - width - 2) / 2))
    return { row = row, col = col, width = width }
end

return M
