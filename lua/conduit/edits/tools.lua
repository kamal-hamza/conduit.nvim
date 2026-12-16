--- conduit's own file tools, which the agent uses instead of its built-in ones
--- so its edits land in Neovim's buffers: their definitions, names and inputs.
local M = {}

-- The MCP server's name: Claude Code calls its tools `mcp__conduit__<tool>`.
M.SERVER = "conduit"

-- The agent's own file tools, turned off while it has conduit's
-- (`_meta.claudeCode.options.disallowedTools`).
M.BUILTINS = { "Read", "Edit", "Write", "MultiEdit", "NotebookEdit" }

M.INSTRUCTIONS = table.concat({
    "These tools read and change files through the user's editor, Neovim.",
    "The user keeps working while you do: your edits go into their open buffers, so they see them",
    "and can undo them. Use them for every file you read or change. Never change files any other way:",
    "shell commands that write files (sed -i, tee, redirections, patch, ...) are refused.",
}, " ")

---@type table[]
M.TOOLS = {
    {
        name = "read",
        title = "Read a file",
        description = "Read a file as the user sees it in the editor, unsaved changes included. "
            .. "Lines are numbered (`     7\tcode`); the numbers aren't part of the file. "
            .. "Use this instead of any other way of reading files you may edit.",
        inputSchema = {
            type = "object",
            properties = {
                file_path = { type = "string", description = "Absolute path of the file" },
                offset = { type = "integer", description = "1-based line to start at" },
                limit = { type = "integer", description = "Most lines to return" },
            },
            required = { "file_path" },
            additionalProperties = false,
        },
    },
    {
        name = "edit",
        title = "Edit a file",
        description = "Replace exact text in a file. The edit goes into the user's buffer: lines you "
            .. "change are locked while the edit is pending, so the user can keep working around them. "
            .. "old_string must match the file exactly (whitespace included) and only once, unless "
            .. "replace_all is set. Read the file first. This is the only way to change a file.",
        inputSchema = {
            type = "object",
            properties = {
                file_path = { type = "string", description = "Absolute path of the file" },
                old_string = { type = "string", description = "The exact text to replace" },
                new_string = { type = "string", description = "The text to put in its place" },
                replace_all = { type = "boolean", description = "Replace every occurrence (default false)" },
            },
            required = { "file_path", "old_string", "new_string" },
            additionalProperties = false,
        },
    },
    {
        name = "write",
        title = "Write a file",
        description = "Create a file, or replace all of a file's text. Prefer edit for changes to "
            .. "existing files. Never write files any other way.",
        inputSchema = {
            type = "object",
            properties = {
                file_path = { type = "string", description = "Absolute path of the file" },
                content = { type = "string", description = "The whole new text of the file" },
            },
            required = { "file_path", "content" },
            additionalProperties = false,
        },
    },
}

---@type table<string, table>
local BY_NAME = {}
for _, tool in ipairs(M.TOOLS) do
    BY_NAME[tool.name] = tool
end

---The short name (`edit`) of one of conduit's tools from the name the agent
---gives it (`mcp__conduit__edit`), or nil for any other tool.
---@param name any
---@return string?
function M.short_name(name)
    if type(name) ~= "string" then
        return nil
    end
    local short = name:match("^mcp__" .. M.SERVER .. "__(.+)$") or name
    return BY_NAME[short] and short or nil
end

---Which of conduit's tools a tool call (or permission request's tool call)
---is, from the name Claude's adapter sends (`name`, `_meta.claudeCode.toolName`).
---@param call table
---@return string?
function M.tool_of_call(call)
    local meta = type(call._meta) == "table" and call._meta or {}
    local claude = type(meta.claudeCode) == "table" and meta.claudeCode or {}
    local name = claude.toolName or call.name
    if type(name) ~= "string" or not name:find("^mcp__") then
        return nil
    end
    return M.short_name(name)
end

---Check a call's arguments against the tool's schema: required fields and types.
---@param name string Short name
---@param args any
---@return table? args, string? err
function M.check_arguments(name, args)
    local tool = BY_NAME[name]
    if not tool then
        return nil, ("unknown tool %q"):format(tostring(name))
    end
    if type(args) ~= "table" then
        return nil, "arguments must be an object"
    end
    local schema = tool.inputSchema
    for _, key in ipairs(schema.required) do
        if args[key] == nil then
            return nil, ("missing %s"):format(key)
        end
    end
    local types = { string = "string", integer = "number", boolean = "boolean" }
    for key, value in pairs(args) do
        local prop = schema.properties[key]
        if not prop then
            return nil, ("unknown argument %s"):format(tostring(key))
        elseif type(value) ~= types[prop.type] then
            return nil, ("%s must be a %s"):format(key, prop.type)
        end
    end
    return args
end

---`_meta` for `session/new` that turns off the agent's own file tools.
---@return table
function M.session_meta()
    return { claudeCode = { options = { disallowedTools = vim.deepcopy(M.BUILTINS) } } }
end

return M
