--- Permission requests shown in vim.ui.select, with the sandbox's reason. What
--- a request is about and the prompt text come from `acp.permission`.
local acp = require("conduit.acp")

local M = {}

---@param path string
---@return string
local function display(path)
    return vim.fn.fnamemodify(path, ":~:.")
end

---Describe a tool call for a permission prompt, paths relative to the cwd or home.
---@param call table
---@return conduit.PermissionInfo
function M.describe_tool_call(call)
    return acp.permission.describe(call, display)
end

M.format_prompt = acp.permission.prompt_text
M.merge_tool_call = acp.tool.merge

---Show a `session/request_permission` request in vim.ui.select.
---@param agent_name string
---@param call table The request's tool call, merged over what's known about it
---@param params table
---@param respond fun(err: table?, result: any)
---@param reason? string Why the sandbox is asking
function M.ask(agent_name, call, params, respond, reason)
    vim.ui.select(params.options or {}, {
        prompt = M.format_prompt(agent_name, M.describe_tool_call(call), reason),
        format_item = function(option)
            return option.name
        end,
    }, function(choice)
        if choice then
            respond(nil, { outcome = { outcome = "selected", optionId = choice.optionId } })
        else
            respond(nil, { outcome = { outcome = "cancelled" } })
        end
    end)
end

return M
