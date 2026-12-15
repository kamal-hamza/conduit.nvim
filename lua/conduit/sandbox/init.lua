--- What agents may do. Three layers, all under `sandbox` in the config:
---
--- - Paths (`sandbox.paths`): `fs/*` requests, edits and redirections must stay
---   inside the roots; outside them they're refused or asked about.
--- - Commands (`sandbox.commands`): allow/deny patterns answer terminal and
---   permission requests, part by part, so `git status && rm -rf x` can't ride
---   on an allowed prefix.
--- - Isolation (`sandbox.isolation`): commands conduit runs go through an OS
---   sandbox. It's the real boundary, and only covers commands conduit runs.
---
--- This module decides on permission requests (tool calls) and carries the
--- sandbox into agents that run tools themselves.
local acp = require("conduit.acp")
local config = require("conduit.config")
local isolation = require("conduit.sandbox.isolation")
local paths = require("conduit.sandbox.paths")
local policy = require("conduit.policy")

local M = {}

M.enabled = paths.enabled

---@return conduit.SandboxConfig
local function sandbox_config()
    return config.options.sandbox
end

---Absolute paths a tool call touches: its locations, diffs and input paths.
---@param call table ACP ToolCall
---@param cwd? string
---@return string[]
function M.tool_paths(call, cwd)
    return policy.tool_paths(call, paths.ctx(cwd))
end

---Decide on a permission request: the command it runs and the paths it touches.
---@param call table The request's tool call, merged over what's known about it
---@param cwd? string
---@param opts? { block_writes?: boolean } Refuse commands that write files (`edits.write_commands`):
---the agent has conduit's file tools
---@return conduit.Decision decision, string? reason
function M.check_tool(call, cwd, opts)
    local ctx = paths.ctx(cwd)
    if opts and opts.block_writes then
        ctx.writes = config.options.edits.write_commands
    end
    return policy.check_tool(call, ctx)
end

M.permission_option_for = acp.permission.option_for
M.is_bypass = acp.permission.is_bypass

---Ask the user about something the policy left open. `cb(true)` allows it once.
---@param agent_name string
---@param what string What the agent wants, e.g. "run `make`"
---@param reason? string Why it's being asked
---@param cb fun(allowed: boolean)
function M.ask_user(agent_name, what, reason, cb)
    local prompt = ("%s wants to %s"):format(agent_name, what)
    if reason then
        prompt = prompt .. "\nsandbox: " .. reason
    end
    vim.ui.select({ "Allow once", "Deny" }, { prompt = prompt }, function(choice)
        cb(choice == "Allow once")
    end)
end

---`_meta` for `session/new` that carries the sandbox into agents that run
---tools themselves (see `policy.session_meta`).
---@return table?
function M.session_meta()
    return policy.session_meta(sandbox_config(), paths.roots())
end

---Why session option `option` may not be set to `value`, or nil if it may.
---@param option conduit.Option
---@param value string
---@return string? err
function M.check_option(option, value)
    return policy.check_option(option, value, sandbox_config())
end

---What the sandbox allows, as lines (for `:Conduit sandbox`).
---@return string[]
function M.describe()
    local cfg = sandbox_config()
    local backend = policy.is_enabled(cfg) and cfg.isolation.enabled and isolation.backend() or nil
    return policy.describe(cfg, paths.roots(), backend, function(path)
        return vim.fn.fnamemodify(path, ":~")
    end)
end

return M
