--- Terminals: commands the agent runs through the client (ACP `terminal/*`), and
--- "display terminals" that agents running commands themselves (Claude, Codex)
--- report in tool call `_meta` (`terminal_info`, `terminal_output[_delta]`,
--- `terminal_exit`). Both keep their output here; the sandbox decides whether
--- and how spawned commands run (see `conduit.sandbox`).
--- Spec: https://agentclientprotocol.com/protocol/terminals
local config = require("conduit.config")
local isolation = require("conduit.sandbox.isolation")
local shell = require("conduit.shell")
local text = require("conduit.text")

local uv = vim.uv

local SIGNALS = {
    [1] = "SIGHUP",
    [2] = "SIGINT",
    [3] = "SIGQUIT",
    [6] = "SIGABRT",
    [9] = "SIGKILL",
    [13] = "SIGPIPE",
    [14] = "SIGALRM",
    [15] = "SIGTERM",
}

-- Milliseconds between SIGTERM and SIGKILL when killing a command.
local KILL_GRACE_MS = 2000

---ACP `TerminalExitStatus`.
---@class conduit.ExitStatus
---@field exitCode? integer
---@field signal? string

---@class conduit.Terminal: conduit.RecordTerminal
---@field id string
---@field session_id? string
---@field command? string The command line, for display
---@field chunks string[] Output not yet joined
---@field size integer Bytes in `chunks`
---@field truncated boolean Earlier output was dropped to stay under `limit`
---@field limit integer Most bytes of output to keep
---@field exit? conduit.ExitStatus Set once the command has exited
---@field proc? vim.SystemObj The running command
---@field spawned boolean conduit runs the command (`terminal/create`), not a display terminal
---@field released boolean
---@field waiters fun(status: conduit.ExitStatus)[] Pending `terminal/wait_for_exit` replies
---@field isolated? boolean The command runs in the OS sandbox
---@field decision? "allowed"|"asked" How the sandbox let it run
---@field refused? string Why the sandbox refused to run it (never spawned)
---@field subscribers table<any, fun(term: conduit.Terminal)>
local Terminal = {}
Terminal.__index = Terminal

---Terminals with a running process, killed when Neovim exits.
---@type table<conduit.Terminal, true>
local live = setmetatable({}, { __mode = "k" })
local leave_autocmd = false

---@param id string
---@param opts? { session_id?: string, command?: string, limit?: integer }
---@return conduit.Terminal
function Terminal.new(id, opts)
    opts = opts or {}
    local limit = config.options.terminal.output_limit
    local requested = opts.limit
    if requested and requested >= 0 then
        limit = math.min(requested, limit)
    end
    return setmetatable({
        id = id,
        session_id = opts.session_id,
        command = opts.command,
        chunks = {},
        size = 0,
        truncated = false,
        limit = limit,
        released = false,
        spawned = false,
        waiters = {},
        subscribers = {},
    }, Terminal)
end

---Replace bytes that aren't valid UTF-8 with U+FFFD, so binary output can't
---produce invalid JSON.
Terminal.sanitize_utf8 = text.sanitize_utf8

---Keep only the newest `limit` bytes.
function Terminal:_trim_output()
    local all, truncated = text.tail_bytes(table.concat(self.chunks), self.limit)
    self.truncated = self.truncated or truncated
    self.chunks, self.size = { all }, #all
end

---@return string
function Terminal:output_text()
    if #self.chunks > 1 or self.size > self.limit then
        self:_trim_output()
    end
    return self.chunks[1] or ""
end

function Terminal:_notify_subscribers()
    for _, fn in pairs(self.subscribers) do
        pcall(fn, self)
    end
end

---Append output, dropping the oldest bytes beyond the limit.
---@param data string
function Terminal:append_output(data)
    if data == "" then
        return
    end
    table.insert(self.chunks, data)
    self.size = self.size + #data
    -- At twice the limit, so a chatty command isn't recopied on every chunk.
    if self.size > 2 * self.limit then
        self:_trim_output()
    end
    self:_notify_subscribers()
end

---Replace the whole output (a `terminal_output` snapshot).
---@param data string
function Terminal:set_output(data)
    local tail, truncated = text.tail_bytes(data, self.limit)
    self.chunks, self.size, self.truncated = { tail }, #tail, truncated
    self:_notify_subscribers()
end

---Record the exit and answer everyone waiting for it.
---@param status conduit.ExitStatus
function Terminal:record_exit(status)
    if self.exit then
        return
    end
    self.exit = status
    self.proc = nil
    live[self] = nil
    local waiters = self.waiters
    self.waiters = {}
    for _, respond in ipairs(waiters) do
        respond(status)
    end
    self:_notify_subscribers()
end

