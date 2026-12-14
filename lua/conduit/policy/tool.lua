--- Tool calls behind permission requests: the paths they touch and the command they run.
local acp = require("conduit.acp")
local commands = require("conduit.policy.commands")
local paths = require("conduit.policy.paths")
local shell = require("conduit.shell")

local M = {}

-- Tool kinds that change files. Inside the roots (or with the sandbox off) the
-- agent makes them without waiting for the user; the history can revert them.
local FILE_CHANGES = { edit = true, delete = true, move = true }

---Absolute paths a tool call touches: its locations, diffs and input paths.
---@param call table ACP ToolCall
---@param ctx conduit.PolicyCtx
---@return string[]
function M.tool_paths(call, ctx)
    local out = {} ---@type string[]
    for _, p in ipairs(acp.tool.paths(call)) do
        table.insert(out, ctx.resolve(p.path, ctx.cwd))
    end
    return out
end

---Decide on a permission request: the command it runs and the paths it touches.
---@param call table The request's tool call, merged over what's known about it
---@param ctx conduit.PolicyCtx
---@return conduit.Decision decision, string? reason
function M.check_tool(call, ctx)
    local kind = call.kind
    if not paths.is_enabled(ctx.sandbox) then
        return FILE_CHANGES[kind] and "allow" or "ask"
    end
    local touched = M.tool_paths(call, ctx)
    -- Fetches and searches may name no path at all; anything else must stay inside the roots.
    if kind ~= "fetch" and kind ~= "search" or #touched > 0 then
        local decision, reason = paths.check_paths(touched, ctx)
        if decision ~= "allow" then
            return decision, reason
        end
    end
    local command = shell.command_lines(call.rawInput)
    if command then
        return commands.check_command(command, ctx)
    end
    if FILE_CHANGES[kind] then
        return "allow", "file edits inside the roots are allowed"
    end
    -- Everything else is up to the user, as the agent asked.
    return "ask"
end

return M
