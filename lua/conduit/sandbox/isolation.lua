--- OS isolation for commands conduit runs for the agent (ACP terminals):
--- `sandbox-exec` on macOS, `bwrap` on Linux. Writes only to the roots and temp
--- dirs, no network unless allowed, and optionally a minimal environment.
local config = require("conduit.config")
local paths = require("conduit.sandbox.paths")

local M = {}

---@return conduit.SandboxConfig
local function sandbox_config()
    return config.options.sandbox
end

local backend_cache ---@type string|false|nil

---The OS sandbox available here: "sandbox-exec" (macOS), "bwrap" (Linux) or nil.
---@return string?
function M.backend()
    if backend_cache == nil then
        if vim.fn.has("mac") == 1 and vim.fn.executable("sandbox-exec") == 1 then
            backend_cache = "sandbox-exec"
        elseif vim.fn.has("linux") == 1 and vim.fn.executable("bwrap") == 1 then
            backend_cache = "bwrap"
        else
            backend_cache = false
        end
    end
    return backend_cache or nil
end

---For tests: pretend `name` is (or no backend is) installed.
---@param name? string|false
function M._set_backend(name)
    backend_cache = name
end

---Directories sandboxed commands may write: the roots, `isolation.writable`
---and the temp dirs, resolved through symlinks (the kernel sees real paths).
---@return string[]
function M.writable_dirs()
    local out, seen = {}, {} ---@type string[], table<string, true>
    local function add_real_dir(dir)
        if type(dir) ~= "string" or dir == "" then
            return
        end
        local real = vim.uv.fs_realpath(vim.fn.expand(dir) --[[@as string]])
        if real and not seen[real] then
            seen[real] = true
            table.insert(out, real)
        end
    end
    for _, root in ipairs(paths.roots()) do
        add_real_dir(root)
    end
    for _, dir in ipairs(sandbox_config().isolation.writable or {}) do
        add_real_dir(dir)
    end
    add_real_dir("/tmp")
    add_real_dir(os.getenv("TMPDIR"))
    add_real_dir(vim.fn.fnamemodify(vim.fn.tempname(), ":h:h"))
    return out
end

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

---Wrap `cmd` for `backend`.
---@param cmd string[]
---@param backend string
---@param cwd string
---@return string[]
function M.wrap_for_backend(cmd, backend, cwd)
    local iso = sandbox_config().isolation
    local writable = M.writable_dirs()
    if backend == "sandbox-exec" then
        return vim.list_extend({ "sandbox-exec", "-p", M.sandbox_exec_profile(writable, iso.network) }, cmd)
    end
    local args = { "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--die-with-parent" }
    for _, dir in ipairs(writable) do
        vim.list_extend(args, { "--bind", dir, dir })
    end
    if not iso.network then
        table.insert(args, "--unshare-net")
    end
    vim.list_extend(args, { "--chdir", cwd, "--" })
    return vim.list_extend(args, cmd)
end

-- Variables kept with `isolation.env = "minimal"`.
local MINIMAL_ENV = { "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TERM", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR" }

---The environment for a command: Neovim's (or the minimal set) plus `extra`.
---@param extra? table<string, string>
---@return table<string, string>? env, boolean clear Pass `clear` to vim.system's `clear_env`
function M.command_env(extra)
    if not paths.enabled() or sandbox_config().isolation.env ~= "minimal" then
        return extra, false
    end
    local env = {} ---@type table<string, string>
    for _, name in ipairs(MINIMAL_ENV) do
        env[name] = os.getenv(name)
    end
    return vim.tbl_extend("force", env, extra or {}), true
end

---How to run `cmd` for the agent: wrapped in the OS sandbox when isolation is
---on and available. `isolated` is false when the command runs as is.
---@param cmd string[]
---@param cwd string
---@return string[]? cmd, boolean isolated, string? err Nil `cmd` when it must not run
---@return conduit.Decision? unavailable What `isolation.unavailable` says, when no backend exists
function M.wrap_command(cmd, cwd)
    if not paths.enabled() or not sandbox_config().isolation.enabled then
        return cmd, false
    end
    local backend = M.backend()
    if backend then
        return M.wrap_for_backend(cmd, backend, cwd), true
    end
    local fallback = sandbox_config().isolation.unavailable
    if fallback == "deny" then
        return nil, false, "no OS sandbox (sandbox-exec or bwrap) is installed"
    end
    return cmd, false, nil, fallback == "run" and "allow" or "ask"
end

return M
