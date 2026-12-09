--- Session messages: the initialize handshake, setting options, permission
--- outcomes and the bits of `session/update` the client keeps.
local M = {}

M.PROTOCOL_VERSION = 1
-- JSON-RPC error codes ACP uses.
M.AUTH_REQUIRED = -32000
M.NOT_FOUND = -32002
M.INTERNAL_ERROR = -32603
M.METHOD_NOT_FOUND = -32601
M.INVALID_PARAMS = -32602

---`initialize` params for conduit.
---@param terminal boolean Whether to offer ACP terminals
---@param version string conduit's version
---@return table
function M.initialize_params(terminal, version)
    return {
        protocolVersion = M.PROTOCOL_VERSION,
        clientCapabilities = {
            fs = { readTextFile = true, writeTextFile = true },
            terminal = terminal,
            -- Agents that run commands themselves (Claude, Codex) report output in tool call `_meta` instead.
            _meta = { terminal_output = true, terminal_output_delta = true },
        },
        clientInfo = { name = "conduit.nvim", version = version },
    }
end

---Whether the agent advertised an optional session feature (`sessionCapabilities`).
---@param info? table The `initialize` result
---@param cap string
---@return boolean
function M.has_session_capability(info, cap)
    local caps = info and info.agentCapabilities or {}
    local session_caps = caps.sessionCapabilities
    return type(session_caps) == "table" and session_caps[cap] ~= nil
end

---The request that sets `option` to `value` in session `sid`.
---@param sid string
---@param option conduit.Option
---@param value string
---@return string method, table params
function M.set_option_request(sid, option, value)
    if option.legacy == "mode" then
        return "session/set_mode", { sessionId = sid, modeId = value }
    elseif option.legacy == "model" then
        return "session/set_model", { sessionId = sid, modelId = value }
    end
    return "session/set_config_option", { sessionId = sid, configId = option.id, value = value }
end

---A `session/request_permission` result choosing `option_id`, or cancelling when nil.
---@param option_id? string
---@return table
function M.permission_result(option_id)
    if option_id == nil then
        return { outcome = { outcome = "cancelled" } }
    end
    return { outcome = { outcome = "selected", optionId = option_id } }
end

---Whether a permission result allowed the call: the chosen option is an allow kind.
---@param options? table[] The request's PermissionOptions
---@param result? table
---@return "allow"|"deny"
function M.permission_decision(options, result)
    local chosen = result and result.outcome and result.outcome.optionId
    for _, o in ipairs(options or {}) do
        if o.optionId == chosen and type(o.kind) == "string" and vim.startswith(o.kind, "allow") then
            return "allow"
        end
    end
    return "deny"
end

---The commands in an `available_commands_update`.
---@param update table
---@return conduit.Command[]
function M.available_commands(update)
    return type(update.availableCommands) == "table" and update.availableCommands or {}
end

return M
