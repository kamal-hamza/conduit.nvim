--- Agent methods answering what the agent asks of Neovim: `fs/*` reads and
--- writes and permission requests, each through the sandbox first.
---@class (partial) conduit.Agent
local Agent = require("conduit.agent.class")
local fs = require("conduit.fs")
local log = require("conduit.log")
local permission = require("conduit.ui.permission")
local review_tracking = require("conduit.review.tracking")
local sandbox = require("conduit.sandbox")
local sandbox_paths = require("conduit.sandbox.paths")

---Run `fn` if the sandbox lets the agent touch `paths`; otherwise answer with an error.
---@param paths string[]
---@param what string For the prompt, e.g. "write foo.lua"
---@param respond fun(err: table?, result: any)
---@param fn fun()
function Agent:_guard_paths(paths, what, respond, fn)
    local decision, reason = sandbox_paths.check_paths(paths)
    if decision == "allow" then
        return fn()
    end
    local function refuse_request()
        log.debug(("%s: refused to %s: %s"):format(self.name, what, reason or ""))
        respond({ code = -32603, message = ("blocked by the conduit sandbox: %s"):format(reason or what) })
    end
    if decision == "deny" then
        return refuse_request()
    end
    sandbox.ask_user(self.name, what, reason, function(allowed)
        if allowed then
            fn()
        else
            refuse_request()
        end
    end)
end

function Agent:_on_request(method, params, respond)
    if method == "fs/read_text_file" then
        local path = tostring(params.path)
        self:_guard_paths({ path }, "read " .. vim.fn.fnamemodify(path, ":~:."), respond, function()
            local result, err = fs.read_text_file(params)
            respond(err, result)
        end)
    elseif method == "fs/write_text_file" then
        local path = tostring(params.path)
        self:_guard_paths({ path }, "write " .. vim.fn.fnamemodify(path, ":~:."), respond, function()
            local session = self.sessions[params.sessionId] ---@type conduit.SessionHandler?
            if session then
                review_tracking.before_write(session, params.path)
            end
            local result, err = fs.write_text_file(params)
            if session and not err then
                review_tracking.after_write(params.path)
            end
            respond(err, result)
        end)
    elseif vim.startswith(method, "terminal/") then
        self:_handle_terminal_request(method, params, respond)
    elseif method == "session/request_permission" then
        local session = self.sessions[params.sessionId]
        if not session then
            return respond(nil, { outcome = { outcome = "cancelled" } })
        end
        review_tracking.on_permission(session, params.toolCall)
        self:_handle_permission_request(session, params, respond)
    else
        respond({ code = -32601, message = "Method not found: " .. method })
    end
end

---Answer a permission request from the sandbox policy when it can, else ask the user.
---@param session conduit.SessionHandler
---@param params table
---@param respond fun(err: table?, result: any)
function Agent:_handle_permission_request(session, params, respond)
    local call = params.toolCall or {}
    local known = session.tools and session.tools[call.toolCallId]
    local merged = permission.merge_tool_call(known, call)
    local decision, reason = sandbox.check_tool(merged, session.cwd)
    local id = type(call.toolCallId) == "string" and call.toolCallId or ""
    local option = decision ~= "ask" and sandbox.permission_option_for(params.options, decision) or nil
    if decision == "deny" and not option then
        -- No way to say no once: cancelling the request refuses it too.
        option = { optionId = nil }
    end
    if option then
        log.debug(("%s: sandbox %s %s: %s"):format(self.name, decision, merged.title or id, reason or ""))
        if session.on_decision then
            session:on_decision(id, decision, reason)
        end
        if decision == "deny" then
            vim.notify(("[conduit] refused: %s"):format(reason or (merged.title or "tool call")), vim.log.levels.WARN)
        end
        if not option.optionId then
            return respond(nil, { outcome = { outcome = "cancelled" } })
        end
        return respond(nil, { outcome = { outcome = "selected", optionId = option.optionId } })
    end
    session:request_permission(params, function(err, result)
        if session.on_decision then
            local chosen = result and result.outcome and result.outcome.optionId
            local picked = "deny"
            for _, o in ipairs(params.options or {}) do
                if o.optionId == chosen and type(o.kind) == "string" and vim.startswith(o.kind, "allow") then
                    picked = "allow"
                end
            end
            session:on_decision(id, "asked: " .. picked, reason)
        end
        respond(err, result)
    end, reason)
end
