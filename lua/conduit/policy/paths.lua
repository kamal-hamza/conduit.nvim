--- Paths: whether they stay inside the roots.
local M = {}

---@param cfg conduit.SandboxConfig
---@return boolean
function M.is_enabled(cfg)
    return cfg.enabled ~= false
end

---Whether canonical path `abs` is one of `roots` or under one.
---@param abs string
---@param roots string[]
---@return boolean
function M.is_inside_roots(abs, roots)
    for _, root in ipairs(roots) do
        if abs == root or vim.startswith(abs, root:gsub("/$", "") .. "/") then
            return true
        end
    end
    return false
end

---Whether `path` (maybe relative to `ctx.cwd`) is inside the roots.
---@param ctx conduit.PolicyCtx
---@param path string
---@return boolean
function M.is_inside(ctx, path)
    return M.is_inside_roots(ctx.resolve(path, ctx.cwd), ctx.roots)
end

---Decide on paths the agent wants to touch.
---@param paths string[]
---@param ctx conduit.PolicyCtx
---@return conduit.Decision decision, string? reason
function M.check_paths(paths, ctx)
    if not M.is_enabled(ctx.sandbox) then
        return "allow"
    end
    for _, path in ipairs(paths) do
        if not M.is_inside(ctx, path) then
            return ctx.sandbox.outside == "ask" and "ask" or "deny",
                ("%s is outside the project"):format(ctx.display(path))
        end
    end
    return "allow"
end

return M
