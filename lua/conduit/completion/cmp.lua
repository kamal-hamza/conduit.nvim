--- nvim-cmp source, for setups without cmp-nvim-lsp (with it, cmp reads
--- conduit's language server like any other).
local input = require("conduit.input")

local Source = {}
Source.__index = Source

function Source.new()
    return setmetatable({}, Source)
end

function Source:is_available()
    return vim.bo.filetype == "conduit_input"
end

function Source:get_trigger_characters()
    return input.TRIGGER_CHARACTERS
end

function Source:get_position_encoding_kind()
    return "utf-8"
end

---@param params { context: { bufnr: integer, cursor: { row: integer, col: integer } } }
---@param callback fun(response: table)
function Source:complete(params, callback)
    local ctx = params.context
    local items, incomplete = require("conduit.completion").items(ctx.bufnr, ctx.cursor.row - 1, ctx.cursor.col - 1)
    callback({ items = items, isIncomplete = incomplete })
end

function Source:resolve(item, callback)
    callback(require("conduit.completion").resolve(item))
end

function Source:execute(item, callback)
    callback(item)
    if item.command then
        vim.schedule(require("conduit.completion.engines").show)
    end
end

return Source
