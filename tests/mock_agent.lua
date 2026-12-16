-- A minimal ACP agent used by the test suite. Run with `nvim -l tests/mock_agent.lua`.
--
-- Prompts of the form `edit <path>` read the file's first line, ask for
-- permission (the request carries the tool call id and the proposed diff), then
-- upper-case the file. `run` and `run-argv` (also as inline requests starting
-- "run") ask permission for a multi-line command. `run tools` sends tool calls
-- with output, locations and diffs. Inline requests get the selection back
-- upper-cased in <replace>, or an answer for questions ("explain…" or ask
-- mode; "short…" gets a one-line answer). Prompts starting "follow:" get a follow-up answer. `title <text>`
-- names the session with a `session_info_update`. Echoed turns end with a
-- `usage_update` (4200 of 10000 tokens, 0.50 USD). `/review <args>` runs the
-- review command (see COMMANDS, advertised after every session/new, load,
-- resume and fork). Anything else is echoed back.
--
-- Edits on disk, like Claude and Codex make them (no fs/write_text_file):
-- `disk-edit <path>` replaces every line "old" with "new", `disk-create <path>`
-- writes a new file, `disk-delete <path>` removes one. Each sends a running tool
-- call, waits for a round trip, changes the file, then completes the call with its
-- diff. `disk-edit-fast <path>` changes the file before sending the tool call.
--
-- Pass `--legacy` to advertise `modes`/`models` instead of `configOptions`.
--
-- Threads: `--threads=load,list,resume,close,delete,fork,title` advertises those
-- session capabilities. Every session's history is recorded so session/load can
-- replay it. `--seed` starts with past sessions (see `seed()`); session/list
-- pages two at a time.
--
-- Images: `promptCapabilities.image` is advertised unless `--no-image` is
-- passed. Image blocks are echoed back as `image <name> <mimeType> <bytes>`.
--
-- MCP: `--mcp=http,sse` advertises those transports. Every session method echoes
-- the `mcpServers` it received in `_meta.mcpServers`.
--
-- Client-hosted MCP (`--acp-mcp`): advertises `mcpCapabilities.acp` and keeps
-- the `type = "acp"` server each session declares. `mcp-list` asks it for
-- `server/discover` and `tools/list` and says the tool names. `mcp-call <json>`
-- takes `{ tool, args, permission? }`: reports the tool call (named
-- `mcp__<server>__<tool>`, as Claude's adapter does), asks permission unless
-- `permission = false`, then sends `tools/call` through `mcp/message` and says
-- `result <isError> <text>`. Inline edit requests that offer the edit tool get
-- the selection upper-cased through it, then `<edited>` and a summary.
--
-- ACP v2 (`--v2`): answers a v2 `initialize` with v2 (`info`, `capabilities`),
-- reports tool calls as `tool_call_update`, permission requests with a
-- `subject`, diffs as `changes`, display terminals as `terminal_update` and
-- `terminal_output_chunk`, and config options by `configId`. `session/prompt`
-- answers with a message id at once and the turn ends with a `state_update` to
-- idle (`--v2-idle-first`: the idle comes before the answer). Without `--v2`,
-- a v2 `initialize` gets a v1 answer, and the client initializes again.
--
-- Terminals: `term <json>` takes `{ create = <terminal/create params>, steps = {...} }`,
-- creates the terminal, shows it in a tool call, then runs each step: "wait",
-- "output", "kill", "release", or "sleep:<ms>". Each result (or error) is said on
-- its own line as `<step> <json>`. `display` reports a command it "ran itself"
-- through the `_meta` display-terminal extension. `caps` says the client's
-- capabilities as JSON.
io.stdout:setvbuf("no")

local argv = _G.arg or {}
local legacy = vim.tbl_contains(argv, "--legacy")
local images = not vim.tbl_contains(argv, "--no-image")
local caps = {}
local mcp_caps = vim.empty_dict()
for _, a in ipairs(argv) do
    local list = a:match("^%-%-threads=(.+)$")
    for cap in (list or ""):gmatch("[^,]+") do
        caps[cap] = true
    end
    for transport in (a:match("^%-%-mcp=(.+)$") or ""):gmatch("[^,]+") do
        mcp_caps[transport] = true
    end
    if a == "--acp-mcp" then
        mcp_caps.acp = true
    end
end
-- The client-hosted MCP server each session declared, by session id.
local acp_servers = {}
local speaks_v2 = vim.tbl_contains(argv, "--v2")
local idle_first = vim.tbl_contains(argv, "--v2-idle-first")
-- The version `initialize` settled on.
local protocol = 1

---@class MockSession
---@field cwd string
---@field title? string
---@field updated_at string
---@field history table[] Recorded session updates, replayed by session/load
---@field closed? boolean

---@type table<string, MockSession>
local store = {}
local RECORDED = {
    user_message_chunk = true,
    agent_message_chunk = true,
    agent_thought_chunk = true,
    tool_call = true,
    tool_call_update = true,
    plan = true,
}
-- Current agent message id per session, attached to agent chunks.
local message_ids = {}
local turns = 0

local function now()
    return os.date("!%Y-%m-%dT%H:%M:%SZ")
end
local config = {
    model = { "fast", { "fast", "smart" } },
    effort = { "high", { "low", "high" } },
}

local function send(msg)
    msg.jsonrpc = "2.0"
    io.stdout:write(vim.json.encode(msg) .. "\n")
end

---A v1 update as a v2 agent sends it (one or more updates).
---@param u table
---@return table[]
local function as_v2(u)
    local out = {}
    u = vim.deepcopy(u)
    if u.sessionUpdate == "tool_call" then
        u.sessionUpdate = "tool_call_update"
    end
    if u.sessionUpdate == "plan" then
        return {}
    end
    if type(u.content) == "table" and u.sessionUpdate == "tool_call_update" then
        for i, item in ipairs(u.content) do
            if item.type == "diff" then
                local op = item.oldText == nil and "add" or "modify"
                u.content[i] = { type = "diff", changes = { { operation = op, path = item.path } } }
            end
        end
    end
    local meta = u._meta
    if type(meta) == "table" then
        local info = meta.terminal_info or meta.terminal_output_delta or meta.terminal_exit
        if info then
            local tid = info.terminal_id
            u._meta = nil
            if meta.terminal_info then
                u.content = { { type = "terminal", terminalId = tid } }
            end
            if meta.terminal_info or meta.terminal_exit then
                local exit = meta.terminal_exit
                table.insert(out, {
                    sessionUpdate = "terminal_update",
                    terminalId = tid,
                    exitStatus = exit and { exitCode = exit.exit_code } or nil,
                })
            end
            if meta.terminal_output_delta then
                local chunk = { sessionUpdate = "terminal_output_chunk", terminalId = tid }
                chunk.data = meta.terminal_output_delta.data
                table.insert(out, chunk)
            end
        end
        if u._meta and u._meta.claudeCode then
            -- v2 names the tool itself.
            u._meta = nil
        end
    end
    table.insert(out, 1, u)
    return out
end

local next_id = 0
local function request(method, params)
    if protocol == 2 and method == "session/request_permission" then
        local call = params.toolCall or {}
        params = {
            sessionId = params.sessionId,
            title = call.title or "Run a tool",
            subject = {
                type = "tool_call",
                toolCall = as_v2(vim.tbl_extend("force", call, { sessionUpdate = "tool_call" }))[1],
            },
            options = params.options,
        }
        params.subject.toolCall.sessionUpdate = nil
    end
    next_id = next_id + 1
    local id = next_id
    send({ id = id, method = method, params = params })
    for line in io.lines() do
        local msg = vim.json.decode(line)
        if msg.id == id and not msg.method then
            return msg.result, msg.error
        end
    end
    os.exit(0)
end

local function update(sid, u)
    local s = store[sid] --[[@as MockSession?]]
    if s and RECORDED[u.sessionUpdate] then
        table.insert(s.history, u)
    end
    for _, one in ipairs(protocol == 2 and as_v2(u) or { u }) do
        send({ method = "session/update", params = { sessionId = sid, update = one } })
    end
end

local function say(sid, text)
    update(sid, {
        sessionUpdate = "agent_message_chunk",
        messageId = message_ids[sid],
        content = { type = "text", text = text },
    })
end

local function text_chunk(kind, id, text)
    return { sessionUpdate = kind, messageId = id, content = { type = "text", text = text } }
end

local function seed()
    local cwd = vim.fn.getcwd()
    store["past-1"] = {
        cwd = cwd,
        title = "Old work",
        updated_at = "2026-01-03T10:00:00Z",
        history = {
            text_chunk("user_message_chunk", "u1", "hello past"),
            text_chunk("agent_message_chunk", "a1", "hi from the past"),
            { sessionUpdate = "tool_call", toolCallId = "old", title = "Read notes", status = "completed" },
            {
                sessionUpdate = "tool_call",
                toolCallId = "sh",
                title = "Run make\nand make test",
                status = "failed",
                content = { { type = "content", content = { type = "text", text = "make: *** no rule" } } },
            },
            text_chunk("user_message_chunk", "u2", "first part"),
            text_chunk("user_message_chunk", "u3", "second part"),
            text_chunk("agent_message_chunk", "a3", "both parts answered"),
        },
    }
    store["past-2"] = {
        cwd = cwd,
        title = "Older work",
        updated_at = "2026-01-02T10:00:00Z",
        history = {
            text_chunk("user_message_chunk", "u1", "older question"),
            {
                sessionUpdate = "user_message_chunk",
                messageId = "u1",
                content = { type = "image", mimeType = "image/png", data = "", uri = "file:///tmp/shot.png" },
            },
        },
    }
    store["past-3"] = { cwd = cwd, updated_at = "2026-01-01T10:00:00Z", history = {} }
    store["elsewhere"] = {
        cwd = "/somewhere/else",
        title = "Other project",
        updated_at = "2026-01-04T10:00:00Z",
        history = {},
    }
end
if vim.tbl_contains(argv, "--seed") then
    seed()
end

local handlers = {}

-- Slash commands, advertised just after a session is created or restored
-- (like real agents, which send them once the response is out).
local COMMANDS = {
    { name = "review", description = "Review the current changes", input = { hint = "optional focus" } },
    { name = "compact", description = "Summarize the conversation to save context" },
}

---Run after the current response is sent.
---@type fun()[]
local after = {}

---@param sid string
local function advertise(sid)
    table.insert(after, function()
        send({
            method = "session/update",
            params = {
                sessionId = sid,
                update = { sessionUpdate = "available_commands_update", availableCommands = COMMANDS },
            },
        })
    end)
end

local client_caps = {}

handlers.initialize = function(params)
    if speaks_v2 and params.protocolVersion >= 2 then
        protocol = 2
        client_caps = params.capabilities or {}
        local mcp = vim.empty_dict()
        for transport in pairs(mcp_caps) do
            mcp[transport] = vim.empty_dict()
        end
        return {
            protocolVersion = 2,
            info = { name = "mock", version = "2" },
            capabilities = {
                session = {
                    prompt = { embeddedContext = vim.empty_dict(), image = images and vim.empty_dict() or nil },
                    mcp = mcp,
                },
            },
            authMethods = {},
        }
    end
    protocol = 1
    client_caps = params.clientCapabilities or {}
    local session_caps = vim.empty_dict()
    for _, cap in ipairs({ "list", "resume", "close", "delete", "fork", "title" }) do
        if caps[cap] then
            session_caps[cap] = vim.empty_dict()
        end
    end
    return {
        protocolVersion = 1,
        agentCapabilities = {
            loadSession = caps.load == true,
            sessionCapabilities = session_caps,
            promptCapabilities = { embeddedContext = true, image = images },
            mcpCapabilities = mcp_caps,
        },
        authMethods = {},
    }
end

local function config_options()
    local out = {}
    local key = protocol == 2 and "configId" or "id"
    for _, id in ipairs({ "model", "effort" }) do
        local current, values = unpack(config[id])
        local options = vim.tbl_map(function(v)
            return { value = v, name = v:upper() }
        end, values)
        table.insert(out, {
            [key] = id,
            name = id,
            category = id == "effort" and "thought_level" or id,
            type = "select",
            currentValue = current,
            options = options,
        })
    end
    return out
end

local sessions = 0
handlers["session/new"] = function(params)
    sessions = sessions + 1
    local sid = sessions == 1 and "mock-session" or ("mock-session-" .. sessions)
    for _, server in ipairs(params.mcpServers or {}) do
        if server.type == "acp" then
            acp_servers[sid] = server
        end
    end
    store[sid] = { cwd = params.cwd, updated_at = now(), history = {} }
    if protocol == 2 then
        local commands = vim.tbl_map(function(c)
            return vim.tbl_extend("force", c, { type = "command" })
        end, COMMANDS)
        return { sessionId = sid, configOptions = config_options(), availableCommands = commands }
    end
    advertise(sid)
    if legacy then
        return {
            sessionId = sid,
            modes = {
                currentModeId = "ask",
                availableModes = { { id = "ask", name = "Ask" }, { id = "code", name = "Code" } },
            },
            models = {
                currentModelId = "m1",
                availableModels = { { modelId = "m1", name = "M1" }, { modelId = "m2", name = "M2" } },
            },
        }
    end
    return { sessionId = sid, configOptions = config_options() }
end

handlers["session/set_config_option"] = function(params)
    if protocol == 2 and params.type ~= "id" then
        return nil, { code = -32602, message = "set_config_option needs a type in v2" }
    end
    config[params.configId][1] = params.value
    return { configOptions = config_options() }
end

handlers["session/set_mode"] = function()
    return vim.empty_dict()
end

handlers["session/set_model"] = function()
    return vim.empty_dict()
end

local NOT_FOUND = { code = -32002, message = "Resource not found" }

local function need(cap)
    if not caps[cap] then
        return { code = -32601, message = "Method not found" }
    end
end

handlers["session/list"] = function(params)
    local err = need("list")
    if err then
        return nil, err
    end
    local all = {}
    for sid, s in pairs(store) do
        if not params.cwd or params.cwd == s.cwd then
            table.insert(all, { sessionId = sid, cwd = s.cwd, title = s.title, updatedAt = s.updated_at })
        end
    end
    table.sort(all, function(a, b)
        return a.updatedAt > b.updatedAt
    end)
    local first = tonumber(params.cursor or "1") --[[@as integer?]]
    if not first then
        return nil, { code = -32602, message = "Invalid cursor" }
    end
    local page = vim.list_slice(all, first, first + 1)
    return { sessions = page, nextCursor = first + 2 <= #all and tostring(first + 2) or nil }
end

handlers["session/load"] = function(params)
    local err = need("load")
    if err then
        return nil, err
    end
    local s = store[params.sessionId]
    if not s then
        return nil, NOT_FOUND
    end
    -- Replay without recording, then respond.
    for _, u in ipairs(s.history) do
        send({ method = "session/update", params = { sessionId = params.sessionId, update = u } })
    end
    s.closed = nil
    advertise(params.sessionId)
    return { configOptions = config_options() }
end

handlers["session/resume"] = function(params)
    local err = need("resume")
    if err then
        return nil, err
    end
    -- Sessions from an earlier process aren't in the store; resume them empty.
    store[params.sessionId] = store[params.sessionId] or { cwd = params.cwd, updated_at = now(), history = {} }
    store[params.sessionId].closed = nil
    advertise(params.sessionId)
    return { configOptions = config_options() }
end

handlers["session/close"] = function(params)
    local err = need("close")
    if err then
        return nil, err
    end
    local s = store[params.sessionId]
    if not s or s.closed then
        return nil, NOT_FOUND
    end
    s.closed = true
    return vim.empty_dict()
end

handlers["session/delete"] = function(params)
    local err = need("delete")
    if err then
        return nil, err
    end
    store[params.sessionId] = nil
    return vim.empty_dict()
end

local forks = 0
handlers["session/fork"] = function(params)
    local err = need("fork")
    if err then
        return nil, err
    end
    local s = store[params.sessionId]
    if not s then
        return nil, NOT_FOUND
    end
    forks = forks + 1
    local sid = "fork-" .. forks
    store[sid] = { cwd = params.cwd, updated_at = now(), history = vim.deepcopy(s.history) }
    advertise(sid)
    return { sessionId = sid, configOptions = config_options() }
end

handlers["session/set_title"] = function(params)
    local err = need("title")
    if err then
        return nil, err
    end
    local s = store[params.sessionId]
    if not s then
        return nil, NOT_FOUND
    end
    -- Normalize, to check the client shows the stored title.
    s.title = vim.trim(params.title)
    return { title = s.title }
end

---@param path string
---@return string?
local function read_file(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return text
end

---@param path string
---@param text string
local function write_file(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
end

---`disk-*` prompts: change a file directly, reporting it through tool calls only.
---@param sid string
---@param op string
---@param path string
local function disk_change(sid, op, path)
    local before = read_file(path)
    local changed ---@type string?
    if op == "disk-edit" or op == "disk-edit-fast" then
        local lines = vim.split(assert(before), "\n", { plain = true })
        for i, line in ipairs(lines) do
            if line == "old" then
                lines[i] = "new"
            end
        end
        changed = table.concat(lines, "\n")
    elseif op == "disk-create" then
        changed = "created\nby the agent\n"
    end
    local function change()
        if changed then
            write_file(path, changed)
        else
            os.remove(path)
        end
    end
    local id = "disk-" .. turns
    if op == "disk-edit-fast" then
        change()
    end
    update(sid, {
        sessionUpdate = "tool_call",
        toolCallId = id,
        title = (op == "disk-delete" and "Delete " or "Edit ") .. path,
        kind = op == "disk-delete" and "delete" or "edit",
        status = "pending",
        locations = { { path = path } },
    })
    if op ~= "disk-edit-fast" then
        -- The client has handled the tool call once it answers.
        request("fs/read_text_file", { sessionId = sid, path = vim.fn.getcwd() .. "/Makefile", limit = 1 })
        change()
    end
    local content = nil
    if changed then
        content = { { type = "diff", path = path, oldText = before or vim.NIL, newText = changed } }
    end
    update(sid, { sessionUpdate = "tool_call_update", toolCallId = id, status = "completed", content = content })
    say(sid, "done " .. op)
    return { stopReason = "end_turn" }
end

---An inner MCP request to the session's client-hosted server.
---@param sid string
---@param method string
---@param params table
---@param tool_call_id? string
---@return table? result, table? err
local function mcp_request(sid, method, params, tool_call_id)
    local server = acp_servers[sid]
    if not server then
        return nil, { message = "no client-hosted MCP server" }
    end
    params._meta = {
        ["io.modelcontextprotocol/protocolVersion"] = "2026-07-28",
        ["io.modelcontextprotocol/clientCapabilities"] = vim.empty_dict(),
    }
    local outer, err = request("mcp/message", {
        serverId = server.serverId,
        requestId = "r" .. next_id,
        method = method,
        params = params,
        sessionId = sid,
        toolCallId = tool_call_id,
    })
    if err then
        return nil, err
    end
    return outer.result, outer.error
end

local mcp_calls = 0

---`mcp-call`: one of the client's tools, the way Claude's adapter runs it.
---@param sid string
---@param spec { tool: string, args: table, permission?: boolean }
---@param quiet? boolean Don't say the result (inline edits say `<edited>` instead)
local function mcp_call(sid, spec, quiet)
    mcp_calls = mcp_calls + 1
    local id = "mcp-" .. mcp_calls
    local name = ("mcp__%s__%s"):format(acp_servers[sid] and acp_servers[sid].name or "?", spec.tool)
    update(sid, {
        sessionUpdate = "tool_call",
        toolCallId = id,
        name = name,
        title = name,
        kind = "other",
        status = "pending",
        rawInput = spec.args,
        _meta = { claudeCode = { toolName = name } },
    })
    if spec.permission ~= false then
        local perm = request("session/request_permission", {
            sessionId = sid,
            toolCall = { toolCallId = id, rawInput = spec.args, _meta = { claudeCode = { toolName = name } } },
            options = {
                { optionId = "allow", name = "Allow", kind = "allow_once" },
                { optionId = "reject", name = "Reject", kind = "reject_once" },
            },
        })
        if perm.outcome.optionId ~= "allow" then
            update(sid, { sessionUpdate = "tool_call_update", toolCallId = id, status = "failed" })
            if not quiet then
                say(sid, "refused")
            end
            return { stopReason = "end_turn" }
        end
    end
    local result, err = mcp_request(sid, "tools/call", { name = name, arguments = spec.args }, id)
    update(sid, { sessionUpdate = "tool_call_update", toolCallId = id, status = "completed" })
    if quiet then
        return { stopReason = "end_turn" }
    elseif err then
        say(sid, "error " .. vim.json.encode(err))
    else
        say(sid, ("result %s %s"):format(tostring(result.isError), result.content[1].text))
    end
    return { stopReason = "end_turn" }
end

---`run`: a multi-line command whose permission request carries the details
---itself (`run-argv` sends the command as a `bash -lc` argv). Replies with the
---chosen option.
---@param sid string
---@param as_argv boolean
local function run_command(sid, as_argv)
    local script = "echo one\necho two\necho three"
    local raw = { command = as_argv and { "/bin/bash", "-lc", script } or script }
    update(sid, { sessionUpdate = "tool_call", toolCallId = "r1", title = "echo one\necho two", kind = "execute" })
    local perm = request("session/request_permission", {
        sessionId = sid,
        toolCall = { toolCallId = "r1", rawInput = raw, locations = { { path = "/tmp/conduit-run" } } },
        options = {
            { optionId = "allow", name = "Allow", kind = "allow_once" },
            { optionId = "reject", name = "Reject", kind = "reject_once" },
        },
    })
    update(sid, { sessionUpdate = "tool_call_update", toolCallId = "r1", status = "completed" })
    say(sid, "chose " .. tostring(perm.outcome.optionId or perm.outcome.outcome))
    return { stopReason = "end_turn" }
end

---@param sid string
---@param spec { create: table, steps?: string[] }
local function run_terminal(sid, spec)
    local create = spec.create
    create.sessionId = sid
    local created, err = request("terminal/create", create)
    if err then
        say(sid, "\ncreate " .. vim.json.encode(err))
        return { stopReason = "end_turn" }
    end
    local tid = created.terminalId
    say(sid, "\ncreate " .. vim.json.encode(created))
    update(sid, {
        sessionUpdate = "tool_call",
        toolCallId = "term-call",
        title = create.command,
        kind = "execute",
        status = "in_progress",
        content = { { type = "terminal", terminalId = tid } },
    })
    for _, step in ipairs(spec.steps or {}) do
        local ms = step:match("^sleep:(%d+)$")
        if ms then
            vim.uv.sleep(tonumber(ms) --[[@as integer]])
        else
            local result, rerr = request("terminal/" .. (step == "wait" and "wait_for_exit" or step), {
                sessionId = sid,
                terminalId = tid,
            })
            say(sid, ("\n%s %s"):format(step, vim.json.encode(rerr or result)))
        end
    end
    update(sid, { sessionUpdate = "tool_call_update", toolCallId = "term-call", status = "completed" })
    return { stopReason = "end_turn" }
end

---A command the agent ran itself, shown through `_meta` (Claude's extension).
---@param sid string
local function display_terminal(sid)
    local info = { terminal_id = "disp-1" }
    update(sid, {
        sessionUpdate = "tool_call",
        toolCallId = "disp-1",
        title = "make test",
        kind = "execute",
        status = "in_progress",
        -- Only `_meta` names the terminal; later updates carry just their own keys.
        _meta = { terminal_info = info },
    })
    for _, data in ipairs({ "building\n", "\27[31mfailed\27[0m\n" }) do
        update(sid, {
            sessionUpdate = "tool_call_update",
            toolCallId = "disp-1",
            _meta = { terminal_output_delta = { terminal_id = "disp-1", data = data } },
        })
    end
    update(sid, {
        sessionUpdate = "tool_call_update",
        toolCallId = "disp-1",
        status = "failed",
        _meta = { terminal_exit = { terminal_id = "disp-1", exit_code = 2 } },
    })
    say(sid, "ran it")
    return { stopReason = "end_turn" }
end

handlers["session/prompt"] = function(params)
    local sid = params.sessionId
    local text = params.prompt[1].text
    turns = turns + 1
    message_ids[sid] = "a" .. turns
    local s = store[sid]
    if s then
        s.updated_at = now()
        table.insert(s.history, text_chunk("user_message_chunk", "u" .. turns, text))
    end
    update(sid, { sessionUpdate = "agent_thought_chunk", content = { type = "text", text = "pondering" } })

    local code = text:match("````[^\n]*\n(.-)\n````")
    local inline_request = text:match("Request: (.-)\n\nLines")
    if inline_request and inline_request:match("^run") then
        return run_command(sid, false)
    end
    local tool_file = text:match("The selected lines are in `(.-)`%.")
    if inline_request and code and tool_file and not inline_request:match("^explain") then
        -- With the client's edit tool: change the lines through it, then say so.
        mcp_call(sid, {
            tool = "edit",
            args = { file_path = tool_file, old_string = code, new_string = code:upper() },
        }, true)
        say(sid, "<edi")
        say(sid, "ted> upper-cased the lines")
        return { stopReason = "end_turn" }
    end
    if inline_request and code then
        if inline_request:match("^short") then
            say(sid, "It adds one.")
        elseif text:find("You are answering", 1, true) or inline_request:match("^explain") then
            say(sid, "This code **adds** things.\n\n```lua\n")
            say(sid, "return 42\n```\n")
        else
            -- Split the tag across chunks to exercise routing.
            say(sid, "<rep")
            say(sid, "lace>\n```lua\n" .. code:upper() .. "\n```\n</replace>")
        end
        return { stopReason = "end_turn" }
    end
    local title = text:match("^title (.+)$")
    if title then
        if s then
            s.title = title
        end
        update(sid, { sessionUpdate = "session_info_update", title = title })
        say(sid, "renamed")
        return { stopReason = "end_turn" }
    end
    local review = text:match("^/review%s*(.*)$")
    if review then
        local context = 0
        for i = 2, #params.prompt do
            if params.prompt[i].type == "text" then
                context = context + 1
            end
        end
        say(sid, ("ran review: %s (%d context)"):format(review, context))
        return { stopReason = "end_turn" }
    end
    if text == "run tools" then
        local cwd = s and s.cwd or vim.fn.getcwd()
        update(sid, {
            sessionUpdate = "tool_call",
            toolCallId = "run",
            title = "Run make",
            kind = "execute",
            status = "in_progress",
        })
        local out = {}
        for i = 1, 20 do
            out[i] = "out " .. i
        end
        -- Already fenced, with a nested fence inside, the way agents send output.
        out[2] = "````md"
        out[3] = "```"
        update(sid, {
            sessionUpdate = "tool_call_update",
            toolCallId = "run",
            status = "completed",
            content = {
                {
                    type = "content",
                    content = { type = "text", text = "`````console\n" .. table.concat(out, "\n") .. "\n`````" },
                },
            },
        })
        update(sid, {
            sessionUpdate = "tool_call",
            toolCallId = "read",
            title = "Read notes.md",
            kind = "read",
            status = "completed",
            locations = { { path = cwd .. "/notes.md", line = 3 } },
            content = { { type = "content", content = { type = "text", text = "secret body\nline two" } } },
        })
        update(sid, {
            sessionUpdate = "tool_call",
            toolCallId = "new",
            title = "Write new.lua",
            kind = "edit",
            status = "completed",
            content = { { type = "diff", path = cwd .. "/new.lua", newText = "print(1)\n" } },
        })
        local old, new = {}, {}
        for i = 1, 30 do
            old[i], new[i] = "a " .. i, "b " .. i
        end
        update(sid, {
            sessionUpdate = "tool_call",
            toolCallId = "big",
            title = "Edit big.txt",
            kind = "edit",
            status = "completed",
            content = {
                {
                    type = "diff",
                    path = cwd .. "/big.txt",
                    oldText = table.concat(old, "\n"),
                    newText = table.concat(new, "\n"),
                },
            },
        })
        say(sid, "tools done")
        return { stopReason = "end_turn" }
    end
    if text:match("^follow:") then
        say(sid, "Follow-up answer to: " .. text)
        return { stopReason = "end_turn" }
    end

    local term = text:match("^term (.+)$")
    if term then
        return run_terminal(sid, vim.json.decode(term))
    end
    if text == "display" then
        return display_terminal(sid)
    end
    local call = text:match("^mcp%-call (.+)$")
    if call then
        return mcp_call(sid, vim.json.decode(call))
    end
    if text == "mcp-list" then
        local discovered, derr = mcp_request(sid, "server/discover", {})
        local listed, lerr = mcp_request(sid, "tools/list", {})
        if derr or lerr then
            say(sid, "error " .. vim.json.encode(derr or lerr))
        else
            local names = vim.tbl_map(function(t)
                return t.name
            end, listed.tools)
            say(
                sid,
                ("%s %s: %s"):format(
                    discovered._meta["io.modelcontextprotocol/serverInfo"].name,
                    discovered.supportedVersions[1],
                    table.concat(names, ",")
                )
            )
        end
        return { stopReason = "end_turn" }
    end
    if text == "caps" then
        say(sid, "\ncaps " .. vim.json.encode(client_caps))
        return { stopReason = "end_turn" }
    end

    if text == "run" or text == "run-argv" then
        return run_command(sid, text == "run-argv")
    end

    local op, target = text:match("^(disk%-[%w-]+) (.+)$")
    if op then
        return disk_change(sid, op, target)
    end

    local path = text:match("^edit (.+)$")
    if not path then
        say(sid, "Hello ")
        say(sid, "from mock\nyou said: " .. text)
        for i = 2, #params.prompt do
            local b = params.prompt[i]
            local uri = b.uri or (b.resource and b.resource.uri)
            local name = uri and uri:match("[^/]+/?$")
            if b.type == "text" then
                -- Context blocks (e.g. the current file of a project request): their first line.
                say(sid, "\ntext " .. b.text:match("^[^\n]*"))
            elseif b.type == "image" then
                say(sid, ("\nimage %s %s %d"):format(name, b.mimeType, #vim.base64.decode(b.data)))
            else
                say(sid, ("\n%s %s %d"):format(b.type, name, b.resource and #b.resource.text or 0))
            end
        end
        -- Context use after the turn (ACP usage_update): 42% of a 10k window.
        update(
            sid,
            { sessionUpdate = "usage_update", used = 4200, size = 10000, cost = { amount = 0.5, currency = "USD" } }
        )
        return { stopReason = "end_turn" }
    end

    update(sid, {
        sessionUpdate = "plan",
        entries = { { content = "Read file", status = "in_progress", priority = "high" } },
    })
    update(sid, { sessionUpdate = "tool_call", toolCallId = "t1", title = "Edit " .. path, kind = "edit" })
    update(sid, { sessionUpdate = "tool_call_update", toolCallId = "t1", locations = { { path = path, line = 1 } } })
    local read = request("fs/read_text_file", { sessionId = sid, path = path, line = 1, limit = 1 })
    local full = request("fs/read_text_file", { sessionId = sid, path = path })
    -- The proposed edit travels with the permission request, as Claude's adapter does.
    local perm = request("session/request_permission", {
        sessionId = sid,
        toolCall = {
            toolCallId = "t1",
            content = { { type = "diff", path = path, oldText = full.content, newText = full.content:upper() } },
        },
        options = {
            { optionId = "allow", name = "Allow", kind = "allow_once" },
            { optionId = "reject", name = "Reject", kind = "reject_once" },
        },
    })
    if perm.outcome.optionId ~= "allow" then
        update(sid, { sessionUpdate = "tool_call_update", toolCallId = "t1", status = "failed" })
        return { stopReason = "end_turn" }
    end
    request("fs/write_text_file", { sessionId = sid, path = path, content = full.content:upper() })
    update(sid, { sessionUpdate = "tool_call_update", toolCallId = "t1", status = "completed" })
    update(sid, {
        sessionUpdate = "plan",
        entries = { { content = "Read file", status = "completed", priority = "high" } },
    })
    say(sid, "first line was: " .. read.content)
    return { stopReason = "end_turn" }
end

local OPENS_SESSION = {
    ["session/new"] = true,
    ["session/load"] = true,
    ["session/resume"] = true,
    ["session/fork"] = true,
}

for line in io.lines() do
    local msg = vim.json.decode(line)
    local handler = msg.method and handlers[msg.method]
    if msg.id ~= nil and handler and protocol == 2 and msg.method == "session/prompt" then
        -- v2: the prompt is answered at once; the turn ends with a state_update.
        local sid = msg.params.sessionId
        if not idle_first then
            send({ id = msg.id, result = { messageId = "m" .. msg.id } })
        end
        update(sid, { sessionUpdate = "state_update", state = "running" })
        local result = handler(msg.params)
        update(sid, { sessionUpdate = "state_update", state = "idle", stopReason = result.stopReason })
        if idle_first then
            send({ id = msg.id, result = { messageId = "m" .. msg.id } })
        end
    elseif msg.id ~= nil and handler then
        local result, err = handler(msg.params or {})
        if type(result) == "table" and OPENS_SESSION[msg.method] then
            rawset(
                result,
                "_meta",
                { mcpServers = msg.params.mcpServers or vim.NIL, sessionMeta = msg.params._meta or vim.NIL }
            )
        end
        if err then
            send({ id = msg.id, error = err })
        else
            send({ id = msg.id, result = result == nil and vim.empty_dict() or result })
        end
        local queued = after
        after = {}
        for _, fn in ipairs(queued) do
            fn()
        end
    elseif msg.id ~= nil and msg.method then
        send({ id = msg.id, error = { code = -32601, message = "Method not found" } })
    end
end
