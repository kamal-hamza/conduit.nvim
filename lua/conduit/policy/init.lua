--- The sandbox policy as pure decisions: may the agent touch these paths, run
--- this command, make this tool call, switch to this mode? The caller gathers
--- the context (config, canonical roots, how to resolve and show paths) and
--- `sandbox` applies the decisions.
local commands = require("conduit.policy.commands")
local paths = require("conduit.policy.paths")
local session = require("conduit.policy.session")
local tool = require("conduit.policy.tool")

---@alias conduit.Decision "allow"|"deny"|"ask"

---What a decision is made against.
---@class conduit.PolicyCtx
---@field sandbox conduit.SandboxConfig
---@field roots string[] Canonical roots: the working directory, then `sandbox.roots`
---@field cwd? string Base for relative paths
---@field resolve fun(path: string, cwd?: string): string The absolute, canonical path
---@field display fun(path: string): string A path as shown in reasons (e.g. `~` for home)
---@field writes? string[] Patterns of commands that write files, refused (with redirections into
---the roots) because the agent has conduit's file tools to use instead

return {
    is_enabled = paths.is_enabled,
    is_inside_roots = paths.is_inside_roots,
    check_paths = paths.check_paths,
    check_command = commands.check_command,
    check_terminal = commands.check_terminal,
    tool_paths = tool.tool_paths,
    check_tool = tool.check_tool,
    check_option = session.check_option,
    session_meta = session.session_meta,
    describe = session.describe,
}
