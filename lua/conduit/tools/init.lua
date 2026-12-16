--- conduit's MCP server, hosted on the ACP connection itself (MCP-over-ACP).
--- It offers the agent `read`, `edit` and `write` (`edits.tools`), which work
--- on Neovim's buffers (`tools.files`), and the agent's own file tools are
--- turned off, so its edits never reach the disk behind the user's back.
local acp = require("conduit.acp")
local config = require("conduit.config")
local edits = require("conduit.edits")
local files = require("conduit.tools.files")
local log = require("conduit.log")

local M = {}

local mcp_server = acp.mcp_server

---Whether `agent` gets conduit's file tools: it takes servers on the
---connection, and `edits.route` allows it. Only known once it's started.
---@param agent { info?: table }
---@return boolean
function M.is_enabled(agent)
    if config.options.edits.route == "disk" then
        return false
    end
    return mcp_server.is_supported(acp.mcp.transport_capabilities(agent.info))
end

---The server's id on `agent`'s connection.
---@param agent { name: string }
---@return string
local function server_id(agent)
    return "conduit-" .. agent.name
end

---The `mcpServers` entry that declares the server.
---@param agent { name: string }
---@return table
function M.server_entry(agent)
    return mcp_server.server_entry(edits.tools.SERVER, server_id(agent))
end

---`_meta` for `session/new`: the agent's own file tools off.
---@return table
function M.session_meta()
    return edits.tools.session_meta()
end

---Answer an `mcp/message` request.
---@param agent conduit.Agent
---@param params table
---@param respond fun(err: table?, result: any)
function M.handle_message(agent, params, respond)
    ---@param result any
    ---@param err? table
    local function reply(result, err)
        respond(nil, mcp_server.message_result(result, err))
    end
    if params.serverId ~= server_id(agent) then
        return respond({ code = acp.session.NOT_FOUND, message = ("unknown MCP server %s"):format(params.serverId) })
    end
    local method, inner = params.method, params.params
    local bad = mcp_server.check_request(inner)
    if bad then
        return reply(nil, bad)
    end
    if method == "server/discover" then
        return reply(mcp_server.discover_result({
            name = "conduit.nvim",
            version = config.version,
            instructions = edits.tools.INSTRUCTIONS,
        }))
    elseif method == "tools/list" then
        return reply(mcp_server.tools_list_result(edits.tools.TOOLS))
    elseif method ~= "tools/call" then
        return reply(nil, mcp_server.error(mcp_server.METHOD_NOT_FOUND, "Method not found: " .. tostring(method)))
    end
    local name = edits.tools.short_name(inner.name)
    if not name then
        return reply(nil, mcp_server.error(mcp_server.INVALID_PARAMS, "Unknown tool: " .. tostring(inner.name)))
    end
    local args, err = edits.tools.check_arguments(name, inner.arguments or {})
    if not args then
        return reply(mcp_server.call_result(err or "invalid arguments", true))
    end
    local sid = type(params.sessionId) == "string" and params.sessionId or nil
    local handler = sid and agent.sessions[sid] or nil
    local id = type(params.toolCallId) == "string" and params.toolCallId or nil
    log.debug(("%s: %s %s"):format(agent.name, name, tostring(args.file_path)))
    files.call(name, args, {
        agent = agent,
        handler = handler,
        tool_call_id = id,
        cwd = handler and handler.cwd or nil,
    }, function(text, is_error)
        reply(mcp_server.call_result(text, is_error))
    end)
end

---Answer a permission request for one of conduit's tools. They check their
---paths with the sandbox themselves when they run, so the request is allowed,
---unless `edits.review` asks the user first. An edit's lines are claimed now.
---@param agent conduit.Agent
---@param session conduit.SessionHandler
---@param params table The request
---@param call table Its tool call, merged over what's known about it
---@param name string The tool's short name
---@param respond fun(err: table?, result: any)
function M.answer_permission(agent, session, params, call, name, respond)
    local id = type(call.toolCallId) == "string" and call.toolCallId or ""
    local input = type(call.rawInput) == "table" and call.rawInput or {}
    if name ~= "read" and id ~= "" then
        files.claim(id, name, input, { agent = agent, handler = session, cwd = session.cwd })
    end
    if name ~= "read" and config.options.edits.review then
        return session:request_permission(params, function(err, result)
            local decision = acp.session.permission_decision(params.options, result)
            if session.on_decision then
                session:on_decision(id, "asked: " .. decision)
            end
            if decision ~= "allow" then
                files.release(id)
            end
            respond(err, result)
        end, "review the edit")
    end
    local option = acp.permission.option_for(params.options, "allow")
    if session.on_decision then
        session:on_decision(id, "allow", "conduit's own tool")
    end
    respond(nil, acp.session.permission_result(option and option.optionId))
end

---A turn ended: drop the claims of edits that never ran.
---@param handler conduit.SessionHandler
function M.on_turn_done(handler)
    files.release_session(handler)
end

return M
