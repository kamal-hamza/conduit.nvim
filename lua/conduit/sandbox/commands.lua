--- The command policy: split a shell line into simple commands, then allow,
--- deny or ask about it from `sandbox.commands` patterns. A guardrail, not a
--- boundary: a determined command can get past a pattern (see `sandbox.isolation`).
local config = require("conduit.config")
local paths = require("conduit.sandbox.paths")

local M = {}

---@alias conduit.Decision "allow"|"deny"|"ask"

---@return conduit.SandboxConfig
local function sandbox_config()
    return config.options.sandbox
end

---@class conduit.CommandParts
---@field parts string[] Simple commands, trimmed, wrappers (`env`, `nohup`, ...) removed
---@field substitution boolean The line uses `$(...)` or backticks
---@field redirects string[] Files written with `>` or `>>`

-- Commands that run the rest of their arguments as a command.
local WRAPPERS = { env = true, command = true, exec = true, nohup = true, time = true, nice = true, xargs = true }

---Drop leading `VAR=value` assignments and wrappers, so `env sudo x` is seen as `sudo x`.
---@param part string
---@return string
local function strip_command_wrappers(part)
    while true do
        local before = part
        -- Drop a leading subshell `(` and one `VAR=value` assignment per pass.
        part = part:gsub("^%(+%s*", ""):gsub("^[%a_][%w_]*=%S*%s+", "")
        local word, rest = part:match("^(%S+)%s+(.*)$")
        if word and rest and WRAPPERS[word] then
            part = rest:gsub("^%-%S*%s+", "")
        elseif word == "timeout" and rest then
            part = rest:gsub("^%S+%s+", "")
        end
        if part == before then
            return vim.trim((part:gsub("%)+$", "")))
        end
    end
end

---Split a shell command line into simple commands at unquoted `&&`, `||`,
---`;`, `|`, `&` and newlines, noting command substitution and redirections.
---@param line string
---@return conduit.CommandParts
function M.split_command_line(line)
    local parts, redirects = {}, {} ---@type string[], string[]
    local substitution = false
    local cur, quote = {}, nil ---@type string[], string?
    local i, n = 1, #line
    local function flush_part()
        local part = strip_command_wrappers(vim.trim(table.concat(cur)))
        if part ~= "" then
            table.insert(parts, part)
        end
        cur = {}
    end
    while i <= n do
        local c = line:sub(i, i)
        if quote then
            if c == quote then
                quote = nil
            elseif quote == '"' and (c == "`" or line:sub(i, i + 1) == "$(") then
                substitution = true
            elseif c == "\\" and quote == '"' then
                table.insert(cur, c)
                i = i + 1
                c = line:sub(i, i)
            end
            table.insert(cur, c)
        elseif c == "'" or c == '"' then
            quote = c
            table.insert(cur, c)
        elseif c == "\\" then
            table.insert(cur, line:sub(i, i + 1))
            i = i + 1
        elseif c == "`" or line:sub(i, i + 1) == "$(" or line:sub(i, i + 1) == "<(" or line:sub(i, i + 1) == ">(" then
            substitution = true
            table.insert(cur, c)
        elseif c == ";" or c == "\n" or c == "|" or c == "&" then
            -- `2>&1` and `&>` are redirections, not separators.
            local prev = line:sub(i - 1, i - 1)
            if c == "&" and (prev == ">" or prev == "<" or line:sub(i + 1, i + 1) == ">") then
                table.insert(cur, c)
            else
                flush_part()
                if (c == "|" or c == "&") and line:sub(i + 1, i + 1) == c then
                    i = i + 1
                end
            end
        elseif c == ">" then
            local target = line:sub(i + 1):match("^>?%s*([^%s;&|<>]+)")
            if target and not target:match("^&") then
                table.insert(redirects, (target:gsub("^['\"]", ""):gsub("['\"]$", "")))
            end
            table.insert(cur, c)
        else
            table.insert(cur, c)
        end
        i = i + 1
    end
    flush_part()
    return { parts = parts, substitution = substitution, redirects = redirects }
end

---@param part string
---@param patterns string[]
---@return string? pattern The first that matches
local function first_matching_pattern(part, patterns)
    for _, pattern in ipairs(patterns or {}) do
        local ok, found = pcall(string.find, part, pattern)
        if ok and found then
            return pattern
        end
    end
end

-- Redirections that never touch a real file.
local HARMLESS = { ["/dev/null"] = true, ["/dev/stdout"] = true, ["/dev/stderr"] = true }

---The first path argument of `part` outside the roots, e.g. `~/.ssh/id_rsa` in `cat ~/.ssh/id_rsa`.
---@param part string
---@param cwd? string
---@return string?
local function outside_path_arg(part, cwd)
    for word in part:gmatch("%S+") do
        local path = word:gsub("^%-%-?[%w-]+=", ""):gsub("^[<>]+", ""):gsub("^['\"]", ""):gsub("['\"]$", "")
        if
            (path:find("^[/~]") or path:find("%.%."))
            and not HARMLESS[path]
            and not paths.is_inside_roots(path, cwd)
        then
            return path
        end
    end
end

---Decide on a command line (or several lines of one script).
---@param command string|string[]
---@param cwd? string
---@return conduit.Decision decision, string? reason
function M.check_command(command, cwd)
    if not paths.enabled() then
        return "allow"
    end
    local line = type(command) == "table" and table.concat(command, "\n") or command --[[@as string]]
    local policy = sandbox_config().commands or {}
    local split = M.split_command_line(line)
    for _, part in ipairs(split.parts) do
        local rule = first_matching_pattern(part, policy.deny)
        if rule then
            return "deny", ("`%s` is blocked by sandbox.commands.deny"):format(part)
        end
    end
    for _, target in ipairs(split.redirects) do
        if not HARMLESS[target] then
            local decision, reason = paths.check_paths({ target }, cwd)
            if decision ~= "allow" then
                return decision, "writes " .. (reason or target)
            end
        end
    end
    if #split.parts == 0 then
        return "ask", "empty command"
    end
    if split.substitution then
        return policy.default == "deny" and "deny" or "ask", "uses command substitution"
    end
    for _, part in ipairs(split.parts) do
        if not first_matching_pattern(part, policy.allow) then
            local default = policy.default or "ask"
            return default, default ~= "allow" and ("`%s` isn't in sandbox.commands.allow"):format(part) or nil
        end
        -- Allowed commands still mustn't read what fs/* requests can't.
        local outside = outside_path_arg(part, cwd)
        if outside then
            return policy.default == "deny" and "deny" or "ask",
                ("`%s` reads %s, outside the project"):format(part, vim.fn.fnamemodify(outside, ":~"))
        end
    end
    return "allow"
end

return M
