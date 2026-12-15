--- An ACP agent subprocess. Neovim acts as the ACP *client*: this file starts
--- the process and handles sessions, prompts and notifications; the other
--- files in `agent/` add the rest of the methods.
--- Spec: https://agentclientprotocol.com
---@class (partial) conduit.Agent
local Agent = require("conduit.agent.class")
local Rpc = require("conduit.rpc")
local acp = require("conduit.acp")
local changes = require("conduit.changes")
local config = require("conduit.config")
local log = require("conduit.log")
local mcp = require("conduit.mcp")
local sandbox = require("conduit.sandbox")
local status = require("conduit.ui.status")
local tools = require("conduit.tools")

-- The rest of the methods, by topic.
require("conduit.agent.options")
require("conduit.agent.requests")
require("conduit.agent.terminals")

local AUTH_REQUIRED = acp.session.AUTH_REQUIRED
local NOT_FOUND = acp.session.NOT_FOUND

---Optional session features an agent may advertise in `sessionCapabilities`.
---Requests are one-shot sessions, so only `close` matters.
---@alias conduit.SessionCap "close"

---@param name string
---@param spec conduit.AgentSpec
function Agent.new(name, spec)
    return setmetatable({
        name = name,
        spec = spec,
        state = "idle",
        sessions = {},
        options = {},
        commands = {},
        last_commands = {},
        last_options = {},
        usage = {},
        waiting = {},
        terminals = {},
        terminal_count = 0,
        seen_tools = {},
        turns = {},
    }, Agent)
end

---Spawn the agent and run the `initialize` handshake.
---@param cb fun(err: string?)
function Agent:start(cb)
    if self.state == "ready" then
        return cb(nil)
    end
    table.insert(self.waiting, cb)
    if self.state == "starting" then
        return
    end
    self.state = "starting"

    local cmd = { self.spec.cmd, unpack(self.spec.args or {}) }
    if vim.fn.executable(self.spec.cmd) == 0 then
        return self:_finish_start(("executable not found: %s"):format(self.spec.cmd))
    end

    local rpc, err = Rpc.start(cmd, {
        cwd = vim.fn.getcwd(),
        env = self.spec.env,
        on_request = function(method, params, respond)
            self:_on_request(method, params, respond)
        end,
        on_notification = function(method, params)
            self:_on_notification(method, params)
        end,
        on_stderr = function(data)
            log.debug(("%s stderr: %s"):format(self.name, data))
        end,
        on_exit = function(code)
            self:_on_exit(code)
        end,
    })
    if not rpc then
        return self:_finish_start(err)
    end
    self.rpc = rpc

    ---Ask for `version`. An agent that answers with v1 (or refuses v2) is
    ---initialized again the v1 way: ACP lets a client repeat `initialize` to fall back.
    ---@param version integer
    local function initialize(version)
        local params = version == acp.v2.VERSION and acp.v2.initialize_params(config.version)
            or acp.session.initialize_params(config.options.terminal.enabled, config.version)
        rpc:request("initialize", params, function(e, result)
            result = result or {}
            if version == acp.v2.VERSION and (e or result.protocolVersion ~= acp.v2.VERSION) then
                return initialize(1)
            elseif e then
                rpc:stop()
                return self:_finish_start("initialize failed: " .. Agent.error_message(e))
            end
            self.version = version
            self.info = version == acp.v2.VERSION and acp.v2.agent_info(result) or result
            self.state = "ready"
            self:_finish_start(nil)
        end)
    end
    initialize(self.spec.protocol == 1 and 1 or acp.v2.VERSION)
end

function Agent:_finish_start(err)
    if err then
        self.state = "idle"
    end
    local waiting = self.waiting
    self.waiting = {}
    for _, cb in ipairs(waiting) do
        cb(err)
    end
end

---Send a request, failing cleanly if the agent process isn't running
---(e.g. it exited after a session was created).
---@param method string
---@param params table
---@param cb fun(err: table?, result: any)
function Agent:_request(method, params, cb)
    if not self.rpc then
        return cb({ code = acp.session.INTERNAL_ERROR, message = ("%s is not running"):format(self.name) })
    end
    if self.version == acp.v2.VERSION then
        params = acp.v2.request_params(method, params)
        method = acp.v2.METHODS[method] or method
    end
    self.rpc:request(method, params, cb)
end

