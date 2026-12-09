--- Session options (model, effort, mode, ...): picking one with vim.ui.select.
--- Parsing and finding options is `acp.options`; it's re-exported here for the
--- modules that still read it from this one.
local acp = require("conduit.acp")

local M = {}

M.from_config_options = acp.options.from_config_options
M.from_session = acp.options.from_session
M.find_option = acp.options.find_option
M.current_choice_name = acp.options.current_choice_name

---Let the user pick an option (unless `key` is given) and then a value.
---@param options conduit.Option[]
---@param key? string
---@param cb fun(option: conduit.Option, value: string)
function M.pick_option_value(options, key, cb)
    local function pick_value(option)
        vim.ui.select(option.choices, {
            prompt = option.name,
            format_item = function(c)
                local mark = c.value == option.current and "● " or "  "
                return mark .. c.name .. (c.description and (" — " .. c.description) or "")
            end,
        }, function(choice)
            if choice then
                cb(option, choice.value)
            end
        end)
    end

    if key then
        local option = M.find_option(options, key)
        if not option then
            return vim.notify(("[conduit] agent has no %q option"):format(key), vim.log.levels.WARN)
        end
        return pick_value(option)
    end
    if #options == 0 then
        return vim.notify("[conduit] agent exposes no session options", vim.log.levels.WARN)
    end
    vim.ui.select(options, {
        prompt = "Session option",
        format_item = function(o)
            return ("%s: %s"):format(o.name, M.current_choice_name(o))
        end,
    }, function(option)
        if option then
            pick_value(option)
        end
    end)
end

return M
