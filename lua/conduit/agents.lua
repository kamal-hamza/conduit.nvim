--- The running agents, by name: one `conduit.Agent` (one subprocess) per
--- configured agent, created on first use and reused by every request after.
local Agent = require("conduit.agent")
local config = require("conduit.config")

local M = {}

---@type table<string, conduit.Agent>
M.all = {}

---The agent called `name` (default: `default_agent`), if it has been created.
---@param name? string
---@return conduit.Agent?
function M.get(name)
    return M.all[name or config.options.default_agent]
end

---The agent called `name` (default: `default_agent`), created on first use.
---Notifies and returns nil when no agent by that name is configured.
---@param name? string
---@return conduit.Agent?
function M.get_or_create(name)
    name = name or config.options.default_agent
    if not M.all[name] then
        local spec = config.options.agents[name]
        if not spec then
            vim.notify(("[conduit] unknown agent %q"):format(name), vim.log.levels.ERROR)
            return nil
        end
        M.all[name] = Agent.new(name, spec)
    end
    return M.all[name]
end

---The name of the agent inline requests use: `inline.agent`, else `default_agent`.
---@return string
function M.inline_name()
    return config.options.inline.agent or config.options.default_agent
end

---Stop every agent's process.
function M.stop_all()
    for _, agent in pairs(M.all) do
        agent:stop()
    end
end

return M
