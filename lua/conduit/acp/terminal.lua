--- Display terminals: agents that run commands themselves (Claude, Codex)
--- report them in tool call `_meta` (`terminal_info`, `terminal_output`,
--- `terminal_output_delta`, `terminal_exit`).
local M = {}

---What a `_meta` says about a display terminal.
---@class conduit.DisplayTerminalUpdate
---@field id string
---@field output? string The whole output so far
---@field delta? string Output to append
---@field exit? conduit.ExitStatus

---Read a display terminal update from a session update's `_meta`, if it has one.
---@param meta table
---@return conduit.DisplayTerminalUpdate?
function M.display_update(meta)
    local info = meta.terminal_info or meta.terminal_output or meta.terminal_output_delta or meta.terminal_exit
    local id = type(info) == "table" and info.terminal_id
    if type(id) ~= "string" then
        return nil
    end
    local out = { id = id } ---@type conduit.DisplayTerminalUpdate
    if type(meta.terminal_output) == "table" and type(meta.terminal_output.data) == "string" then
        out.output = meta.terminal_output.data
    end
    if type(meta.terminal_output_delta) == "table" and type(meta.terminal_output_delta.data) == "string" then
        out.delta = meta.terminal_output_delta.data
    end
    if type(meta.terminal_exit) == "table" then
        local exit = meta.terminal_exit
        out.exit = {
            exitCode = type(exit.exit_code) == "number" and math.floor(exit.exit_code) or nil,
            signal = type(exit.signal) == "string" and exit.signal or nil,
        }
    end
    return out
end

return M
