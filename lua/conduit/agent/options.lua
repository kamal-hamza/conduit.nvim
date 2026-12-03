--- Agent methods for session options (model, mode, effort, ...): storing what
--- the agent reports, applying configured defaults, and setting one.
---@class (partial) conduit.Agent
local Agent = require("conduit.agent.class")
local log = require("conduit.log")
local options = require("conduit.options")
local sandbox = require("conduit.sandbox")
local status = require("conduit.ui.status")

---@param sid string
---@param defaults table<string, string>
---@param cb fun()
function Agent:_apply_default_options(sid, defaults, cb)
    local keys = vim.tbl_keys(defaults)
    table.sort(keys)
    local function apply_default_at(i)
        local key = keys[i]
        if not key then
            return cb()
        end
        local option = options.find_option(self.options[sid] or {}, key)
        if not option then
            log.warn(("%s has no %q option, ignoring default"):format(self.name, key))
            return apply_default_at(i + 1)
        end
        if option.current == defaults[key] then
            return apply_default_at(i + 1)
        end
        self:set_option(sid, option.id, defaults[key], function(err)
            if err then
                log.warn(("could not set %s=%s: %s"):format(key, defaults[key], err))
            end
            apply_default_at(i + 1)
        end)
    end
    apply_default_at(1)
end

---@param sid string
---@param opts conduit.Option[]
function Agent:_store_options(sid, opts)
    self.options[sid] = opts
    if #opts > 0 then
        self.last_options = opts
    end
    status.emit_change()
end

---@param sid string
---@return conduit.Option[]
function Agent:get_options(sid)
    return self.options[sid] or {}
end

---@param sid string
---@param id string Option id
---@param value string
---@param cb? fun(err: string?)
function Agent:set_option(sid, id, value, cb)
    cb = cb or function(err)
        if err then
            log.error(err)
        end
    end
    local option = options.find_option(self:get_options(sid), id)
    if not option then
        return cb(("unknown option %q"):format(id))
    end
    local refused = sandbox.check_option(option, value)
    if refused then
        return cb(refused)
    end
    local method, params
    if option.legacy == "mode" then
        method, params = "session/set_mode", { sessionId = sid, modeId = value }
    elseif option.legacy == "model" then
        method, params = "session/set_model", { sessionId = sid, modelId = value }
    else
        method, params = "session/set_config_option", { sessionId = sid, configId = option.id, value = value }
    end
    self:_request(method, params, function(err, result)
        if err then
            return cb(Agent.error_message(err))
        end
        if result and result.configOptions then
            self:_store_options(sid, options.from_config_options(result.configOptions))
        else
            option.current = value
            status.emit_change()
        end
        cb(nil)
    end)
end
