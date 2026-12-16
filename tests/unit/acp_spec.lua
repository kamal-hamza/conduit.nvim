-- conduit.acp: protocol messages as data.
local acp = require("conduit.acp")

test("acp: options from legacy modes and models, stepping and defaults", function()
    local list = acp.options.from_session({
        modes = { currentModeId = "a", availableModes = { { id = "a", name = "Ask" }, { id = "b", name = "Build" } } },
        models = { currentModelId = "m1", availableModels = { { modelId = "m1", name = "One" } } },
    })
    assert(#list == 2 and list[1].legacy == "mode")
    local mode = assert(acp.options.find_option(list, "mode"))
    assert(acp.options.step_value(mode, 1) == "b" and acp.options.step_value(mode, -1) == "b")
    local changed = acp.options.with_defaults(list, { mode = "b" })
    assert(changed[1].current == "b" and list[1].current == "a")
    local summary = acp.options.summary(changed)
    assert(summary.mode == "Build" and summary.model == "One" and summary.effort == nil)
    local grouped = acp.options.from_config_options({
        { id = "e", category = "thought_level", options = { { options = { { value = "hi", name = "High" } } } } },
    })
    assert(assert(acp.options.find_option(grouped, "effort")).choices[1].name == "High")
end)

test("acp: usage", function()
    assert(acp.usage.parse({ used = 1, size = 0 }) == nil)
    local usage = assert(acp.usage.parse({ used = 4200.7, size = 10000, cost = { amount = 1 } }))
    assert(usage.used == 4200 and usage.cost == nil)
    assert(acp.usage.context(usage).percent == 42)
end)

test("acp: tool call paths by source, edits and merging", function()
    local call = {
        kind = "edit",
        title = "  Edit\nmore",
        locations = { { path = "a.lua", line = 3 } },
        content = { { type = "diff", path = "b.lua" }, { type = "content" } },
        rawInput = { file_path = "c.lua" },
        decision = "allow",
    }
    assert(vim.deep_equal(acp.tool.paths_from(call, { location = true, diff = true }), { "a.lua", "b.lua" }))
    assert(#acp.tool.paths(call) == 3 and acp.tool.paths(call)[3].from == "input")
    assert(acp.tool.is_edit({ content = { { type = "diff" } } }) and not acp.tool.is_edit({ kind = "read" }))
    assert(acp.tool.title_line(call) == "Edit")
    local merged = acp.tool.merge(call, { status = "completed" })
    assert(merged.status == "completed" and merged.kind == "edit" and merged.decision == nil)
end)

test("acp: permission descriptions, prompts and options", function()
    local info = acp.permission.describe({
        kind = "execute",
        rawInput = { command = "make" },
        locations = { { path = "/p/a", line = 2 } },
    }, function(p)
        return (p:gsub("^/p/", ""))
    end)
    assert(info.title == "run a command" and info.paths[1] == "a:2" and assert(info.command)[1] == "make")
    local prompt = acp.permission.prompt_text("mock", info, "not allowed")
    assert(prompt == "mock wants to run a command\nkind: execute\n  a:2\n$ make\nsandbox: not allowed", prompt)
    local options = { { kind = "allow_always", optionId = "aa" }, { kind = "reject_always", optionId = "ra" } }
    assert(acp.permission.option_for(options, "allow") == nil)
    assert(assert(acp.permission.option_for(options, "deny")).optionId == "ra")
    assert(acp.permission.is_bypass("bypassPermissions") and not acp.permission.is_bypass("default"))
end)

test("acp: mcp payloads", function()
    local function exepath(cmd)
        return cmd == "srv" and "/bin/srv" or ""
    end
    local entry = acp.mcp.server_payload("s", { command = "srv", env = { B = "2", A = 1 } }, nil, exepath)
    assert(entry and entry.command == "/bin/srv" and entry.env[1].name == "A" and entry.env[1].value == "1")
    local _, err = acp.mcp.server_payload("s", { command = "nope" }, nil, exepath)
    assert(err == "command not found: nope")
    _, err = acp.mcp.server_payload("h", { type = "http", url = "u" }, { http = false }, exepath)
    assert(err == "the agent doesn't support http MCP servers")
    local merged = acp.mcp.merge_servers({ { name = "a", command = "x" } }, { a = false })
    assert(merged.a == false)
    assert(not acp.mcp.is_server_enabled({
        enabled = function()
            return false
        end,
    }))
end)

test("acp: json-rpc framing and session messages", function()
    local lines, rest = acp.jsonrpc.take_lines('{"id":1}\r\n\n{"method":"x"}\n{"par')
    assert(#lines == 2 and lines[1] == '{"id":1}' and rest == '{"par')
    assert(acp.jsonrpc.decode("[1") == nil and acp.jsonrpc.decode("3") == nil)
    assert(acp.jsonrpc.kind({ id = 1, method = "m" }) == "request")
    assert(acp.jsonrpc.kind({ method = "m" }) == "notification" and acp.jsonrpc.kind({ id = 1 }) == "response")
    assert(acp.error_message({ message = "bad", data = { details = "why" } }) == "bad: why")
    local method, params =
        acp.session.set_option_request("s", { id = "model", name = "Model", legacy = "model", choices = {} }, "m")
    assert(method == "session/set_model" and params.modelId == "m")
    assert(acp.session.permission_result(nil).outcome.outcome == "cancelled")
    local opts = { { optionId = "y", kind = "allow_once" }, { optionId = "n", kind = "reject_once" } }
    assert(acp.session.permission_decision(opts, acp.session.permission_result("y")) == "allow")
    assert(acp.session.permission_decision(opts, acp.session.permission_result(nil)) == "deny")
    assert(
        acp.session.has_session_capability({ agentCapabilities = { sessionCapabilities = { close = {} } } }, "close")
    )
end)

test("acp: display terminal updates from _meta", function()
    assert(acp.terminal.display_update({}) == nil)
    local u = assert(acp.terminal.display_update({
        terminal_output_delta = { terminal_id = "t", data = "x" },
        terminal_exit = { terminal_id = "t", exit_code = 2 },
    }))
    assert(u.id == "t" and u.delta == "x" and u.output == nil and assert(u.exit).exitCode == 2)
end)

test("acp: client-hosted MCP server messages (MCP-over-ACP)", function()
    local server = acp.mcp_server
    assert(server.is_supported({ acp = true }) and server.is_supported({ acp = {} }))
    assert(not server.is_supported({}) and not server.is_supported({ acp = false }))
    assert(vim.deep_equal(server.server_entry("conduit", "id"), { type = "acp", name = "conduit", serverId = "id" }))
    local meta = { [server.META_VERSION] = server.PROTOCOL }
    assert(server.check_request({ _meta = meta }) == nil)
    assert(assert(server.check_request({})).code == server.INVALID_PARAMS)
    local old = assert(server.check_request({ _meta = { [server.META_VERSION] = "2025-06-18" } }))
    assert(old.code == server.UNSUPPORTED_VERSION and old.data.requested == "2025-06-18")
    local discover = server.discover_result({ name = "n", version = "1" })
    assert(discover.supportedVersions[1] == server.PROTOCOL and discover.capabilities.tools)
    local result = server.call_result("boom", true)
    assert(result.isError == true and result.content[1].text == "boom")
    assert(vim.deep_equal(server.message_result(nil, { code = 1 }), { error = { code = 1 } }))
    assert(server.message_result({ x = 1 }).result.x == 1)
end)

test("acp: v2 messages read as the v1 shapes conduit uses", function()
    local v2 = acp.v2
    local info = v2.agent_info({
        protocolVersion = 2,
        capabilities = { session = { prompt = { image = {} }, mcp = { http = {}, acp = {} }, title = {} } },
        authMethods = { { methodId = "login", name = "Log in", type = "agent" } },
    })
    local caps = info.agentCapabilities
    assert(caps.promptCapabilities.image and not caps.promptCapabilities.audio)
    assert(caps.mcpCapabilities.http and caps.mcpCapabilities.acp and not caps.mcpCapabilities.stdio)
    assert(caps.sessionCapabilities.close and caps.sessionCapabilities.title)
    assert(info.authMethods[1].id == "login")

    -- The first update for a tool call is its `tool_call`; diffs list their paths.
    local seen = {}
    local first = assert(v2.session_update({
        sessionUpdate = "tool_call_update",
        toolCallId = "t",
        name = "mcp__conduit__edit",
        content = { { type = "diff", changes = { { operation = "modify", path = "/p/a" } } } },
    }, seen))
    assert(first.sessionUpdate == "tool_call" and first.content[1].path == "/p/a", vim.inspect(first))
    assert(first._meta.claudeCode.toolName == "mcp__conduit__edit")
    local later = assert(v2.session_update({ sessionUpdate = "tool_call_update", toolCallId = "t" }, seen))
    assert(later.sessionUpdate == "tool_call_update")

    -- Terminals the agent runs become the display-terminal `_meta`.
    local term = assert(v2.session_update({
        sessionUpdate = "terminal_update",
        terminalId = "x",
        exitStatus = { exitCode = 1 },
    }, seen))
    local display = assert(acp.terminal.display_update(term._meta))
    assert(display.id == "x" and display.exit.exitCode == 1)
    local chunk =
        assert(v2.session_update({ sessionUpdate = "terminal_output_chunk", terminalId = "x", data = "hi" }, seen))
    assert(assert(acp.terminal.display_update(chunk._meta)).delta == "hi")
    assert(v2.session_update({ sessionUpdate = "agent_message", messageId = "m" }, seen) == nil)
    local options = assert(v2.session_update({
        sessionUpdate = "config_option_update",
        configOptions = { { configId = "model", name = "Model", type = "select", currentValue = "a", options = {} } },
    }, seen))
    assert(options.configOptions[1].id == "model")

    -- Permission requests name a subject.
    local perm = v2.permission_request({
        sessionId = "s",
        title = "Run ls",
        subject = { type = "command", command = "ls", cwd = "/p", toolCallId = "c" },
        options = {},
    })
    assert(
        perm.toolCall.toolCallId == "c" and perm.toolCall.rawInput.command == "ls" and perm.toolCall.title == "Run ls"
    )
    perm = v2.permission_request({
        sessionId = "s",
        title = "Edit",
        subject = { type = "tool_call", toolCall = { toolCallId = "t" } },
    })
    assert(perm.toolCall.toolCallId == "t" and perm.toolCall.title == "Edit" and perm.toolCall.sessionUpdate == nil)

    -- Turns end with idle; requests are renamed or completed.
    assert(v2.turn_result({ state = "idle", stopReason = "cancelled" }).stopReason == "cancelled")
    assert(select(2, v2.turn_result({ state = "idle", stopReason = "error", error = { message = "boom" } })) == "boom")
    assert(v2.request_params("session/set_config_option", { configId = "x", value = "y" }).type == "id")
    assert(v2.METHODS.authenticate == "auth/login")
end)
