-- conduit.policy: sandbox decisions against a context, no config or disk.
local policy = require("conduit.policy")

---@param sandbox? table Overrides of the sandbox config
---@return conduit.PolicyCtx
local function ctx(sandbox)
    return {
        sandbox = vim.tbl_deep_extend("force", {
            enabled = true,
            outside = "deny",
            bypass = false,
            commands = { allow = { "^ls%f[%s%z]", "^git status" }, deny = { "^sudo%f[%s%z]" }, default = "ask" },
            isolation = { enabled = true, network = false, env = "inherit", unavailable = "ask" },
        }, sandbox or {}),
        roots = { "/p", "/tmp" },
        cwd = "/p",
        resolve = function(path, cwd)
            path = path:gsub("^~", "/home/u")
            return vim.startswith(path, "/") and path or (cwd .. "/" .. path)
        end,
        display = function(path)
            return path
        end,
    }
end

test("policy: paths inside and outside the roots", function()
    assert(policy.is_inside_roots("/p/a", { "/p" }) and not policy.is_inside_roots("/pa", { "/p" }))
    assert(policy.check_paths({ "a.lua", "/tmp/x" }, ctx()) == "allow")
    local decision, reason = policy.check_paths({ "/etc/passwd" }, ctx())
    assert(decision == "deny" and reason == "/etc/passwd is outside the project")
    assert(policy.check_paths({ "/etc/passwd" }, ctx({ outside = "ask" })) == "ask")
    assert(policy.check_paths({ "/etc/passwd" }, ctx({ enabled = false })) == "allow")
end)

test("policy: commands by pattern, part by part", function()
    assert(policy.check_command("ls -la", ctx()) == "allow")
    assert(policy.check_command("ls && sudo rm x", ctx()) == "deny")
    local decision, reason = policy.check_command("ls > /etc/x", ctx())
    assert(decision == "deny" and reason == "writes /etc/x is outside the project", reason)
    assert(policy.check_command("ls > /dev/null", ctx()) == "allow")
    assert(select(2, policy.check_command("ls $(pwd)", ctx())) == "uses command substitution")
    decision, reason = policy.check_command("ls ~/.ssh", ctx())
    assert(decision == "ask" and assert(reason):find("outside the project"), reason)
    assert(policy.check_command("make", ctx()) == "ask")
    assert(policy.check_command({ "ls", "git status" }, ctx()) == "allow")
end)

test("policy: terminals ask when they set env or nothing isolates them", function()
    assert(policy.check_terminal("ls", ctx(), {}) == "allow")
    assert(select(2, policy.check_terminal("ls", ctx(), { sets_env = true })) == "sets environment variables")
    local decision, reason = policy.check_terminal("ls", ctx(), { unavailable = "ask" })
    assert(decision == "ask" and assert(reason):find("no OS sandbox"), reason)
    assert(policy.check_terminal("sudo ls", ctx(), { unavailable = "ask" }) == "deny")
end)

test("policy: tool calls, options, session meta and the summary", function()
    assert(policy.check_tool({ kind = "read", locations = { { path = "/etc/x" } } }, ctx()) == "deny")
    assert(policy.check_tool({ kind = "execute", rawInput = { command = "ls" } }, ctx()) == "allow")
    assert(policy.check_tool({ kind = "fetch" }, ctx()) == "ask")
    assert(policy.check_tool({ kind = "edit", locations = { { path = "a.lua" } } }, ctx()) == "allow")
    assert(policy.check_tool({ kind = "delete", locations = { { path = "a.lua" } } }, ctx()) == "allow")
    assert(policy.check_tool({ kind = "edit", locations = { { path = "/etc/x" } } }, ctx()) == "deny")
    assert(policy.check_tool({ kind = "edit" }, ctx({ enabled = false })) == "allow")
    assert(policy.check_tool({ kind = "fetch" }, ctx({ enabled = false })) == "ask")
    assert(vim.deep_equal(policy.tool_paths({ rawInput = { path = "a" } }, ctx()), { "/p/a" }))
    local mode = { id = "mode", name = "Mode", category = "mode", choices = {} }
    assert(policy.check_option(mode, "bypassPermissions", ctx().sandbox))
    assert(policy.check_option(mode, "bypassPermissions", ctx({ bypass = true }).sandbox) == nil)
    local meta = assert(policy.session_meta(ctx().sandbox, { "/p", "/tmp" }))
    assert(meta.claudeCode.options.allowDangerouslySkipPermissions == false)
    assert(vim.deep_equal(meta.additionalRoots, { "/tmp" }))
    assert(policy.session_meta(ctx({ enabled = false }).sandbox, {}) == nil)
    local lines = policy.describe(ctx().sandbox, { "/p" }, nil, function(p)
        return p
    end)
    assert(lines[1] == "roots: /p" and lines[4] == "isolation: unavailable (ask), network off, env inherit", lines[4])
end)

test("policy: with conduit's file tools, commands that write files are refused", function()
    local c = ctx({ commands = { default = "allow" } })
    c.writes = require("conduit.config").defaults.edits.write_commands
    for _, cmd in ipairs({
        "sed -i 's/a/b/' x.lua",
        "sed -ni 's/a/b/p' x.lua",
        "ls && perl -pi -e 's/a/b/' x.lua",
        "echo hi | tee x.lua",
        "git apply fix.patch",
        "git checkout -- x.lua",
        "patch -p1 < fix.patch",
    }) do
        local decision, reason = policy.check_command(cmd, c)
        assert(decision == "deny" and reason and reason:find("edit or write tool", 1, true), cmd)
    end
    local decision, reason = policy.check_command("echo hi > x.lua", c)
    assert(
        decision == "deny" and reason == "the command writes /p/x.lua: change files with the edit or write tool instead"
    )
    -- Reading, building and throwing output away still run.
    for _, cmd in ipairs({ "sed -n 1,5p x.lua", "sed --version", "make 2> /dev/null", "git checkout main", "ls" }) do
        assert(policy.check_command(cmd, c) == "allow", cmd)
    end
    -- Without the tools, it's the usual policy.
    c.writes = nil
    assert(policy.check_command("sed -i 's/a/b/' x.lua", c) == "allow")
end)
