--- The status model: agent, model, effort, mode, state and context use for an
--- agent session, and change notifications (the inline prompt title and the
--- history read from here).
local acp = require("conduit.acp")
local log = require("conduit.log")

local M = {}

---@class conduit.StatusInfo
---@field agent string
---@field model? string Display name of the current model
---@field effort? string
---@field mode? string
---@field state "not started"|"loading"|"working"|"ready"|"disconnected"
---@field context? { used: integer, size: integer, percent: integer, cost?: { amount: number, currency: string } }
---@field frame? string Spinner frame while working
---@field options conduit.Option[] The session's options (for pickers)

---@type table<integer, fun()>
local listeners = {}
local next_id = 0
local scheduled = false

---@param fn fun()
---@return integer id
function M.subscribe(fn)
    next_id = next_id + 1
    listeners[next_id] = fn
    return next_id
end

---@param id integer
function M.unsubscribe(id)
    listeners[id] = nil
end

---Tell every listener the status changed. Coalesced into one notification per
---event-loop tick, so a burst of updates redraws once.
function M.emit_change()
    if scheduled then
        return
    end
    scheduled = true
    vim.schedule(function()
        scheduled = false
        for id, fn in pairs(listeners) do
            local ok, err = pcall(fn)
            if not ok then
                listeners[id] = nil
                log.warn("status listener failed: " .. tostring(err))
            end
        end
        -- Statusline plugins (lualine, ...) can refresh on this.
        vim.api.nvim_exec_autocmds("User", { pattern = "ConduitStatus", modeline = false })
    end)
end

---Normalize an ACP `usage_update`.
M.parse_usage = acp.usage.parse

---Status of session `sid` on `agent` (or of the agent alone, before a session).
---@param agent conduit.Agent
---@param sid? string
---@param state? "not started"|"loading"|"working"|"ready"|"disconnected" Overrides the state
---@return conduit.StatusInfo
function M.session_status(agent, sid, state)
    local opts = sid and agent:get_options(sid) or {}
    local info = {
        agent = agent.name,
        state = state or (sid and "ready" or "not started"),
        options = opts,
    } ---@type conduit.StatusInfo
    local summary = acp.options.summary(opts)
    info.model, info.effort, info.mode = summary.model, summary.effort, summary.mode
    local usage = sid and agent.usage and agent.usage[sid]
    if usage then
        info.context = acp.usage.context(usage)
    end
    return info
end

return M
