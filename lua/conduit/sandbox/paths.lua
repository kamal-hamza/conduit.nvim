--- Sandbox paths: whether the sandbox is on, its roots (the working directory
--- plus `sandbox.roots`), and the context the policy decides against.
local config = require("conduit.config")
local fs = require("conduit.fs")
local policy = require("conduit.policy")

local M = {}

---@return conduit.SandboxConfig
local function sandbox_config()
    return config.options.sandbox
end

---@return boolean
function M.enabled()
    return policy.is_enabled(sandbox_config())
end

---Canonical roots: the working directory and `sandbox.roots`.
---@return string[]
function M.roots()
    local out = { fs.canonical_path(vim.fn.getcwd()) }
    for _, root in ipairs(sandbox_config().roots or {}) do
        table.insert(out, fs.canonical_path(vim.fn.expand(root) --[[@as string]]))
    end
    return out
end

---@param path string
---@param cwd? string Base for relative paths
---@return string
function M.absolute_path(path, cwd)
    -- Not vim.fn.expand(): it runs `backticks` in paths the agent sends.
    path = vim.fs.normalize(path)
    if not vim.startswith(path, "/") and not path:match("^%a:[/\\]") then
        path = vim.fs.joinpath(cwd or vim.fn.getcwd(), path)
    end
    return fs.canonical_path(path)
end

---@param path string
---@return string
local function display(path)
    return vim.fn.fnamemodify(path, ":~")
end

---The context for policy decisions, now.
---@param cwd? string
---@return conduit.PolicyCtx
function M.ctx(cwd)
    return {
        sandbox = sandbox_config(),
        roots = M.roots(),
        cwd = cwd,
        resolve = M.absolute_path,
        display = display,
    }
end

---Whether `path` is inside one of the roots.
---@param path string
---@param cwd? string
---@return boolean
function M.is_inside_roots(path, cwd)
    return policy.is_inside_roots(M.absolute_path(path, cwd), M.roots())
end

---Decide on paths the agent wants to touch.
---@param paths string[]
---@param cwd? string
---@return conduit.Decision decision, string? reason
function M.check_paths(paths, cwd)
    return policy.check_paths(paths, M.ctx(cwd))
end

return M
