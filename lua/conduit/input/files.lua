--- Where the `@` file list comes from, and turning a source's output into
--- relative paths. Pure: what's on PATH and whether the root is a git repo
--- come in as `env`; running the source is `mentions.files`.
local M = {}

---@alias conduit.FileSourceSetting "auto"|"git"|"fd"|"rg"|"walk"|string[]|fun(root: string): string[]

---How to list files.
---@class conduit.FilePlan
---@field kind "git"|"fd"|"rg"|"walk"|"command"|"function"
---@field argv? string[] For commands, run in the root
---@field fn? fun(root: string): string[]

---What `file_source` needs to know about the editor.
---@class conduit.FileSourceEnv
---@field git boolean The root is inside a git work tree
---@field executable table<string, boolean> Which of git, fd, fdfind, rg are on PATH

-- quotepath off: paths with non-ASCII characters as they are, not quoted.
M.GIT = { "git", "-c", "core.quotepath=off", "ls-files", "--cached", "--others", "--exclude-standard" }
M.FD = { "--type", "f", "--hidden", "--exclude", ".git" }
M.RG = { "rg", "--files", "--hidden", "--glob", "!.git" }

---@param env conduit.FileSourceEnv
---@return string[]?
local function fd_argv(env)
    for _, name in ipairs({ "fd", "fdfind" }) do
        if env.executable[name] then
            return vim.list_extend({ name }, M.FD)
        end
    end
    return nil
end

---The plan for `setting` (`completion.files.source`). Under "auto": git in a
---repo, else fd (or Debian's fdfind), else rg, else a directory walk. A named
---tool that isn't available falls back to the walk, with a reason.
---@param setting conduit.FileSourceSetting|nil
---@param env conduit.FileSourceEnv
---@return conduit.FilePlan plan, string? problem Why the setting couldn't be followed
function M.file_source(setting, env)
    if type(setting) == "function" then
        return { kind = "function", fn = setting }
    elseif type(setting) == "table" then
        if #setting == 0 then
            return { kind = "walk" }, "completion.files.source is an empty command"
        end
        return { kind = "command", argv = setting }
    end
    setting = setting or "auto"
    if setting == "walk" then
        return { kind = "walk" }
    elseif setting == "git" then
        if env.git and env.executable.git then
            return { kind = "git", argv = M.GIT }
        end
        return { kind = "walk" }, env.executable.git and "not a git repository" or "git isn't on PATH"
    elseif setting == "fd" then
        local argv = fd_argv(env)
        if argv then
            return { kind = "fd", argv = argv }
        end
        return { kind = "walk" }, "fd isn't on PATH"
    elseif setting == "rg" then
        if env.executable.rg then
            return { kind = "rg", argv = M.RG }
        end
        return { kind = "walk" }, "rg isn't on PATH"
    elseif setting ~= "auto" then
        return { kind = "walk" }, ("unknown completion.files.source %q"):format(tostring(setting))
    end
    if env.git and env.executable.git then
        return { kind = "git", argv = M.GIT }
    end
    local fd = fd_argv(env)
    if fd then
        return { kind = "fd", argv = fd }
    elseif env.executable.rg then
        return { kind = "rg", argv = M.RG }
    end
    return { kind = "walk" }
end

---Relative paths from a source's output (a string of lines, or a list):
---`./` and `\r` dropped, absolute paths under `root` made relative, paths
---outside it and duplicates dropped, at most `max` kept.
---@param output string|string[]
---@param root string Absolute, without a trailing slash
---@param max integer
---@return string[] files, boolean truncated
function M.file_list(output, root, max)
    local lines ---@type string[]
    if type(output) == "string" then
        lines = vim.split(output, "\n", { plain = true })
    else
        lines = output
    end
    local prefix = root:gsub("/+$", "") .. "/"
    local seen, files = {}, {} ---@type table<string, true>, string[]
    for _, line in ipairs(lines) do
        local path = type(line) == "string" and line:gsub("\r$", ""):gsub("\\", "/") or ""
        if path:sub(1, #prefix) == prefix then
            path = path:sub(#prefix + 1)
        elseif path:sub(1, 1) == "/" or path:match("^%a:/") then
            path = "" -- Outside the root.
        end
        while path:sub(1, 2) == "./" do
            path = path:sub(3)
        end
        if path ~= "" and not path:match("/$") and not path:match("^%.%./") and not seen[path] then
            if #files >= max then
                return files, true
            end
            seen[path] = true
            files[#files + 1] = path
        end
    end
    return files, false
end

---A short description of a plan, for `:checkhealth`.
---@param plan conduit.FilePlan
---@param setting conduit.FileSourceSetting|nil
---@return string
function M.describe(plan, setting)
    local name = plan.kind == "command" and ("`%s`"):format(table.concat(plan.argv, " "))
        or plan.kind == "function" and "a function"
        or plan.kind == "walk" and "a directory walk (depth 6, no dot-dirs or node_modules)"
        or plan.kind
    return (setting == nil or setting == "auto") and name .. " (auto)" or name
end

return M
