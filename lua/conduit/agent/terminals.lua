--- Agent methods for commands: ACP `terminal/*` requests (run under the
--- sandbox) and display terminals that agents running commands themselves
--- report in tool call `_meta`.
---@class (partial) conduit.Agent
local Agent = require("conduit.agent.class")
local Terminal = require("conduit.terminal")
local config = require("conduit.config")
local log = require("conduit.log")
local sandbox = require("conduit.sandbox")
local sandbox_commands = require("conduit.sandbox.commands")
local sandbox_isolation = require("conduit.sandbox.isolation")

---@param method string
---@param params table
---@param respond fun(err: table?, result: any)
function Agent:_handle_terminal_request(method, params, respond)
    if not config.options.terminal.enabled then
        return respond({ code = -32601, message = "Method not found: " .. method })
    end
    local sid = params.sessionId
    if method == "terminal/create" then
        return self:_create_terminal(params, respond)
    end
    local term = self.terminals[params.terminalId]
    if not term or not term.spawned or term.released or term.session_id ~= sid then
        return respond({ code = -32602, message = "Unknown terminal: " .. tostring(params.terminalId) })
    end
    if method == "terminal/output" then
        respond(nil, term:acp_output())
    elseif method == "terminal/wait_for_exit" then
        term:wait_for_exit(function(exit)
            respond(nil, { exitCode = exit.exitCode, signal = exit.signal })
        end)
    elseif method == "terminal/kill" then
        term:kill()
        respond(nil, vim.empty_dict())
    elseif method == "terminal/release" then
        term:release()
        respond(nil, vim.empty_dict())
    else
        respond({ code = -32601, message = "Method not found: " .. method })
    end
end

---`terminal/create`, under the sandbox: the command policy decides whether it
---runs (or asks), and isolation wraps it in the OS sandbox.
---@param params table
---@param respond fun(err: table?, result: any)
function Agent:_create_terminal(params, respond)
    local sid = params.sessionId
    local session = self.sessions[sid] ---@type conduit.SessionHandler?
    local cwd = Terminal.cwd_from_request(params, session and session.cwd or vim.fn.getcwd())
    local argv, shown = Terminal.argv_from_request(params)
    local exe = argv and argv[1]
    if not argv or not exe then
        return respond({ code = -32602, message = "missing command" })
    elseif vim.fn.executable(exe) == 0 then
        -- Checked here: wrapped in the OS sandbox, a missing command would only fail later.
        return respond({ code = -32603, message = ("could not run %s: executable not found"):format(exe) })
    end
    local function report_terminal(term)
        if session and session.on_terminal then
            session:on_terminal(term)
        end
    end
    local function refuse_request(reason)
        log.debug(("%s: refused to run %s: %s"):format(self.name, shown, reason))
        local term = Terminal.new("refused", { session_id = sid, command = shown })
        term.refused = reason
        report_terminal(term)
        respond({ code = -32603, message = ("blocked by the conduit sandbox: %s"):format(reason) })
    end
    local wrapped, isolated, wrap_err, unavailable = sandbox_isolation.wrap_command(argv, cwd)
    if not wrapped then
        return refuse_request(wrap_err or "isolation unavailable")
    end
    local function spawn_terminal(decision)
        self.terminal_count = self.terminal_count + 1
        local id = "term-" .. self.terminal_count
        local term, err = Terminal.spawn(id, params, cwd, { argv = wrapped, isolated = isolated })
        if not term then
            return respond({ code = -32603, message = ("could not run %s: %s"):format(params.command, err) })
        end
        term.decision = decision
        log.debug(("%s: terminal %s runs %s%s"):format(self.name, id, shown, isolated and " (isolated)" or ""))
        self.terminals[id] = term
        report_terminal(term)
        respond(nil, { terminalId = id })
    end
    local decision, reason = sandbox_commands.check_command(shown, cwd)
    if decision == "deny" then
        return refuse_request(reason or "denied")
    end
    if decision == "allow" and type(params.env) == "table" and #params.env > 0 then
        -- Variables like GIT_EXTERNAL_DIFF make allowed commands run other programs.
        decision, reason = "ask", "sets environment variables"
    end
    if unavailable == "ask" then
        -- No OS sandbox: even allowed commands need a yes, since nothing contains them.
        decision = "ask"
        reason = (reason and (reason .. "; ") or "") .. "no OS sandbox (sandbox-exec or bwrap) is installed"
    end
    if decision == "ask" then
        return sandbox.ask_user(self.name, ("run `%s`"):format(shown), reason, function(ok)
            if ok then
                spawn_terminal("asked")
            else
                refuse_request("declined")
            end
        end)
    end
    spawn_terminal("allowed")
end

---Track a display terminal from a tool call's `_meta` (the `terminal_output`
---extension), before the session handler renders the update.
---@param sid string
---@param meta table
function Agent:_track_display_terminal(sid, meta)
    local info = meta.terminal_info or meta.terminal_output or meta.terminal_output_delta or meta.terminal_exit
    local id = type(info) == "table" and info.terminal_id
    if type(id) ~= "string" then
        return
    end
    local term = self.terminals[id]
    if not term then
        term = Terminal.new(id, { session_id = sid })
        self.terminals[id] = term
    end
    if type(meta.terminal_output) == "table" and type(meta.terminal_output.data) == "string" then
        term:set_output(meta.terminal_output.data)
    end
    if type(meta.terminal_output_delta) == "table" and type(meta.terminal_output_delta.data) == "string" then
        term:append_output(meta.terminal_output_delta.data)
    end
    if type(meta.terminal_exit) == "table" then
        local exit = meta.terminal_exit
        term:record_exit({
            exitCode = type(exit.exit_code) == "number" and math.floor(exit.exit_code) or nil,
            signal = type(exit.signal) == "string" and exit.signal or nil,
        })
    end
end

---Kill and forget a session's terminals.
---@param sid string
function Agent:_release_terminals(sid)
    for id, term in pairs(self.terminals) do
        if term.session_id == sid then
            term:release()
            self.terminals[id] = nil
        end
    end
end

---Look up a terminal (live, released or display) to show in a tool call.
---@param id string
---@return conduit.Terminal?
function Agent:find_terminal(id)
    return self.terminals[id]
end
