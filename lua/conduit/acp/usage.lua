--- Context window use, from ACP `usage_update`.
local M = {}

---@class conduit.Usage
---@field used integer Tokens in the context
---@field size integer Context window size
---@field cost? { amount: number, currency: string }

---Normalize an ACP `usage_update`.
---@param update table
---@return conduit.Usage?
function M.parse(update)
    local used, size = update.used, update.size
    if type(used) ~= "number" or type(size) ~= "number" or size <= 0 then
        return nil
    end
    local cost = type(update.cost) == "table" and update.cost or nil
    if cost and (type(cost.amount) ~= "number" or type(cost.currency) ~= "string") then
        cost = nil
    end
    return { used = math.floor(used), size = math.floor(size), cost = cost }
end

---Usage with the share of the window used, as a whole percentage.
---@param usage conduit.Usage
---@return { used: integer, size: integer, percent: integer, cost?: { amount: number, currency: string } }
function M.context(usage)
    return {
        used = usage.used,
        size = usage.size,
        percent = math.floor(usage.used / usage.size * 100 + 0.5),
        cost = usage.cost,
    }
end

return M
