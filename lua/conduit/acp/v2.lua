--- ACP protocol version 2 (preview), as translations to and from the v1
--- shapes the rest of conduit reads. conduit asks agents for v2 first and
--- falls back to v1 for agents that only speak that.
---
--- What changes in v2: `initialize` carries `info` and `capabilities` (the
--- session features under `capabilities.session`); there's no client file
--- system or terminals; `session/prompt` answers at once with a message id and
--- the turn ends with a `state_update` to `idle`; tool calls only arrive as
--- `tool_call_update`; permission requests name a `subject`; diffs list
--- `changes`; commands the agent runs itself are `terminal_update` and
--- `terminal_output_chunk` updates; config options are keyed by `configId`.
--- Spec: https://agentclientprotocol.com/protocol/v2/overview
local M = {}

M.VERSION = 2

---@param value any
---@return boolean
local function present(value)
    return value ~= nil and value ~= vim.NIL and value ~= false
end

---`initialize` params for v2.
---@param version string conduit's version
---@return table
function M.initialize_params(version)
    return {
        protocolVersion = M.VERSION,
        info = { name = "conduit.nvim", version = version },
        capabilities = vim.empty_dict(),
    }
end

---A v2 `initialize` result in the v1 shape conduit reads (`agentCapabilities`).
---@param result table
---@return table
function M.agent_info(result)
    local caps = type(result.capabilities) == "table" and result.capabilities or {}
    local session = type(caps.session) == "table" and caps.session or {}
    local prompt = type(session.prompt) == "table" and session.prompt or {}
    local mcp = type(session.mcp) == "table" and session.mcp or {}
    local session_caps = {}
    for key, value in pairs(session) do
        if key ~= "prompt" and key ~= "mcp" and present(value) then
            session_caps[key] = value
        end
    end
    -- Closing sessions is part of v2 itself.
    session_caps.close = vim.empty_dict()
    local methods = {}
    for _, m in ipairs(type(result.authMethods) == "table" and result.authMethods or {}) do
        table.insert(methods, { id = m.methodId, name = m.name, description = m.description })
    end
    return {
        protocolVersion = M.VERSION,
        agentInfo = result.info,
        agentCapabilities = {
            sessionCapabilities = session_caps,
            promptCapabilities = {
                image = present(prompt.image),
                audio = present(prompt.audio),
                embeddedContext = present(prompt.embeddedContext),
            },
            mcpCapabilities = {
                stdio = present(mcp.stdio),
                http = present(mcp.http),
                sse = present(mcp.sse),
                acp = present(mcp.acp),
            },
        },
        authMethods = methods,
    }
end

---v2 config options (`configId`) in the v1 shape (`id`).
---@param list any
---@return table[]
function M.config_options(list)
    local out = {}
    for _, o in ipairs(type(list) == "table" and list or {}) do
        local copy = vim.deepcopy(o)
        copy.id = o.configId or o.id
        for _, choice in ipairs(type(copy.options) == "table" and copy.options or {}) do
            -- Groups are `{ groupId, name, options }`.
            choice.group = choice.groupId
        end
        table.insert(out, copy)
    end
    return out
end

---A v2 `session/new` result in the v1 shape: its options, and the commands it
---lists itself (v1 agents send them in an update afterwards).
---@param result table
---@return table result, table[]? commands
function M.session_result(result)
    local out = vim.deepcopy(result)
    out.configOptions = M.config_options(result.configOptions)
    local commands = type(result.availableCommands) == "table" and result.availableCommands or nil
    return out, commands
end

---v2 tool call content in the v1 shape: diffs become one item per changed path.
---@param content any
---@return table[]?
local function tool_content(content)
    if type(content) ~= "table" then
        return nil
    end
    local out = {}
    for _, item in ipairs(content) do
        if type(item) == "table" and item.type == "diff" then
            for _, change in ipairs(type(item.changes) == "table" and item.changes or {}) do
                if type(change) == "table" and type(change.path) == "string" then
                    table.insert(out, { type = "diff", path = change.path, operation = change.operation })
                end
            end
        else
            table.insert(out, item)
        end
    end
    return out