---ACP `terminal/output` result.
---@return table
function Terminal:acp_output()
    return {
        output = Terminal.sanitize_utf8(self:output_text()),
        truncated = self.truncated,
        exitStatus = self.exit and { exitCode = self.exit.exitCode, signal = self.exit.signal } or nil,
    }
end

---Call `respond(status)` once the command exits (right away if it has).
---@param respond fun(status: conduit.ExitStatus)
function Terminal:wait_for_exit(respond)
    if self.exit then
        return respond(self.exit)
    end
    table.insert(self.waiters, respond)
end

---@param key any
---@param fn fun(term: conduit.Terminal)
function Terminal:subscribe(key, fn)
    self.subscribers[key] = fn
end

---@param key any
function Terminal:unsubscribe(key)
    self.subscribers[key] = nil
end

---@param sig integer
function Terminal:_send_signal(sig)
    local proc = self.proc
    if not proc then
        return
    end
    -- Signal the whole process group (`detach` made one), or `sh -c` would leave its children running.
    if vim.fn.has("win32") == 0 and proc.pid then
        if uv.kill(-proc.pid, sig) == 0 then
            return
        end
    end
    pcall(proc.kill, proc, sig)
end

---Kill the command, keeping its output (`terminal/kill`).
function Terminal:kill()
    if not self.proc or self.exit then
        return
    end
    self:_send_signal(15)
    vim.defer_fn(function()
        if self.proc and not self.exit then
            self:_send_signal(9)
        end
    end, KILL_GRACE_MS)
end

---Kill the command if it's running and stop accepting requests for it
---(`terminal/release`). The output stays for tool calls that show it.
function Terminal:release()
    self:kill()
    self.released = true
    self.waiters = {}
end

---The argv for a `terminal/create` request, and the command line to show.
---@param params table ACP `CreateTerminalRequest`
---@return string[]? argv, string shown
function Terminal.argv_from_request(params)
    return shell.argv_from_request(params, {
        is_executable = function(name)
            return vim.fn.executable(name) == 1
        end,
        windows = vim.fn.has("win32") == 1,
    })
end

Terminal.cwd_from_request = shell.cwd_from_request

---Start a command for `terminal/create`.
---@param id string
---@param params table ACP `CreateTerminalRequest`
---@param cwd string
---@param opts? { argv?: string[], isolated?: boolean } `argv` replaces the request's (the sandboxed command)
---@return conduit.Terminal?, string?
function Terminal.spawn(id, params, cwd, opts)
    opts = opts or {}
    local argv, shown = Terminal.argv_from_request(params)
    local cmd = opts.argv or argv
    if not cmd then
        return nil, "missing command"
    end
    if vim.fn.isdirectory(cwd) == 0 then
        return nil, "no such directory: " .. cwd
    end
    local extra ---@type table<string, string>?
    for _, var in ipairs(type(params.env) == "table" and params.env or {}) do
        if type(var.name) == "string" then
            extra = extra or {}
            extra[var.name] = tostring(var.value or "")
        end
    end
    local env, clear_env = isolation.command_env(extra)

    local term = Terminal.new(id, {
        session_id = params.sessionId,
        command = shown,
        limit = type(params.outputByteLimit) == "number" and math.floor(params.outputByteLimit) or nil,
    })
    term.isolated = opts.isolated == true
    local function on_output(_, data)
        if data then
            vim.schedule(function()
                term:append_output(data)
            end)
        end
    end
    local ok, proc = pcall(vim.system, cmd, {
        cwd = cwd,
        env = env,
        clear_env = clear_env,
        -- Its own process group, so kill() reaches the whole command.
        detach = true,
        stdout = on_output,
        stderr = on_output,
    }, function(obj)
        vim.schedule(function()
            local signal = obj.signal ~= 0 and (SIGNALS[obj.signal] or ("SIG" .. obj.signal)) or nil
            term:record_exit({ exitCode = not signal and obj.code or nil, signal = signal })
        end)
    end)
    if not ok then
        return nil, tostring(proc)
    end
    term.proc = proc
    term.spawned = true
    live[term] = true
    if not leave_autocmd then
        leave_autocmd = true
        vim.api.nvim_create_autocmd("VimLeavePre", {
            group = vim.api.nvim_create_augroup("conduit_terminal", { clear = true }),
            desc = "Kill commands started by conduit agents",
            callback = function()
                for t in pairs(live) do
                    t:_send_signal(9)
                end
            end,
        })
    end
    return term
end

---Text for showing output in a buffer: no ANSI escapes, carriage returns
---resolved, as lines.
Terminal.display_lines = text.display_lines

---A short description of the exit, or nil while running or for a clean exit.
---@return string?
function Terminal:exit_description()
    local exit = self.exit
    if not exit then
        return nil
    elseif exit.signal then
        return "killed by " .. exit.signal
    elseif exit.exitCode and exit.exitCode ~= 0 then
        return "exit code " .. exit.exitCode
    end
end

return Terminal