---Whether the agent advertised an optional session feature. Only known once started.
---@param cap conduit.SessionCap
---@return boolean
function Agent:has_session_capability(cap)
    return acp.session.has_session_capability(self.info, cap)
end

---Create a session (retrying once after authentication), record its options,
---then apply the agent's configured default options (`spec.options`) merged
---with `overrides`.
---@param cwd string
---@param handler conduit.SessionHandler
---@param cb fun(err: string?, session_id: string?, result: table?)
---@param overrides? table<string, string>
---@param opts? { mcp?: boolean, tools?: boolean } `mcp = false` opens the session without the
---configured MCP servers, `tools = false` without conduit's file tools
function Agent:new_session(cwd, handler, cb, overrides, opts)
    local defaults = vim.tbl_extend("force", self.spec.options or {}, overrides or {})
    local servers = (opts and opts.mcp == false) and {} or mcp.session_servers(self)
    local with_tools = not (opts and opts.tools == false) and tools.is_enabled(self)
    if with_tools then
        table.insert(servers, tools.server_entry(self))
    end
    local params = { cwd = cwd, mcpServers = servers } ---@type table
    local meta = vim.tbl_deep_extend(
        "force",
        sandbox.session_meta() or {},
        with_tools and tools.session_meta() or {},
        self.spec.session_meta or {}
    )
    if with_tools then
        -- Lists merge by index: keep the user's disallowed tools and conduit's.
        local own = vim.tbl_get(self.spec.session_meta or {}, "claudeCode", "options", "disallowedTools")
        local list = vim.tbl_get(tools.session_meta(), "claudeCode", "options", "disallowedTools")
        for _, name in ipairs(type(own) == "table" and own or {}) do
            if not vim.tbl_contains(list, name) then
                table.insert(list, name)
            end
        end
        meta.claudeCode.options.disallowedTools = list
    end
    if next(meta) then
        params._meta = meta
    end
    local function create_session(retry)
        self:_request("session/new", params, function(err, result)
            if err and err.code == AUTH_REQUIRED and retry then
                return self:authenticate(function(auth_err)
                    if auth_err then
                        return cb(auth_err)
                    end
                    create_session(false)
                end)
            elseif err then
                return cb(Agent.error_message(err))
            end
            result = result or {}
            local commands ---@type table[]?
            if self.version == acp.v2.VERSION then
                result, commands = acp.v2.session_result(result)
            end
            local sid = result.sessionId
            if type(sid) ~= "string" then
                return cb("session/new returned no session id")
            end
            self.sessions[sid] = handler
            self.seen_tools[sid] = {}
            if commands then
                self.commands[sid] = commands
                self.last_commands = commands
            end
            self:_store_options(sid, acp.options.from_session(result))
            self:_apply_default_options(sid, defaults, function()
                cb(nil, sid, result)
            end)
        end)
    end
    create_session(true)
end

---Forget a session and, if the agent supports `session/close`, free its resources
---there. Closing an unknown session counts as success.
---@param sid string
---@param cb? fun(err: string?)
function Agent:close_session(sid, cb)
    cb = cb
        or function(err)
            if err then
                log.warn(("could not close session %s: %s"):format(sid, err))
            end
        end
    self.sessions[sid] = nil
    self.options[sid] = nil
    self.usage[sid] = nil
    self.commands[sid] = nil
    self.seen_tools[sid] = nil
    self.turns[sid] = nil
    self:_release_terminals(sid)
    if not self.rpc or not self:has_session_capability("close") then
        return cb(nil)
    end
    self:_request("session/close", { sessionId = sid }, function(err)
        cb(err and err.code ~= NOT_FOUND and Agent.error_message(err) or nil)
    end)
end

---Slash commands for a session. Without a known list for `sid` (or with no
---`sid`, before a session exists) this falls back to the last list any session
---received: agents advertise the same commands for every session, and they
---often arrive just after `session/new` responds.
---@param sid? string
---@return conduit.Command[]
function Agent:get_commands(sid)
    return sid and self.commands[sid] or self.last_commands
end

---Ask the user to pick one of the agent's advertised auth methods.
---@param cb fun(err: string?)
function Agent:authenticate(cb)
    local methods = self.info and self.info.authMethods or {}
    if #methods == 0 then
        return cb(self.name .. " requires authentication but advertised no auth methods")
    end
    vim.ui.select(methods, {
        prompt = self.name .. " requires authentication",
        format_item = function(m)
            return m.description and ("%s: %s"):format(m.name, m.description) or m.name
        end,
    }, function(choice)
        if not choice then
            return cb("authentication cancelled")
        end
        self:_request("authenticate", { methodId = choice.id }, function(err)
            cb(err and Agent.error_message(err) or nil)
        end)
    end)
