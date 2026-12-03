--- blink.cmp source for `@` mentions and `/` agent commands in conduit prompt
--- buffers. Registered automatically when blink.cmp is loaded; see `mentions.completion.attach_completion`.
local commands = require("conduit.commands")
local completion = require("conduit.mentions.completion")
local mentions = require("conduit.mentions")
local specials = require("conduit.mentions.specials")

-- LSP CompletionItemKind values.
local kinds = { file = 17, buffer = 17, dir = 19, special = 18, command = 3 }

local Source = {}
Source.__index = Source

function Source.new(opts)
    return setmetatable({ opts = opts or {} }, Source)
end

function Source.enabled(_)
    return vim.bo.filetype == "conduit_input"
end

function Source.get_trigger_characters(_)
    return { "@", "/" }
end

---Agent commands for `/` at the start of the prompt.
---The parts of blink.cmp's completion context the source reads.
---@class conduit.BlinkContext
---@field cursor [integer, integer] 1-based line, 0-based byte column
---@field line string
---@field bufnr? integer

---@param ctx conduit.BlinkContext
---@param start integer 1-based byte index of the `/`
---@param query string
---@return table[]
local function command_items(ctx, start, query)
    local row, col = ctx.cursor[1] - 1, ctx.cursor[2]
    local range = { start = { line = row, character = start }, ["end"] = { line = row, character = col } }
    local items = {}
    for i, cmd in ipairs(commands.matching_commands(ctx.bufnr or vim.api.nvim_get_current_buf(), query)) do
        local hint = commands.input_hint(cmd)
        table.insert(items, {
            label = "/" .. cmd.name,
            labelDetails = hint and { description = hint } or nil,
            kind = kinds.command,
            filterText = cmd.name,
            sortText = ("%04d"):format(i),
            -- Commands with arguments get a space, ready for them.
            textEdit = { newText = cmd.name .. (hint and " " or ""), range = range },
            data = { kind = "command", command = cmd },
        })
    end
    return items
end

---@param ctx conduit.BlinkContext
---@param callback fun(response: table)
function Source.get_completions(_, ctx, callback)
    local row, col = ctx.cursor[1] - 1, ctx.cursor[2]
    local cmd_start, cmd_query = commands.typed_command(ctx.line:sub(1, col), row)
    if cmd_start and cmd_query then
        local items = command_items(ctx, cmd_start, cmd_query)
        return callback({ is_incomplete_forward = true, is_incomplete_backward = true, items = items })
    end
    local start, query = completion.typed_mention(ctx.line:sub(1, col))
    if not start or not query then
        return callback({ is_incomplete_forward = false, is_incomplete_backward = false, items = {} })
    end
    -- Replace everything typed after the `@` (0-based byte columns).
    local range = { start = { line = row, character = start }, ["end"] = { line = row, character = col } }
    local items = {}
    for i, item in ipairs(completion.completion_items(query)) do
        local icon, hl = completion.item_icon(item)
        table.insert(items, {
            label = item.word,
            kind = kinds[item.kind],
            kind_icon = icon,
            kind_hl = hl,
            filterText = item.word,
            -- Keep conduit's ranking among equally good fuzzy matches.
            sortText = ("%04d"):format(i),
            textEdit = { newText = item.word, range = range },
            data = item,
        })
    end
    -- Queries contain `/` and `.`, which blink doesn't count as keyword characters: ask again per keystroke.
    callback({ is_incomplete_forward = true, is_incomplete_backward = true, items = items })
end

---Preview: the head of a file, a directory listing, or what a special mention sends.
function Source.resolve(_, item, callback)
    local data = item.data or {}
    local doc
    if data.kind == "command" then
        local cmd = data.command
        local hint = commands.input_hint(cmd)
        doc = ("**/%s**%s"):format(cmd.name, hint and (" `" .. hint .. "`") or "")
        if type(cmd.description) == "string" and cmd.description ~= "" then
            doc = doc .. "\n\n" .. cmd.description
        end
    elseif data.kind == "special" then
        doc = ("**@%s**: %s"):format(data.word, specials.all[data.word].description)
    elseif data.kind == "dir" then
        doc = mentions.dir_listing(data.path:gsub("/$", ""), data.word:gsub("/$", ""))
    elseif data.path then
        local f = io.open(data.path, "r")
        if f then
            local head = f:read(4096) or ""
            f:close()
            if not head:find("\0", 1, true) then
                local ft = vim.filetype.match({ filename = data.path }) or ""
                local lines = vim.list_slice(vim.split(head, "\n", { plain = true }), 1, 40)
                doc = ("```%s\n%s\n```"):format(ft, table.concat(lines, "\n"))
            end
        end
    end
    callback(vim.tbl_extend("force", item, {
        documentation = doc and { kind = "markdown", value = doc } or nil,
    }))
end

---After accepting a directory, reopen the menu to keep drilling down.
function Source.execute(_, _, item, callback, default)
    default()
    callback()
    if item.data and item.data.kind == "dir" then
        vim.schedule(function()
            ---@diagnostic disable-next-line: unresolved-require
            require("blink.cmp").show({ providers = { "conduit" } })
        end)
    end
end

return Source
