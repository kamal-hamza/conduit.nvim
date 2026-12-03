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
local commands = require("conduit.sandbox.commands")
local config = require("conduit.config")
local isolation = require("conduit.sandbox.isolation")
local paths = require("conduit.sandbox.paths")
local permission = require("conduit.ui.permission")

local M = {}

M.enabled = paths.enabled

---@return conduit.SandboxConfig
local function sandbox_config()
    return config.options.sandbox
end

---Absolute paths a tool call touches: its locations and diffs.
---@param call table ACP ToolCall
---@param cwd? string
---@return string[]
function M.tool_paths(call, cwd)
    local out = {} ---@type string[]
    for _, loc in ipairs(type(call.locations) == "table" and call.locations or {}) do
        if type(loc) == "table" and type(loc.path) == "string" and loc.path ~= "" then
            table.insert(out, paths.absolute_path(loc.path, cwd))
        end
    end
    for _, item in ipairs(type(call.content) == "table" and call.content or {}) do
        if type(item) == "table" and item.type == "diff" and type(item.path) == "string" then
            table.insert(out, paths.absolute_path(item.path, cwd))
        end
    end
    local raw = type(call.rawInput) == "table" and call.rawInput or {}
    for _, key in ipairs({ "file_path", "path", "notebook_path" }) do
        if type(raw[key]) == "string" and raw[key] ~= "" then
            table.insert(out, paths.absolute_path(raw[key], cwd))
        end
    end
    return out
end

---Decide on a permission request: the command it runs and the paths it touches.
---@param call table The request's tool call, merged over what's known about it
---@param cwd? string
---@return conduit.Decision decision, string? reason
function M.check_tool(call, cwd)
    if not paths.enabled() then
        return "ask"
    end
    local kind = call.kind
    local touched = M.tool_paths(call, cwd)
    -- Fetches and searches may name no path at all; anything else must stay inside the roots.
    if kind ~= "fetch" and kind ~= "search" or #touched > 0 then
        local decision, reason = paths.check_paths(touched, cwd)
        if decision ~= "allow" then
            return decision, reason
        end
    end
    local info = permission.describe_tool_call(call)
    if info.command then
        return commands.check_command(info.command, cwd)
    end
    -- Everything else is up to the user, as the agent asked.
    return "ask"
end

---The option of a permission request that carries out `decision` once.
---@param options table[] ACP PermissionOption list
---@param decision "allow"|"deny"
---@return table?
function M.permission_option_for(options, decision)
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

---`_meta` for `session/new` that carries the sandbox into agents that run tools
---themselves. Claude's adapter takes Claude Code options under `claudeCode`:
---an `ask` rule for Bash makes every command come back to us as a permission
---request (ask rules beat the user's allow rules), Claude Code's own sandbox
---isolates the commands it runs, and bypass mode is removed from the session.
---Other agents ignore `_meta` they don't know.
---@return table?
function M.session_meta()
    if not paths.enabled() then
        return nil
    end
    local cfg = sandbox_config()
    local settings = { permissions = { ask = { "Bash" } } } ---@type table
    if cfg.isolation.enabled then
        settings.sandbox = { enabled = true, autoAllowBashIfSandboxed = false }
    end
    local options = { settings = settings } ---@type table
    if not cfg.bypass then
        options.allowDangerouslySkipPermissions = false
    end
    local meta = { claudeCode = { options = options } } ---@type table
    local roots = paths.roots()
    if #roots > 1 then
        meta.additionalRoots = vim.list_slice(roots, 2)
    end
    return meta
end

---Whether a session option value is the agent's "skip all permission checks" mode.
---@param value string
---@return boolean
function M.is_bypass(value)
    local v = value:lower():gsub("[%s_%-]", "")
    return v == "bypasspermissions" or v == "bypass" or v == "yolo" or v == "fullaccess"
end

---Why session option `option` may not be set to `value`, or nil if it may. The
---sandbox can't see what a bypass mode lets through, so those are refused
---unless `sandbox.bypass` allows them.
---@param option conduit.Option
---@param value string
---@return string? err
function M.check_option(option, value)
    local is_mode = option.category == "mode" or option.legacy == "mode" or option.id == "mode"
    if is_mode and paths.enabled() and not sandbox_config().bypass and M.is_bypass(value) then
        return ("mode %q skips every permission check; set sandbox.bypass = true to allow it"):format(value)
    end
end

---What the sandbox allows, as lines (for `:Conduit sandbox`).
---@return string[]
function M.describe()
    if not paths.enabled() then
        return { "sandbox: off (sandbox.enabled = false)" }
    end
    local cfg = sandbox_config()
    local lines = {
        "roots: " .. table.concat(
            vim.tbl_map(function(r)
                return vim.fn.fnamemodify(r, ":~")
            end, paths.roots()),
            ", "
        ),
        "outside the roots: " .. cfg.outside,
        ("commands: %d allowed, %d denied patterns, otherwise %s"):format(
            #cfg.commands.allow,
            #cfg.commands.deny,
            cfg.commands.default
        ),
    }
    if cfg.isolation.enabled then
        table.insert(
            lines,
            ("isolation: %s, network %s, env %s"):format(
                isolation.backend() or ("unavailable (" .. cfg.isolation.unavailable .. ")"),
                cfg.isolation.network and "on" or "off",
                cfg.isolation.env
            )
        )
    else
        table.insert(lines, "isolation: off")
    end
    table.insert(lines, "bypass mode: " .. (cfg.bypass and "allowed" or "blocked"))
    return lines
end

return M