end

---@param session_id string
---@param prompt table[] ACP ContentBlocks
---@param cb fun(err: string?, result: table?)
function Agent:send_prompt(session_id, prompt, cb)
    ---@param err? string
    ---@param result? table
    local function finish(err, result)
        local handler = self.sessions[session_id] ---@type conduit.SessionHandler?
        if handler then
            changes.on_turn_done(handler)
            tools.on_turn_done(handler)
        end
        cb(err, result)
    end
    local params = { sessionId = session_id, prompt = prompt }
    if self.version ~= acp.v2.VERSION then
        return self:_request("session/prompt", params, function(err, result)
            finish(err and Agent.error_message(err) or nil, result)
        end)
    end
    -- v2 answers at once; the turn ends with a `state_update` to idle (`_on_state_update`).
    local turn = { finish = finish } ---@type conduit.Turn
    self.turns[session_id] = turn
    self:_request("session/prompt", params, function(err)
        if err then
            self.turns[session_id] = nil
            return finish(Agent.error_message(err))
        end
        turn.accepted = true
        local ended = turn.ended
        if ended then
            self.turns[session_id] = nil
            finish(ended.err, ended.result)
        end
    end)
end

---A v2 session's state changed: `idle` ends the turn in flight.
---@param sid string
---@param update table
function Agent:_on_state_update(sid, update)
    local turn = self.turns[sid]
    if not turn then
        return
    elseif update.state == "running" then
        turn.running = true
    elseif update.state == "idle" and (turn.running or turn.accepted) then
        -- An idle from before the prompt was taken up isn't this turn's end.
        local result, err = acp.v2.turn_result(update)
        if turn.accepted then
            self.turns[sid] = nil
            turn.finish(err, result)
        else
            turn.ended = { result = result, err = err }
        end
    end
end

---@param session_id string
function Agent:cancel(session_id)
    if self.rpc then
        self.rpc:notify("session/cancel", { sessionId = session_id })
    end
end

function Agent:stop()
    if self.rpc then
        self.rpc:stop()
    end
end

function Agent:_on_notification(method, params)
    if method == "session/update" then
        local sid, update = params.sessionId, params.update
        if self.version == acp.v2.VERSION then
            if update.sessionUpdate == "state_update" then
                return self:_on_state_update(sid, update)
            end
            self.seen_tools[sid] = self.seen_tools[sid] or {}
            update = acp.v2.session_update(update, self.seen_tools[sid])
            if not update then
                return
            end
        end
        if update.sessionUpdate == "config_option_update" then
            self:_store_options(sid, acp.options.from_config_options(update.configOptions or {}))
        elseif update.sessionUpdate == "usage_update" then
            local usage = acp.usage.parse(update)
            if usage then
                self.usage[sid] = usage
                status.emit_change()
            end
        elseif update.sessionUpdate == "available_commands_update" then
            local list = acp.session.available_commands(update)
            self.commands[sid] = list
            self.last_commands = list
        elseif update.sessionUpdate == "current_mode_update" then
            local mode = acp.options.find_option(self:get_options(sid), "mode")
            if mode then
                mode.current = update.currentModeId
                status.emit_change()
            end
        end
        if type(update._meta) == "table" then
            self:_track_display_terminal(sid, update._meta)
        end
        local session = self.sessions[sid] ---@type conduit.SessionHandler?
        if session then
            changes.on_update(session, update)
            session:on_update(update)
        end
    else
        log.debug(("%s: unhandled notification %s"):format(self.name, method))
    end
end

function Agent:_on_exit(code)
    log.debug(("%s exited with code %d"):format(self.name, code))
    local was_starting = self.state == "starting"
    self.state = "idle"
    self.rpc = nil
    local sessions = self.sessions
    self.sessions = {}
    self.options = {}
    self.usage = {}
    self.commands = {}
    self.seen_tools = {}
    self.turns = {}
    for _, term in pairs(self.terminals) do
        term:release()
    end
    self.terminals = {}
    for _, session in pairs(sessions) do
        session:on_agent_exit(code)
    end
    if was_starting then
        self:_finish_start(("agent exited during startup (code %d), see :Conduit log"):format(code))
    end
end

return Agent
