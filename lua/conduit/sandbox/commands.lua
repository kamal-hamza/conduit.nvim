--- The command policy, applied with the current config and roots (the
--- decisions themselves are `policy.check_command`).
local paths = require("conduit.sandbox.paths")
local policy = require("conduit.policy")
local shell = require("conduit.shell")

local M = {}

M.split_command_line = shell.split_command_line

---Decide on a command line (or several lines of one script).
---@param command string|string[]
---@param cwd? string
---@return conduit.Decision decision, string? reason
function M.check_command(command, cwd)
    return policy.check_command(command, paths.ctx(cwd))
end

---Decide on a `terminal/create` request (see `policy.check_terminal`).
---@param command string
---@param cwd? string
---@param opts { sets_env?: boolean, unavailable?: conduit.Decision }
---@return conduit.Decision decision, string? reason
function M.check_terminal(command, cwd, opts)
    return policy.check_terminal(command, paths.ctx(cwd), opts)
end

return M
