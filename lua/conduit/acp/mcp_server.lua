--- An MCP server the client hosts on the ACP connection itself (MCP-over-ACP):
--- the `mcpServers` entry that declares it, and the inner MCP messages carried
--- by `mcp/message`. Inner messages follow MCP 2026-07-28, the stateless
--- protocol: `server/discover`, `tools/list` and `tools/call`, each with its
--- version in `params._meta`.
--- Spec: https://agentclientprotocol.com/rfds/mcp-over-acp
local M = {}

M.PROTOCOL = "2026-07-28"
M.META_VERSION = "io.modelcontextprotocol/protocolVersion"

-- MCP error codes.
M.INVALID_PARAMS = -32602
M.METHOD_NOT_FOUND = -32601
M.UNSUPPORTED_VERSION = -32022

---Whether the agent takes servers hosted on the ACP connection
---(`mcpCapabilities.acp`: `true` in protocol v1, `{}` in v2).
---@param caps table The agent's `mcpCapabilities`
---@return boolean
function M.is_supported(caps)
    local acp = caps.acp
    return acp == true or type(acp) == "table"
end

---The `mcpServers` entry for a server hosted on the connection.
---@param name string
---@param server_id string Unique on the connection
---@return table
function M.server_entry(name, server_id)
    return { type = "acp", name = name, serverId = server_id }
end

---@param code integer
---@param message string
---@param data? table
---@return table
function M.error(code, message, data)
    return { code = code, message = message, data = data }
end

---Why an inner request can't be served, from its `_meta`, or nil when it can.
---@param params any The inner request's params
---@return table? err An MCP error
function M.check_request(params)
    local meta = type(params) == "table" and type(params._meta) == "table" and params._meta or nil
    local version = meta and meta[M.META_VERSION]
    if type(version) ~= "string" then
        return M.error(M.INVALID_PARAMS, ("missing %s in params._meta"):format(M.META_VERSION))
    elseif version ~= M.PROTOCOL then
        return M.error(
            M.UNSUPPORTED_VERSION,
            "Unsupported protocol version",
            { supported = { M.PROTOCOL }, requested = version }
        )
    end
end

---The result of `server/discover`.
---@param info { name: string, version: string, instructions?: string }
---@return table
function M.discover_result(info)
    return {
        resultType = "complete",
        supportedVersions = { M.PROTOCOL },
        capabilities = { tools = vim.empty_dict() },
        instructions = info.instructions,
        _meta = { ["io.modelcontextprotocol/serverInfo"] = { name = info.name, version = info.version } },
        -- The tools never change while the connection lives.
        ttlMs = 3600000,
        cacheScope = "private",
    }
end

---The result of `tools/list`.
---@param tools table[]
---@return table
function M.tools_list_result(tools)
    return { resultType = "complete", tools = tools, ttlMs = 3600000, cacheScope = "private" }
end

---The result of `tools/call`: text for the agent, and whether the call failed.
---@param text string
---@param is_error? boolean
---@return table
function M.call_result(text, is_error)
    return { resultType = "complete", content = { { type = "text", text = text } }, isError = is_error == true }
end

---The ACP result of an `mcp/message` request: one inner outcome.
---@param result any The inner MCP result
---@param err? table The inner MCP error
---@return table
function M.message_result(result, err)
    if err then
        return { error = err }
    end
    return { result = result == nil and vim.NIL or result }
end

return M
