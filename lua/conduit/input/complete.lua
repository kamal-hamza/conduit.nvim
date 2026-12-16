--- What to complete at the cursor, and completion items in LSP form. Every
--- completion engine (blink.cmp, nvim-cmp, coc.nvim, the native popup) gets
--- the same items from here; the `conduit.completion` modules only deliver them.
local commands = require("conduit.input.commands")
local mentions = require("conduit.input.mentions")

local M = {}

-- LSP CompletionItemKind values, so engines show their own icons and colours for them.
M.KINDS = { file = 17, buffer = 17, dir = 19, special = 18, command = 3 }

-- Characters that start (or continue) a completion: the engine asks again after them.
M.TRIGGER_CHARACTERS = { "@", "/", "." }

---@class conduit.CompletionTarget
---@field kind "mention"|"command"
---@field start integer 0-based byte column of the first character after `@` or `/`
---@field query string What's typed after `@` or `/`

---What's being completed at the cursor: a `/command` at the very start of the
---prompt, or an `@mention`.
---@param before string Text before the cursor on its line
---@param row integer 0-based line of the cursor
---@return conduit.CompletionTarget?
function M.target(before, row)
    local start, query = commands.typed_command(before, row)
    if start and query then
        return { kind = "command", start = start, query = query }
    end
    start, query = mentions.typed_mention(before)
    if start and query then
        return { kind = "mention", start = start, query = query }
    end
end

---The range a completion replaces: from after `@`/`/` to the cursor.
---@param row integer
---@param target conduit.CompletionTarget
---@param col integer 0-based byte column of the cursor
---@return table lsp.Range
function M.range(row, target, col)
    return { start = { line = row, character = target.start }, ["end"] = { line = row, character = col } }
end

---`word` with the letters that match `query` (in order, ignoring case) written
---as typed, so engines that filter case-sensitively (the built-in client,
---matchfuzzy with a capital) keep what conduit matched without case. `word`
---as is when `query` isn't in it.
---@param word string
---@param query string
---@return string
function M.filter_text(word, query)
    local out, pos = {}, 1
    for i = 1, #query do
        local c = query:sub(i, i)
        local at = word:lower():find(c:lower(), pos, true)
        if not at then
            return word
        end
        table.insert(out, word:sub(pos, at - 1) .. c)
        pos = at + 1
    end
    return table.concat(out) .. word:sub(pos)
end

---An `@` completion as an LSP CompletionItem. Files and specials get a trailing
---space, so the cursor leaves the mention and it shows as a chip at once.
---Directories carry a command instead, so the menu opens again inside them.
---@param item conduit.MentionItem
---@param index integer Position in conduit's ranking, kept among equally good fuzzy matches
---@param range table lsp.Range
---@param query? string What's typed after `@`
---@return table lsp.CompletionItem
function M.mention_item(item, index, range, query)
    local dir = item.kind == "dir"
    return {
        label = item.word,
        kind = M.KINDS[item.kind],
        detail = item.detail,
        labelDetails = item.detail and { description = item.detail } or nil,
        filterText = M.filter_text(item.word, query or ""),
        sortText = ("%04d"):format(index),
        textEdit = { newText = dir and item.word or item.word .. " ", range = range },
        command = dir and { title = "complete inside", command = "conduit.complete" } or nil,
        data = { kind = item.kind, word = item.word, path = item.path },
    }
end

---A `/` agent command as an LSP CompletionItem. Commands with an input get a
---trailing space, ready for their arguments.
---@param cmd conduit.Command
---@param index integer
---@param range table lsp.Range
---@param query? string What's typed after `/`
---@return table lsp.CompletionItem
function M.command_item(cmd, index, range, query)
    local hint = commands.input_hint(cmd)
    return {
        label = "/" .. cmd.name,
        labelDetails = hint and { description = hint } or nil,
        detail = type(cmd.description) == "string" and cmd.description or nil,
        kind = M.KINDS.command,
        filterText = M.filter_text(cmd.name, query or ""),
        sortText = ("%04d"):format(index),
        textEdit = { newText = cmd.name .. (hint and " " or ""), range = range },
        documentation = { kind = "markdown", value = commands.command_doc(cmd) },
        data = { kind = "command", word = cmd.name },
    }
end

---Markdown preview of a file from its first bytes, or nil for binary files.
---@param head string
---@param filetype string
---@param max_lines integer
---@return string?
function M.file_preview(head, filetype, max_lines)
    if head:find("\0", 1, true) then
        return nil
    end
    local lines = vim.list_slice(vim.split(head, "\n", { plain = true }), 1, max_lines)
    return ("```%s\n%s\n```"):format(filetype, table.concat(lines, "\n"))
end

---Which engine shows completions: the configured one, or the first one loaded.
---`loaded` says which engines are present ("coc", "blink", "cmp", "mini").
---@param configured string|false "auto", an engine name, or false
---@param loaded table<string, boolean>
---@return "lsp"|"coc"|"native"|false engine, string? via The plugin that consumes LSP items
function M.pick_engine(configured, loaded)
    if configured == false or configured == "off" then
        return false
    elseif configured ~= "auto" and configured ~= nil then
        if configured == "lsp" then
            for _, name in ipairs({ "blink", "cmp", "mini" }) do
                if loaded[name] then
                    return "lsp", name
                end
            end
            return "lsp", "builtin"
        end
        if configured == "coc" or configured == "native" then
            return configured
        end
        return false
    end
    if loaded.coc then
        return "coc"
    end
    for _, name in ipairs({ "blink", "cmp", "mini" }) do
        if loaded[name] then
            return "lsp", name
        end
    end
    return "native"
end

return M
