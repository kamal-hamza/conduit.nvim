--- Permission requests: what a tool call is about, the prompt text, and which
--- option carries out a decision.
local shell = require("conduit.shell")
local tool = require("conduit.acp.tool")

local M = {}

---What a permission request is about, pulled out of its tool call.
---@class conduit.PermissionInfo
---@field title string First line of the tool call's title (or a fallback from its kind)
---@field kind? string ACP ToolKind: read, edit, delete, move, search, execute, think, fetch, ...
---@field command? string[] Every line of the command, for tools that run one
---@field paths string[] Affected paths, as `display` shows them, with `:line` when known

-- Used when a tool call has no title.
local KIND_TITLES = {
    read = "read a file",
    edit = "edit a file",
    delete = "delete a file",
    move = "move a file",
    search = "search",
    execute = "run a command",
    fetch = "fetch a URL",
    switch_mode = "switch modes",
}

---Paths to show: locations (with lines), or diffs when there are no locations.
---@param call table
---@param display fun(path: string): string
---@return string[]
local function shown_paths(call, display)
    local out, seen = {}, {} ---@type string[], table<string, boolean>
    local all = tool.paths(call)
    local has_locations = false
    for _, p in ipairs(all) do
        has_locations = has_locations or p.from == "location"
    end
    for _, p in ipairs(all) do
        if p.from == (has_locations and "location" or "diff") then
            local shown = display(p.path)
            if p.line then
                shown = ("%s:%d"):format(shown, p.line)
            end
            if not seen[shown] then
                seen[shown] = true
                table.insert(out, shown)
            end
        end
    end
    return out
end

---Describe a tool call for a permission prompt. `call` is the request's
---`toolCall` merged over what's already known about it.
---@param call table
---@param display? fun(path: string): string How to show a path (default: as is)
---@return conduit.PermissionInfo
function M.describe(call, display)
    local kind = type(call.kind) == "string" and call.kind or nil
    local title = vim.trim(tool.title_line(call))
    if title == "" then
        title = KIND_TITLES[kind] or "run a tool"
    end
    return {
        title = title,
        kind = kind,
        command = shell.command_lines(call.rawInput),
        paths = shown_paths(call, display or function(p)
            return p
        end),
    }
end

---The prompt text: a header line, then the kind, paths and command.
---@param agent_name string
---@param info conduit.PermissionInfo
---@param reason? string Why the sandbox didn't decide on its own
---@return string
function M.prompt_text(agent_name, info, reason)
    local lines = { ("%s wants to %s"):format(agent_name, info.title) }
    if info.kind then
        table.insert(lines, "kind: " .. info.kind)
    end
    for _, path in ipairs(info.paths) do
        table.insert(lines, "  " .. path)
    end
    for i, line in ipairs(info.command or {}) do
        table.insert(lines, (i == 1 and "$ " or "  ") .. line)
    end
    if reason then
        table.insert(lines, "sandbox: " .. reason)
    end
    return table.concat(lines, "\n")
end

---The option of a permission request that carries out `decision` once.
---@param options table[] ACP PermissionOption list
---@param decision "allow"|"deny"
---@return table?
function M.option_for(options, decision)
    local want = decision == "allow" and "allow_once" or "reject_once"
    local fallback = decision == "allow" and "allow_always" or "reject_always"
    local found
    for _, option in ipairs(options or {}) do
        if option.kind == want then
            return option
        elseif option.kind == fallback and decision == "deny" then
            -- Refusing for good is still a refusal; allowing for good is not ours to choose.
            found = found or option
        end
    end
    return found
end

---Whether a session option value is the agent's "skip all permission checks" mode.
---@param value string
---@return boolean
function M.is_bypass(value)
    local v = value:lower():gsub("[%s_%-]", "")
    return v == "bypasspermissions" or v == "bypass" or v == "yolo" or v == "fullaccess"
end

return M
