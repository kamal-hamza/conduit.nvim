--- Session-wide policy: what's sent with session/new, which modes may be set,
--- and the summary for `:Conduit sandbox`.
local acp = require("conduit.acp")
local paths = require("conduit.policy.paths")

local M = {}

---`_meta` for `session/new` that carries the sandbox into agents that run tools
---themselves. Claude's adapter takes Claude Code options under `claudeCode`:
---an `ask` rule for Bash makes every command come back to us as a permission
---request (ask rules beat the user's allow rules), Claude Code's own sandbox
---isolates the commands it runs, and bypass mode is removed from the session.
---Other agents ignore `_meta` they don't know.
---@param cfg conduit.SandboxConfig
---@param roots string[]
---@return table?
function M.session_meta(cfg, roots)
    if not paths.is_enabled(cfg) then
        return nil
    end
    local settings = { permissions = { ask = { "Bash" } } } ---@type table
    if cfg.isolation.enabled then
        settings.sandbox = { enabled = true, autoAllowBashIfSandboxed = false }
    end
    local options = { settings = settings } ---@type table
    if not cfg.bypass then
        options.allowDangerouslySkipPermissions = false
    end
    local meta = { claudeCode = { options = options } } ---@type table
    if #roots > 1 then
        meta.additionalRoots = vim.list_slice(roots, 2)
    end
    return meta
end

---Why session option `option` may not be set to `value`, or nil if it may. The
---sandbox can't see what a bypass mode lets through, so those are refused
---unless `sandbox.bypass` allows them.
---@param option conduit.Option
---@param value string
---@param cfg conduit.SandboxConfig
---@return string? err
function M.check_option(option, value, cfg)
    local is_mode = option.category == "mode" or option.legacy == "mode" or option.id == "mode"
    if is_mode and paths.is_enabled(cfg) and not cfg.bypass and acp.permission.is_bypass(value) then
        return ("mode %q skips every permission check; set sandbox.bypass = true to allow it"):format(value)
    end
end

---What the sandbox allows, as lines.
---@param cfg conduit.SandboxConfig
---@param roots string[]
---@param backend? string The OS sandbox available, if any
---@param display fun(path: string): string
---@return string[]
function M.describe(cfg, roots, backend, display)
    if not paths.is_enabled(cfg) then
        return { "sandbox: off (sandbox.enabled = false)" }
    end
    local lines = {
        "roots: " .. table.concat(vim.tbl_map(display, roots), ", "),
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
                backend or ("unavailable (" .. cfg.isolation.unavailable .. ")"),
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
