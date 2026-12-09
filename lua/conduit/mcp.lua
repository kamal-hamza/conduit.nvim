--- MCP server passthrough: turns `mcp_servers` from the config into the
--- `mcpServers` list sent with session/new, load, resume and fork. conduit never
--- runs these servers itself; the agent does. The payloads are built by
--- `acp.mcp`; this module reads the config, resolves executables and warns.
local acp = require("conduit.acp")
local config = require("conduit.config")
local log = require("conduit.log")

local M = {}

-- Problems already reported, so each is warned about once per agent and server.
local warned = {}

---@param cmd string
---@return string
local function exepath(cmd)
    return vim.fn.exepath(cmd)
end

---The servers configured for an agent: global `mcp_servers` with the agent's own
---`mcp_servers` replacing entries of the same name.
---@param spec { mcp_servers?: conduit.McpServers }
---@return table<string, conduit.McpServer|false>
function M.configured_servers(spec)
    return acp.mcp.merge_servers(config.options.mcp_servers, spec.mcp_servers)
end

---Build the ACP payload for one server.
---@param name string
---@param server conduit.McpServer
---@param caps? table Agent `mcpCapabilities`; nil skips the transport check
---@return table? entry, string? err Why the server can't be sent
function M.server_payload(name, server, caps)
    return acp.mcp.server_payload(name, server, caps, exepath)
end

M.is_server_enabled = acp.mcp.is_server_enabled

---The agent's MCP transport capabilities (`agentCapabilities.mcpCapabilities`).
---@param agent { info?: table }
---@return table
function M.transport_capabilities(agent)
    return acp.mcp.transport_capabilities(agent.info)
end

---The `mcpServers` list for a session with `agent`. Servers that can't be sent
---are left out with a warning (once per agent and server).
---@param agent { name: string, spec: conduit.AgentSpec, info?: table }
---@return table[]
function M.session_servers(agent)
    local caps = M.transport_capabilities(agent)
    local out = {}
    for name, server in vim.spairs(M.configured_servers(agent.spec)) do
        if M.is_server_enabled(server) then
            ---@cast server conduit.McpServer
            local entry, err = M.server_payload(name, server, caps)
            if entry then
                table.insert(out, entry)
            else
                local key = ("%s/%s/%s"):format(agent.name, name, err)
                if not warned[key] then
                    warned[key] = true
                    log.warn(("MCP server %q skipped for %s: %s"):format(name, agent.name, err))
                end
            end
        end
    end
    return out
end

return M
