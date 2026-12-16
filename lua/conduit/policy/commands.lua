--- The command policy: split a shell line into simple commands, then allow,
--- deny or ask about it from `sandbox.commands` patterns. A guardrail, not a
--- boundary: a determined command can get past a pattern (OS isolation is the boundary).
local paths = require("conduit.policy.paths")
local shell = require("conduit.shell")

local M = {}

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
---@param ctx conduit.PolicyCtx
---@return string?
local function outside_path_arg(part, ctx)
    for word in part:gmatch("%S+") do
        local path = word:gsub("^%-%-?[%w-]+=", ""):gsub("^[<>]+", ""):gsub("^['\"]", ""):gsub("['\"]$", "")
        if (path:find("^[/~]") or path:find("%.%.")) and not HARMLESS[path] and not paths.is_inside(ctx, path) then
            return path
        end
    end
end

---Decide on a command line (or several lines of one script).
---@param command string|string[]
---@param ctx conduit.PolicyCtx
---@return conduit.Decision decision, string? reason
function M.check_command(command, ctx)
    if not paths.is_enabled(ctx.sandbox) then
        return "allow"
    end
    local line = type(command) == "table" and table.concat(command, "\n") or command --[[@as string]]
    local policy = ctx.sandbox.commands or {}
    local split = shell.split_command_line(line)
    for _, part in ipairs(split.parts) do
        local rule = first_matching_pattern(part, policy.deny)
        if rule then
            return "deny", ("`%s` is blocked by sandbox.commands.deny"):format(part)
        end
    end
    if ctx.writes then
        for _, part in ipairs(split.parts) do
            if first_matching_pattern(part, ctx.writes) then
                return "deny", ("`%s` writes files: change files with the edit or write tool instead"):format(part)
            end
        end
        for _, target in ipairs(split.redirects) do
            if not HARMLESS[target] and paths.is_inside(ctx, target) then
                return "deny",
                    ("the command writes %s: change files with the edit or write tool instead"):format(
                        ctx.display(ctx.resolve(target, ctx.cwd))
                    )
            end
        end
    end
    for _, target in ipairs(split.redirects) do
        if not HARMLESS[target] then
            local decision, reason = paths.check_paths({ target }, ctx)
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
        local outside = outside_path_arg(part, ctx)
        if outside then
            return policy.default == "deny" and "deny" or "ask",
                ("`%s` reads %s, outside the project"):format(part, ctx.display(outside))
        end
    end
    return "allow"
end

---Decide on a `terminal/create` request: the command policy, then two reasons
---to ask anyway.
---@param command string The command line
---@param ctx conduit.PolicyCtx
---@param opts { sets_env?: boolean, unavailable?: conduit.Decision } `unavailable`: what
---`isolation.unavailable` says when there's no OS sandbox
---@return conduit.Decision decision, string? reason
function M.check_terminal(command, ctx, opts)
    local decision, reason = M.check_command(command, ctx)
    if decision == "deny" then
        return "deny", reason or "denied"
    end
    if decision == "allow" and opts.sets_env then
        -- Variables like GIT_EXTERNAL_DIFF make allowed commands run other programs.
        decision, reason = "ask", "sets environment variables"
    end
    if opts.unavailable == "ask" then
        -- No OS sandbox: even allowed commands need a yes, since nothing contains them.
        decision = "ask"
        reason = (reason and (reason .. "; ") or "") .. "no OS sandbox (sandbox-exec or bwrap) is installed"
    end
    return decision, reason
end

return M
