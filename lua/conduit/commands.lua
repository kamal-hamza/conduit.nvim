--- Agent slash commands (`/review`, `/compact`, ...). Agents advertise them with
--- `available_commands_update`; running one is just sending a prompt that
--- starts with `/name`. This module completes them at the start of a prompt
--- buffer and shows the command's input hint as ghost text.
local input = require("conduit.input")

local M = {}

local ns = vim.api.nvim_create_namespace("conduit.commands")

---Per-buffer command lists. Functions, because the session (and so the list)
---often doesn't exist yet when the buffer is created.
---@type table<integer, fun(): conduit.Command[]>
local sources = {}

---Commands available in `buf`.
---@param buf integer
---@return conduit.Command[]
function M.available_commands(buf)
    local source = sources[buf]
    if not source then
        return {}
    end
    local ok, list = pcall(source)
    return ok and type(list) == "table" and list or {}
end

---@param buf integer
---@param name string
---@return conduit.Command?
function M.find_command(buf, name)
    return input.find_command(M.available_commands(buf), name)
end

M.input_hint = input.input_hint
M.typed_command = input.typed_command
M.split_command = input.split_command

---Commands in `buf` matching `query`, best first: prefix matches in the
---agent's order, then other fuzzy matches.
---@param buf integer
---@param query string
---@return conduit.Command[]
function M.matching_commands(buf, query)
    return input.matching_commands(M.available_commands(buf), query, function(list, q)
        return vim.fn.matchfuzzy(list, q, { key = "name" })
    end)
end

---Show the input hint after `/name ` while no arguments have been typed.
---@param buf integer
function M.update_input_hint(buf)
    if not vim.api.nvim_buf_is_valid(buf) then
        return
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, 2, false)
    local name, spaced = input.command_being_typed(lines[1] or "")
    if not name or #lines > 1 then
        return
    end
    local cmd = M.find_command(buf, name)
    local hint = cmd and M.input_hint(cmd)
    if hint then
        vim.api.nvim_buf_set_extmark(buf, ns, 0, #lines[1], {
            virt_text = { { (spaced and "" or " ") .. hint, "ConduitPlaceholder" } },
            virt_text_pos = "inline",
        })
    end
end

---Offer `source`'s commands in `buf` and show input hints as you type.
---@param buf integer
---@param source fun(): conduit.Command[]
function M.attach_source(buf, source)
    sources[buf] = source
    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
        buffer = buf,
        callback = function()
            M.update_input_hint(buf)
        end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", {
        buffer = buf,
        once = true,
        callback = function()
            sources[buf] = nil
        end,
    })
end

return M
