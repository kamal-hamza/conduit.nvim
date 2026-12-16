--- `/` agent commands and the `?`/`!` mode prefix at the start of a prompt.
local M = {}

---A leading `?` forces ask mode and `!` forces edit mode (only where a mode applies).
---@param text string
---@param mode? conduit.InlineMode
---@return string text, conduit.InlineMode? mode
function M.parse_prefix(text, mode)
    if not mode then
        return text, nil
    end
    local prefix, rest = text:match("^([?!])%s*(.*)$")
    if prefix == "?" then
        return rest or "", "ask"
    elseif prefix == "!" then
        return rest or "", "edit"
    end
    return text, mode
end

---Split prompt text into a command name and its arguments, if it starts with one.
---@param text string
---@return string? name, string? args
function M.split_command(text)
    local name, args = text:match("^/([^%s/]+)%s*(.*)$")
    if name then
        return name, args
    end
end

---If a command name is being typed at the very start of the prompt, return
---the 1-based byte index of its `/` and the text typed after it.
---@param before string Text before the cursor on its line
---@param row integer 0-based line of the cursor
---@return integer?, string?
function M.typed_command(before, row)
    if row ~= 0 then
        return nil
    end
    local query = before:match("^/([^%s/]*)$")
    if query then
        return 1, query
    end
end

---The command on a prompt's only line while no arguments have been typed yet:
---its name, and whether a space follows it.
---@param line string
---@return string? name, boolean spaced
function M.command_being_typed(line)
    local name, space = line:match("^/([^%s/]+)(%s*)$")
    return name, space ~= nil and space ~= ""
end

---@param cmd conduit.Command
---@return string?
function M.input_hint(cmd)
    local hint = type(cmd.input) == "table" and cmd.input.hint
    return type(hint) == "string" and hint ~= "" and hint or nil
end

---Markdown documentation for a command: its name, input hint and description.
---@param cmd conduit.Command
---@return string
function M.command_doc(cmd)
    local hint = M.input_hint(cmd)
    local doc = ("**/%s**%s"):format(cmd.name, hint and (" `" .. hint .. "`") or "")
    if type(cmd.description) == "string" and cmd.description ~= "" then
        doc = doc .. "\n\n" .. cmd.description
    end
    return doc
end

---@param list conduit.Command[]
---@param name string
---@return conduit.Command?
function M.find_command(list, name)
    for _, cmd in ipairs(list) do
        if cmd.name == name then
            return cmd
        end
    end
end

---Commands matching `query`, best first: prefix matches in the agent's order,
---then other fuzzy matches, ignoring case.
---@param list conduit.Command[]
---@param query string
---@param fuzzy fun(list: conduit.Command[], query: string): conduit.Command[] Fuzzy match on `name`
---@return conduit.Command[]
function M.matching_commands(list, query, fuzzy)
    if query == "" then
        return list
    end
    local q = query:lower()
    local out, seen = {}, {}
    for _, cmd in ipairs(list) do
        if vim.startswith(cmd.name:lower(), q) then
            table.insert(out, cmd)
            seen[cmd.name] = true
        end
    end
    local rest = vim.tbl_filter(function(cmd)
        return not seen[cmd.name]
    end, list)
    vim.list_extend(out, fuzzy(rest, q))
    return out
end

return M
