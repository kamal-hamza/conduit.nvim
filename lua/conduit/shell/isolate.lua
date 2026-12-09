--- Wrapping a command in an OS sandbox: `sandbox-exec` (macOS) or `bwrap` (Linux).
local M = {}

-- Variables kept with `isolation.env = "minimal"`.
M.MINIMAL_ENV = { "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TERM", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR" }

---@param s string
---@return string
local function sbpl_string(s)
    -- Quote a path for the sandbox-exec profile language (backslashes and quotes escaped).
    return '"' .. s:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

---The sandbox-exec profile: everything allowed except writes outside
---`writable` and, unless allowed, the network.
---@param writable string[]
---@param network boolean
---@return string
function M.sandbox_exec_profile(writable, network)
    local lines = {
        "(version 1)",
        "(allow default)",
        "(deny file-write*)",
        "(allow file-write*",
    }
    for _, dir in ipairs(writable) do
        table.insert(lines, "  (subpath " .. sbpl_string(dir) .. ")")
    end
    vim.list_extend(lines, {
        '  (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/dtracehelper")',
        '  (regex #"^/dev/fd/") (regex #"^/dev/ttys"))',
    })
    if not network then
        table.insert(lines, "(deny network*)")
        table.insert(lines, "(allow network* (remote unix-socket))")
    end
    return table.concat(lines, "\n")
end

---@class conduit.IsolationOpts
---@field writable string[] Real paths of the directories the command may write
---@field network boolean
---@field cwd string

---`cmd` wrapped for `backend` ("sandbox-exec" or "bwrap").
---@param cmd string[]
---@param backend string
---@param opts conduit.IsolationOpts
---@return string[]
function M.wrap_for_backend(cmd, backend, opts)
    if backend == "sandbox-exec" then
        return vim.list_extend({ "sandbox-exec", "-p", M.sandbox_exec_profile(opts.writable, opts.network) }, cmd)
    end
    local args = { "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--die-with-parent" }
    for _, dir in ipairs(opts.writable) do
        vim.list_extend(args, { "--bind", dir, dir })
    end
    if not opts.network then
        table.insert(args, "--unshare-net")
    end
    vim.list_extend(args, { "--chdir", opts.cwd, "--" })
    return vim.list_extend(args, cmd)
end

---The minimal environment (`MINIMAL_ENV` looked up with `getenv`) plus `extra`.
---@param getenv fun(name: string): string?
---@param extra? table<string, string>
---@return table<string, string>
function M.minimal_env(getenv, extra)
    local env = {} ---@type table<string, string>
    for _, name in ipairs(M.MINIMAL_ENV) do
        env[name] = getenv(name)
    end
    return vim.tbl_extend("force", env, extra or {})
end

return M
