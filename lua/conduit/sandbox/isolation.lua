--- OS isolation for commands conduit runs for the agent (ACP terminals):
--- `sandbox-exec` on macOS, `bwrap` on Linux. Writes only to the roots and temp
--- dirs, no network unless allowed, and optionally a minimal environment.
local config = require("conduit.config")
local paths = require("conduit.sandbox.paths")
local shell = require("conduit.shell")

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

M.sandbox_exec_profile = shell.sandbox_exec_profile

---Wrap `cmd` for `backend`.
---@param cmd string[]
---@param backend string
---@param cwd string
---@return string[]
function M.wrap_for_backend(cmd, backend, cwd)
    local iso = sandbox_config().isolation
    return shell.wrap_for_backend(cmd, backend, { writable = M.writable_dirs(), network = iso.network, cwd = cwd })
end

---The environment for a command: Neovim's (or the minimal set) plus `extra`.
---@param extra? table<string, string>
---@return table<string, string>? env, boolean clear Pass `clear` to vim.system's `clear_env`
function M.command_env(extra)
    if not paths.enabled() or sandbox_config().isolation.env ~= "minimal" then
        return extra, false
    end
    return shell.minimal_env(os.getenv, extra), true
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
