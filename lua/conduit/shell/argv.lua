--- The command behind a tool call or a `terminal/create` request, and how to show it.
local M = {}

local SHELLS = { sh = true, bash = true, zsh = true, fish = true, dash = true }

---Quote `s` for a POSIX shell (single quotes, like `shellescape()`).
---@param s string
---@return string
function M.quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

---@param s string
---@return string[]
local function split_lines(s)
    return vim.split((s:gsub("\n+$", "")), "\n", { plain = true })
end

---The command a tool will run, from its `rawInput`, as lines. Agents shape this
---differently: Claude sends a string, Codex an argv list (often `bash -lc script`).
---@param raw any
---@return string[]?
function M.command_lines(raw)
    if type(raw) ~= "table" then
        return nil
    end
    local cmd = raw.command
    if type(cmd) == "string" and cmd ~= "" then
        return split_lines(cmd)
    end
    if type(cmd) ~= "table" or #cmd == 0 then
        return nil
    end
    local parts = {} ---@type string[]
    for _, part in ipairs(cmd) do
        if type(part) ~= "string" then
            return nil
        end
        table.insert(parts, part)
    end
    -- `bash -lc 'script'`: the script is what matters.
    local shell = vim.fs.basename(parts[1])
    if #parts == 3 and SHELLS[shell] and (parts[2] == "-c" or parts[2] == "-lc") then
        return split_lines(parts[3])
    end
    return { table.concat(parts, " ") }
end

---The command line to show for `command` and `args`.
---@param command string
---@param args string[]
---@return string
function M.command_label(command, args)
    if #args == 0 then
        return command
    end
    local parts = { command }
    for _, a in ipairs(args) do
        parts[#parts + 1] = a:find("[%s'\"]") and M.quote(a) or a
    end
    return table.concat(parts, " ")
end

---@class conduit.ArgvEnv
---@field is_executable fun(name: string): boolean
---@field windows? boolean

---The argv for a `terminal/create` request, and the command line to show.
---Some agents send a whole shell line as the command: that runs through a shell.
---@param params table ACP `CreateTerminalRequest`
---@param env conduit.ArgvEnv
---@return string[]? argv, string shown
function M.argv_from_request(params, env)
    local command = params.command
    if type(command) ~= "string" or command == "" then
        return nil, ""
    end
    local args = type(params.args) == "table" and params.args or {}
    local shown = M.command_label(command, args)
    local shell_line = #args == 0 and not env.is_executable(command) and command:find("[%s;&|<>$`'\"*?()]") ~= nil
    if shell_line then
        return env.windows and { "cmd.exe", "/s", "/c", command } or { "sh", "-c", command }, shown
    end
    return { command, unpack(args) }, shown
end

---The request's working directory, if absolute, else `default`.
---@param params table
---@param default string
---@return string
function M.cwd_from_request(params, default)
    local cwd = params.cwd
    if type(cwd) ~= "string" or not vim.startswith(cwd, "/") and not cwd:match("^%a:[/\\]") then
        return default
    end
    return cwd
end

return M
