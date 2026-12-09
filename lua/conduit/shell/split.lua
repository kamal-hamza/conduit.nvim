--- Splitting a shell line into simple commands, the way the command policy
--- needs to see it.
local M = {}

---@class conduit.CommandParts
---@field parts string[] Simple commands, trimmed, wrappers (`env`, `nohup`, ...) removed
---@field substitution boolean The line uses `$(...)` or backticks
---@field redirects string[] Files written with `>` or `>>`

-- Commands that run the rest of their arguments as a command.
local WRAPPERS = { env = true, command = true, exec = true, nohup = true, time = true, nice = true, xargs = true }

---Drop leading `VAR=value` assignments and wrappers, so `env sudo x` is seen as `sudo x`.
---@param part string
---@return string
function M.strip_command_wrappers(part)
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
        local part = M.strip_command_wrappers(vim.trim(table.concat(cur)))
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

return M
