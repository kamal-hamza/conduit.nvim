--- Sandbox paths: whether the sandbox is on, its roots (the working directory
--- plus `sandbox.roots`), and whether a path the agent names stays inside them.
local config = require("conduit.config")
local fs = require("conduit.fs")

local M = {}

---@return conduit.SandboxConfig
local function sandbox_config()
    return config.options.sandbox
end

---@return boolean
function M.enabled()
    return sandbox_config().enabled ~= false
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

---Whether `path` is inside one of the roots.
---@param path string
---@param cwd? string
---@return boolean
function M.is_inside_roots(path, cwd)
    local abs = M.absolute_path(path, cwd)
    for _, root in ipairs(M.roots()) do
        if abs == root or vim.startswith(abs, root:gsub("/$", "") .. "/") then
            return true
        end
    end
    return false
end

---Decide on paths the agent wants to touch.
---@param paths string[]
---@param cwd? string
---@return conduit.Decision decision, string? reason
function M.check_paths(paths, cwd)
    if not M.enabled() then
        return "allow"
    end
    for _, path in ipairs(paths) do
        if not M.is_inside_roots(path, cwd) then
            return sandbox_config().outside == "ask" and "ask" or "deny",
                ("%s is outside the project"):format(vim.fn.fnamemodify(path, ":~"))
        end
    end
    return "allow"
end

return M
