--- nvim-cmp source, for setups without cmp-nvim-lsp (with it, cmp reads
--- conduit's language server like any other).
local input = require("conduit.input")

-- cmp calls these with `:`; they don't need the source, hence `.` and `_`.
local Source = {}
Source.__index = Source

function Source.new()
    return setmetatable({}, Source)
end

function Source.is_available(_)
    return vim.bo.filetype == "conduit_input"
end

function Source.get_trigger_characters(_)
    return input.TRIGGER_CHARACTERS
end

function Source.get_position_encoding_kind(_)
    return "utf-8"
end

---@param params { context: { bufnr: integer, cursor: { row: integer, col: integer } } }
---@param callback fun(response: table)
function Source.complete(_, params, callback)
    local ctx = params.context
    local items, incomplete = require("conduit.completion").items(ctx.bufnr, ctx.cursor.row - 1, ctx.cursor.col - 1)
    callback({ items = items, isIncomplete = incomplete })
end

function Source.resolve(_, item, callback)
    callback(require("conduit.completion").resolve(item))
end

function Source.execute(_, item, callback)
    callback(item)
    if item.command then
        vim.schedule(require("conduit.completion.engines").show)
    end
end

return Source
