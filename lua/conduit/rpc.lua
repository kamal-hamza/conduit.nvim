--- Newline-delimited JSON-RPC 2.0 over a child process' stdio.
local acp = require("conduit.acp")
local log = require("conduit.log")

---@class conduit.Rpc
---@field proc vim.SystemObj
---@field next_id integer
---@field pending table<integer, fun(err: table?, result: any)>
---@field closed boolean
---@field buf string Unparsed stdout
---@field opts conduit.RpcOpts
local Rpc = {}
Rpc.__index = Rpc

---@class conduit.RpcOpts
---@field cwd? string
---@field env? table<string, string>
---@field on_request? fun(method: string, params: any, respond: fun(err: table?, result: any))
---@field on_notification? fun(method: string, params: any)
---@field on_stderr? fun(data: string)
---@field on_exit? fun(code: integer, signal: integer)

---@param cmd string[]
---@param opts conduit.RpcOpts
---@return conduit.Rpc?, string?
function Rpc.start(cmd, opts)
    local self = setmetatable({ next_id = 0, pending = {}, buf = "", opts = opts, closed = false }, Rpc)
    local ok, proc = pcall(vim.system, cmd, {
        cwd = opts.cwd,
        env = opts.env,
        stdin = true,
        -- vim.system calls back in a fast context, where most of the API is off limits.
        stdout = function(_, data)
            if data then
                vim.schedule(function()
                    self:_on_stdout(data)
                end)
            end
        end,
        stderr = function(_, data)
            if data and opts.on_stderr then
                vim.schedule(function()
                    opts.on_stderr(data)
                end)
            end
        end,
    }, function(obj)
        vim.schedule(function()
            self:_on_exit(obj.code, obj.signal)
        end)
    end)
    if not ok then
        return nil, tostring(proc)
    end
    self.proc = proc
    return self
end

function Rpc:_send(msg)
    if self.closed then
        return
    end
    msg.jsonrpc = "2.0"
    -- Writing to a process that just exited errors; its exit callback reports that instead.
    pcall(self.proc.write, self.proc, vim.json.encode(msg) .. "\n")
end

---@param method string
---@param params? table
---@param cb? fun(err: table?, result: any)
function Rpc:request(method, params, cb)
    if self.closed then
        if cb then
            cb({ code = acp.session.INTERNAL_ERROR, message = "agent process is not running" })
        end
        return
    end
    self.next_id = self.next_id + 1
    local id = self.next_id
    self.pending[id] = cb or function() end
    self:_send({ id = id, method = method, params = params or vim.empty_dict() })
end

---@param method string
---@param params? table
function Rpc:notify(method, params)
    self:_send({ method = method, params = params or vim.empty_dict() })
end

function Rpc:_on_stdout(data)
    local lines ---@type string[]
    lines, self.buf = acp.jsonrpc.take_lines(self.buf .. data)
    for _, line in ipairs(lines) do
        local msg = acp.jsonrpc.decode(line)
        if msg then
            -- A failing handler mustn't strand the lines after it until the agent writes again.
            local handled, err = pcall(self._dispatch, self, msg)
            if not handled then
                log.error("handling an agent message failed: " .. tostring(err))
            end
        elseif self.opts.on_stderr then
            -- Agents sometimes leak logs onto stdout; surface them as stderr.
            self.opts.on_stderr(line)
        end
    end
end

function Rpc:_dispatch(msg)
    local kind = acp.jsonrpc.kind(msg)
    if kind == "request" then
        local id = msg.id
        local responded = false
        local function respond(err, result)
            if responded then
                return
            end
            responded = true
            if err then
                self:_send({ id = id, error = err })
            else
                self:_send({ id = id, result = result == nil and vim.NIL or result })
            end
        end
        if not self.opts.on_request then
            return respond({ code = acp.session.METHOD_NOT_FOUND, message = "Method not found: " .. msg.method })
        end
        local ok, err = pcall(self.opts.on_request, msg.method, msg.params or {}, respond)
        if not ok then
            respond({ code = acp.session.INTERNAL_ERROR, message = tostring(err) })
        end
    elseif kind == "notification" then
        if self.opts.on_notification then
            self.opts.on_notification(msg.method, msg.params or {})
        end
    elseif kind == "response" then
        local cb = self.pending[msg.id]
        self.pending[msg.id] = nil
        if cb then
            cb(msg.error, msg.result)
        end
    end
end

function Rpc:_on_exit(code, signal)
    self.closed = true
    local pending = self.pending
    self.pending = {}
    for _, cb in pairs(pending) do
        cb({ code = acp.session.INTERNAL_ERROR, message = ("agent exited (code %d)"):format(code) })
    end
    if self.opts.on_exit then
        self.opts.on_exit(code, signal)
    end
end

function Rpc:stop()
    if self.closed then
        return
    end
    pcall(self.proc.write, self.proc, nil)
    pcall(self.proc.kill, self.proc, 15)
end

return Rpc
