--- Session options (model, effort, mode, ...), from ACP `configOptions` or the
--- older `modes`/`models` fields, normalized to one list.
local M = {}

---@class conduit.Choice
---@field value string
---@field name string
---@field description? string

---@class conduit.Option
---@field id string
---@field name string
---@field category? string ACP category: "mode", "model", "thought_level", ...
---@field current? string
---@field choices conduit.Choice[]
---@field legacy? "mode"|"model" Set through session/set_mode or session/set_model

---@param choices? table[]
---@return conduit.Choice[]
local function flatten_choices(choices)
    local out = {}
    for _, c in ipairs(choices or {}) do
        if c.options then
            -- Grouped select options.
            vim.list_extend(out, flatten_choices(c.options))
        else
            table.insert(out, { value = c.value, name = c.name or c.value, description = c.description })
        end
    end
    return out
end

---@param config_options table[]
---@return conduit.Option[]
function M.from_config_options(config_options)
    local out = {}
    for _, o in ipairs(config_options) do
        if o.type == nil or o.type == "select" then
            table.insert(out, {
                id = o.id,
                name = o.name or o.id,
                category = o.category,
                current = o.currentValue,
                choices = flatten_choices(o.options),
            })
        end
    end
    return out
end

---Build the option list from a `session/new` (or load/resume) result.
---@param result table
---@return conduit.Option[]
function M.from_session(result)
    if result.configOptions then
        return M.from_config_options(result.configOptions)
    end
    local out = {}
    if result.modes then
        local choices = {}
        for _, m in ipairs(result.modes.availableModes or {}) do
            table.insert(choices, { value = m.id, name = m.name, description = m.description })
        end
        table.insert(out, {
            id = "mode",
            name = "Mode",
            category = "mode",
            current = result.modes.currentModeId,
            choices = choices,
            legacy = "mode",
        })
    end
    if result.models then
        local choices = {}
        for _, m in ipairs(result.models.availableModels or {}) do
            table.insert(choices, { value = m.modelId, name = m.name, description = m.description })
        end
        table.insert(out, {
            id = "model",
            name = "Model",
            category = "model",
            current = result.models.currentModelId,
            choices = choices,
            legacy = "model",
        })
    end
    return out
end

-- Friendly names for ACP's standard option categories.
local aliases = { effort = "thought_level" }

---@param options conduit.Option[]
---@param key string Option id or category (e.g. "model", "effort", "thought_level")
---@return conduit.Option?
function M.find_option(options, key)
    for _, o in ipairs(options) do
        if o.id == key then
            return o
        end
    end
    for _, o in ipairs(options) do
        if o.category == key then
            return o
        end
    end
    if aliases[key] then
        return M.find_option(options, aliases[key])
    end
end

---@param option conduit.Option
---@return string
function M.current_choice_name(option)
    for _, c in ipairs(option.choices) do
        if c.value == option.current then
            return c.name
        end
    end
    return option.current or "?"
end

---The value `count` steps after the current one, wrapping around (negative
---counts go backwards).
---@param option conduit.Option
---@param count integer
---@return string?
function M.step_value(option, count)
    local n = #option.choices
    if n == 0 then
        return nil
    end
    local index = 0
    for i, c in ipairs(option.choices) do
        if c.value == option.current then
            index = i
        end
    end
    if index == 0 then
        -- Unknown current value: forward starts at the first, backward at the last.
        index = count > 0 and 0 or 1
    end
    return option.choices[(index - 1 + count) % n + 1].value
end

---A copy of `options` with `defaults` (option id or category → value) as their current values.
---@param options conduit.Option[]
---@param defaults table<string, string>
---@return conduit.Option[]
function M.with_defaults(options, defaults)
    local list = vim.deepcopy(options)
    for key, value in pairs(defaults) do
        local option = M.find_option(list, key)
        if option then
            option.current = value
        end
    end
    return list
end

---The current names of the model, effort and mode options, where present.
---@param options conduit.Option[]
---@return { model?: string, effort?: string, mode?: string }
function M.summary(options)
    local out = {}
    for field, key in pairs({ model = "model", effort = "thought_level", mode = "mode" }) do
        local option = M.find_option(options, key)
        if option then
            out[field] = M.current_choice_name(option)
        end
    end
    return out
end

return M
