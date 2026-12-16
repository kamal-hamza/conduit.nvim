--- Completion in prompt buffers: `@` mentions and `/` agent commands. The items
--- come from `input` (as LSP CompletionItems) and reach the user's own engine
--- the way it takes them (see `completion.engines`): through an in-process
--- language server for blink.cmp, nvim-cmp, mini.completion and the built-in
--- client, a source for coc.nvim, or conduit's own popup when there's no engine.
local commands = require("conduit.commands")
local engines = require("conduit.completion.engines")
local input = require("conduit.input")
local mention_items = require("conduit.mentions.completion")
local specials = require("conduit.mentions.specials")

local M = {}

-- Lines of a file shown in the completion documentation.
M.PREVIEW_LINES = 40

---Completion items at 0-based `row`, byte column `col` of `buf`.
---@param buf integer
---@param row integer
---@param col integer
---@return table[] items LSP CompletionItems
---@return boolean incomplete Ask again on the next keystroke
function M.items(buf, row, col)
    local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
    col = math.min(col, #line)
    local target = input.completion_target(line:sub(1, col), row)
    if not target then
        engines.nothing()
        return {}, false
    end
    local range = input.completion_range(row, target, col)
    local out = {} ---@type table[]
    if target.kind == "command" then
        for i, cmd in ipairs(commands.matching_commands(buf, target.query)) do
            table.insert(out, input.command_completion(cmd, i, range, target.query))
        end
    else
        for i, item in ipairs(mention_items.completion_items(target.query)) do
            table.insert(out, input.mention_completion(item, i, range, target.query))
        end
    end
    -- The query holds `/` and `.`, and conduit ranks the whole path: ask again per keystroke.
    return out, true
end

---Markdown documentation for an item: the head of a file, a directory
---listing, or what a special mention sends.
---@param data { kind: string, word: string, path?: string }
---@return string?
function M.documentation(data)
    if data.kind == "special" then
        local special = specials.all[data.word]
        return special and ("**@%s**: %s"):format(data.word, special.description)
    elseif data.kind == "dir" and data.path then
        local dir, word = data.path:gsub("/$", ""), data.word:gsub("/$", "")
        return require("conduit.mentions").dir_listing(dir, word)
    elseif data.path then
        local f = io.open(data.path, "r")
        if not f then
            return nil
        end
        local head = f:read(4096) or ""
        f:close()
        local ft = vim.filetype.match({ filename = data.path }) or ""
        return input.file_preview(head, ft, M.PREVIEW_LINES)
    end
end

---`item` with its documentation filled in (LSP `completionItem/resolve`).
---@param item table lsp.CompletionItem
---@return table
function M.resolve(item)
    if item.documentation or type(item.data) ~= "table" then
        return item
    end
    local doc = M.documentation(item.data)
    return vim.tbl_extend("force", item, { documentation = doc and { kind = "markdown", value = doc } or nil })
end

---Set up completion in prompt buffer `buf`, plus `/` completion of the agent's
---commands when `opts.commands` lists them.
---@param buf integer
---@param opts? { commands?: fun(): conduit.Command[] }
function M.attach(buf, opts)
    if opts and opts.commands then
        commands.attach_source(buf, opts.commands)
    end
    engines.attach(buf)
    -- List the project's files now, so the first @ doesn't wait for them.
    if engines.current() then
        require("conduit.mentions.files").prefetch()
    end
end

---Accept the open completion item, if a menu is open.
---@return boolean accepted
function M.accept()
    return engines.accept()
end

---Which engine shows completions, and through what (for `:checkhealth`).
---@return string
function M.describe()
    return engines.describe()
end

return M