end

---A v2 tool call update in the v1 shape: the first one for an id is a `tool_call`.
---@param update table
---@param seen table<string, true> Tool call ids reported so far in the session (updated)
---@return table
local function tool_call(update, seen)
    local out = vim.deepcopy(update)
    local id = update.toolCallId
    if type(id) == "string" and not seen[id] then
        seen[id] = true
        out.sessionUpdate = "tool_call"
    end
    out.content = tool_content(update.content)
    if type(update.name) == "string" then
        -- Where v1 adapters name the tool.
        out._meta = vim.tbl_deep_extend("force", out._meta or {}, { claudeCode = { toolName = update.name } })
    end
    return out
end

---A session update from a v2 agent in the v1 shape. Commands the agent runs
---itself become the `_meta` display-terminal extension v1 adapters send.
---@param update table
---@param seen table<string, true> Tool call ids reported so far in the session (updated)
---@return table? update Nil for updates conduit has no use for
function M.session_update(update, seen)
    local kind = update.sessionUpdate
    if kind == "tool_call_update" then
        return tool_call(update, seen)
    elseif kind == "terminal_update" then
        local id = update.terminalId
        local meta = { terminal_info = { terminal_id = id } } ---@type table
        if type(update.output) == "table" and type(update.output.data) == "string" then
            meta.terminal_output = { terminal_id = id, data = update.output.data }
        end
        if type(update.exitStatus) == "table" then
            meta.terminal_exit = {
                terminal_id = id,
                exit_code = update.exitStatus.exitCode,
                signal = update.exitStatus.signal,
            }
        end
        return { sessionUpdate = kind, _meta = meta }
    elseif kind == "terminal_output_chunk" then
        local meta = { terminal_output_delta = { terminal_id = update.terminalId, data = update.data } }
        return { sessionUpdate = kind, _meta = meta }
    elseif kind == "config_option_update" then
        local out = vim.deepcopy(update)
        out.configOptions = M.config_options(update.configOptions)
        return out
    elseif kind == "agent_message" or kind == "user_message" or kind == "agent_thought" then
        -- Whole messages only clear a replayed message; the text arrives in chunks.
        return nil
    end
    return update
end

---How a turn ended, from a `state_update` to `idle`: the v1 `session/prompt`
---result, or the error it ended with.
---@param update table
---@return table result, string? err
function M.turn_result(update)
    local reason = type(update.stopReason) == "string" and update.stopReason or "end_turn"
    if reason == "error" then
        local err = type(update.error) == "table" and update.error or {}
        return { stopReason = reason }, type(err.message) == "string" and err.message or "the turn failed"
    end
    return { stopReason = reason }
end

---A v2 permission request in the v1 shape (`toolCall`).
---@param params table
---@return table
function M.permission_request(params)
    local subject = type(params.subject) == "table" and params.subject or {}
    local call ---@type table
    if subject.type == "tool_call" and type(subject.toolCall) == "table" then
        call = tool_call(subject.toolCall, {})
        call.sessionUpdate = nil
    elseif subject.type == "command" then
        call = {
            toolCallId = subject.toolCallId,
            kind = "execute",
            rawInput = { command = subject.command },
            cwd = subject.cwd,
        }
    else
        call = {}
    end
    call.title = call.title or params.title
    return { sessionId = params.sessionId, toolCall = call, options = params.options }
end

---v1 request method names that v2 renamed.
M.METHODS = { authenticate = "auth/login" }

---Params of a v1-shaped request, as v2 takes them.
---@param method string
---@param params table
---@return table
function M.request_params(method, params)
    if method == "session/set_config_option" then
        return vim.tbl_extend("force", params, { type = "id" })
    end
    return params
end

return M
