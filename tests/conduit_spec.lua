local agents = require("conduit.agents")
local conduit = require("conduit")

conduit.setup({
    default_agent = "mock",
    agents = { mock = { cmd = vim.v.progpath, args = { "-l", "tests/mock_agent.lua" } } },
    log_level = vim.log.levels.OFF,
    sandbox = {
        -- Temp files are fair game; commands run unless a test says otherwise, and
        -- CI machines without an OS sandbox run them unisolated.
        roots = { vim.fn.fnamemodify(vim.fn.tempname(), ":h:h") },
        commands = { default = "allow" },
        isolation = { unavailable = "run" },
    },
    -- Tests start agents themselves (see "inline: preload ...").
    inline = { preload = false },
})
-- Keep the history out of the user's directories.
require("conduit.history").dir = vim.fn.tempname() .. "/history"

---A session handler for tests that talk to the agent directly (what the chat
---used to be): collects the agent's text, tool calls, terminals and decisions.
---@class conduit.test.Session: conduit.SessionHandler
---@field agent conduit.Agent
---@field session_id? string
---@field text string
---@field tools table<string, table>
---@field terminals conduit.Terminal[]
---@field decisions table<string, conduit.Decision|string>
---@field cwd string
---@field history { role: string, text: string }[]
---@field exited? integer
---@field err? string
local Session = {}
Session.__index = Session

function Session:on_update(u)
    if u.sessionUpdate == "agent_message_chunk" and u.content and u.content.type == "text" then
        self.text = self.text .. u.content.text
    elseif (u.sessionUpdate == "tool_call" or u.sessionUpdate == "tool_call_update") and u.toolCallId then
        self.tools[u.toolCallId] = vim.tbl_extend("force", self.tools[u.toolCallId] or {}, u)
    end
end

function Session:request_permission(params, respond, reason)
    local permission = require("conduit.ui.permission")
    local call = params.toolCall or {}
    permission.ask(
        self.agent.name,
        permission.merge_tool_call(self.tools[call.toolCallId], call),
        params,
        respond,
        reason
    )
end

function Session:on_agent_exit(code)
    self.exited = code
end

function Session:on_terminal(term)
    table.insert(self.terminals, term)
end

function Session:on_decision(id, decision)
    self.decisions[id] = decision
end

---@param name? string Agent
---@return conduit.test.Session
local function session(name)
    return setmetatable({
        agent = assert(agents.get_or_create(name)),
        text = "",
        tools = {},
        terminals = {},
        decisions = {},
        history = {},
        cwd = vim.fn.getcwd(),
    }, Session)
end

---Send `text` (with its @ mentions) as a turn, starting the session if needed.
---@param s conduit.test.Session
---@param text string
local function send(s, text)
    local done = false
    local function prompt()
        table.insert(s.history, { role = "user", text = text })
        local blocks = require("conduit.mentions").prompt_blocks(text, s.agent)
        s.agent:send_prompt(assert(s.session_id), blocks, function(err)
            s.err, done = err, true
        end)
    end
    if s.session_id then
        prompt()
    else
        s.agent:start(function(err)
            assert(not err, err)
            s.agent:new_session(s.cwd, s, function(serr, sid)
                assert(not serr, serr)
                s.session_id = sid
                prompt()
            end)
        end)
    end
    wait_for(function()
        return done
    end, "turn to finish")
end

---Text of a float's title or footer chunks.
---@param win integer
---@param key "title"|"footer"
---@return string
local function chunks_text(win, key)
    local cfg = vim.api.nvim_win_get_config(win) --[[@as table]]
    return table.concat(vim.tbl_map(function(c)
        return c[1]
    end, cfg[key] or {}))
end

---The prompt's header row (its winbar), as shown.
---@param win integer
---@return string
local function header_text(win)
    local bar = vim.wo[win].winbar
    if bar == "" then
        return ""
    end
    return vim.api.nvim_eval_statusline(bar, { winid = win, use_winbar = true }).str
end

local function fixture()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/sub", "p")
    vim.fn.writefile({ "alpha" }, root .. "/a.lua")
    vim.fn.writefile({ "bravo" }, root .. "/sub/b.lua")
    return root
end

-- A valid 1x1 PNG.
local PNG = vim.base64.decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
)

---@param path string
---@param bytes string
local function write_bytes(path, bytes)
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
end

---Image fixtures: shot.png, photo.jpg (JPEG signature only) and fake.png (text).
local function image_fixture()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    write_bytes(root .. "/shot.png", PNG)
    write_bytes(root .. "/photo.jpg", "\255\216\255\224\0\16JFIF\0rest")
    vim.fn.writefile({ "not really a png" }, root .. "/fake.png")
    return root
end

---Run `fn` with vim.notify captured; returns the messages.
---@param fn fun()
---@return string[]
local function capture_notify(fn)
    local orig = vim.notify
    local msgs = {} ---@type string[]
    vim.notify = function(msg)
        table.insert(msgs, msg)
    end
    local ok, err = pcall(fn)
    vim.notify = orig
    assert(ok, err)
    return msgs
end

local function prompt_caps(caps)
    return { info = { agentCapabilities = { promptCapabilities = caps } } }
end

local function inline_buf()
    vim.cmd.enew()
    vim.bo.filetype = "lua"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "keep", "local a = 1", "local b = 2", "keep" })
    return vim.api.nvim_get_current_buf()
end

local function wait_turn(job)
    wait_for(function()
        return not job.busy and job.session_id ~= nil or job.cleaned
    end, "inline turn")
end

---@param buf integer
---@param lhs string
local function press(buf, lhs)
    vim.api.nvim_buf_call(buf, function()
        vim.fn.maparg(lhs, "n", false, true).callback()
    end)
end

---Run a normal-mode mapping of the current buffer in the current window (unlike
---`press`, focus changes the mapping makes stick).
---@param lhs string
local function press_here(lhs)
    vim.fn.maparg(lhs, "n", false, true).callback()
end

---Stub vim.ui.select with `choose` (returns the item to pick, or nil) while `fn` runs.
---@param choose fun(items: any[], opts: table): any
---@param fn fun()
---@return string[] prompts
local function with_select(choose, fn)
    local orig = vim.ui.select
    local prompts = {} ---@type string[]
    vim.ui.select = function(items, opts, cb)
        table.insert(prompts, opts.prompt or "")
        cb(choose(items, opts))
    end
    local ok, err = pcall(fn)
    vim.ui.select = orig
    assert(ok, err)
    return prompts
end

---The sidebar's buffer text.
---@return string
local function sidebar_text()
    local sidebar = require("conduit.ui.sidebar")
    local buf = assert(sidebar.buf, "no sidebar buffer")
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function reset_sidebar()
    require("conduit.ui.sidebar").reset()
    if #vim.api.nvim_tabpage_list_wins(0) > 1 then
        vim.cmd("only")
    end
end

---A handler for sessions a test opens directly.
---@type conduit.SessionHandler
local null_handler = {
    on_update = function() end,
    request_permission = function(_, _, respond)
        respond(nil, { outcome = { outcome = "cancelled" } })
    end,
    on_agent_exit = function() end,
}

---Collect log warnings while `fn` runs.
---@param fn fun()
---@return string[]
local function warnings(fn)
    local log = require("conduit.log")
    local orig, out = log.warn, {}
    log.warn = function(msg)
        table.insert(out, msg)
    end
    local ok, err = pcall(fn)
    log.warn = orig
    assert(ok, err)
    return out
end

local ALL_CAPS = "--threads=load,list,resume,close,delete,fork,title"

---Register a mock agent with extra arguments under a new name and start it.
---@param name string
---@param ... string Extra mock arguments
---@return conduit.Agent agent
local function extra_agent(name, ...)
    local config = require("conduit.config").options
    config.agents[name] = { cmd = vim.v.progpath, args = { "-l", "tests/mock_agent.lua", ... } }
    local agent = assert(agents.get_or_create(name))
    local started
    agent:start(function(err)
        assert(not err, err)
        started = true
    end)
    wait_for(function()
        return started
    end, name .. " to start")
    return agent
end

---@param name string
local function drop_agent(name)
    local agent = agents.all[name] ---@type conduit.Agent?
    if agent then
        agent:stop()
        agents.all[name] = nil
    end
    require("conduit.config").options.agents[name] = nil
end

---@param list conduit.Command[]
---@return string[]
local function names(list)
    return vim.tbl_map(function(c)
        return c.name
    end, list)
end

---Results the mock said for each terminal step (`<step> <json>` lines), in order.
---@param s conduit.test.Session
---@return { step: string, value: table }[]
local function term_results(s)
    local out = {}
    for _, line in ipairs(vim.split(s.text, "\n", { plain = true })) do
        local step, json = line:match("^(%a+) ({.*})$")
        if step and json then
            table.insert(out, { step = step, value = vim.json.decode(json, { luanil = { object = true } }) })
        end
    end
    return out
end

---Run a `term` prompt in a new session.
---@param create table terminal/create params
---@param steps string[]
---@return conduit.test.Session, table<string, table> results Last result per step
local function run_term(create, steps)
    local s = session()
    send(s, "term " .. vim.json.encode({ create = create, steps = steps }))
    local by_step = {}
    for _, r in ipairs(term_results(s)) do
        by_step[r.step] = r.value
    end
    return s, by_step
end

-- Change helpers ------------------------------------------------------------

local changes = require("conduit.changes")

---A temp file with `lines`, its canonical path.
---@param lines string[]
---@return string
local function temp_file(lines)
    local path = vim.fn.tempname()
    vim.fn.writefile(lines, path)
    return require("conduit.fs").canonical_path(path)
end

local function changes_cleanup()
    changes.reset()
    reset_sidebar()
    vim.cmd("silent! %bwipeout!")
end

local function history_entries()
    return require("conduit.history").load()
end

local function clear_history()
    vim.fn.delete(require("conduit.history").file_path())
end

test("rpc: initialize handshake", function()
    local agent = require("conduit.agent").new("mock", require("conduit.config").options.agents.mock)
    local done, err
    agent:start(function(e)
        done, err = true, e
    end)
    wait_for(function()
        return done
    end, "initialize")
    assert(not err, err)
    assert(assert(agent.info).protocolVersion == 1)
    agent:stop()
end)

test("permission: describe handles each rawInput shape and fallbacks", function()
    local describe = require("conduit.ui.permission").describe_tool_call
    local info = describe({ kind = "execute", rawInput = { command = { "git", "status", "--short" } } })
    assert(info.title == "run a command", info.title)
    assert(vim.deep_equal(info.command, { "git status --short" }), vim.inspect(info.command))
    assert(vim.deep_equal(describe({ rawInput = { command = { "zsh", "-c", "a\nb\n" } } }).command, { "a", "b" }))

    local read = describe({ title = "  Read\nmore", kind = "read", rawInput = { file_path = "/x" } })
    assert(read.title == "Read" and read.command == nil, vim.inspect(read))
    local empty = describe({ rawInput = vim.NIL, title = vim.NIL })
    assert(empty.title == "run a tool" and empty.kind == nil and #empty.paths == 0, vim.inspect(empty))

    local cwd_file = vim.fn.getcwd() .. "/lua/conduit/init.lua"
    local located = describe({
        locations = { { path = cwd_file, line = 3 }, { path = cwd_file, line = 3 }, { path = "/abs/x" } },
        content = { { type = "diff", path = "/ignored" } },
    })
    assert(vim.deep_equal(located.paths, { "lua/conduit/init.lua:3", "/abs/x" }), vim.inspect(located.paths))
    local edit = describe({ kind = "edit", content = { { type = "content" }, { type = "diff", path = "/d.lua" } } })
    assert(edit.title == "edit a file" and vim.deep_equal(edit.paths, { "/d.lua" }), vim.inspect(edit))
end)

test("fs: reads prefer unsaved buffer contents", function()
    local path = vim.fn.tempname()
    vim.fn.writefile({ "on disk" }, path)
    vim.cmd.edit(path)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "in buffer" })
    local fs = require("conduit.fs")
    assert(assert(fs.read_text_file({ path = path })).content == "in buffer\n")

    fs.write_text_file({ path = path, content = "written\n" })
    assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "written")
    assert(not vim.bo.modified)
    assert(vim.fn.readfile(path)[1] == "written")
    vim.cmd("bwipeout!")
end)

test("agent: missing executable reports an error", function()
    local agent = require("conduit.agent").new("nope", { cmd = "conduit-does-not-exist" })
    local err ---@type string?
    agent:start(function(e)
        err = e
    end)
    assert(err and err:find("executable not found"), err)
end)

test("inline: extracts the outermost fenced block", function()
    local extract = require("conduit.inline").extract_replacement
    assert(extract("sure:\n```lua\nlocal x = 1\n```\n") == "local x = 1")
    assert(extract("````md\n```lua\nx\n```\n````") == "```lua\nx\n```")
    assert(extract("  bare  ") == "bare")
end)

test("inline: rewrites the selected lines", function()
    vim.cmd.enew()
    vim.bo.filetype = "lua"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "keep", "local a = 1", "local b = 2", "keep" })
    conduit.inline(2, 3, "uppercase it")
    local inline = require("conduit.inline")
    wait_for(function()
        return next(inline.jobs) == nil
    end, "inline edit")
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert(vim.deep_equal(lines, { "keep", "LOCAL A = 1", "LOCAL B = 2", "keep" }), vim.inspect(lines))
    assert(#vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace("conduit.inline"), 0, -1, {}) == 0)
    -- The new lines flash briefly, without a window.
    local flash = vim.api.nvim_buf_get_extmarks(
        0,
        vim.api.nvim_create_namespace("conduit.inline.flash"),
        0,
        -1,
        { details = true }
    )
    local mark = assert(#flash == 1 and flash[1][2] == 1 and flash[1][4], vim.inspect(flash))
    assert(mark.end_row == 2 and mark.line_hl_group == "ConduitInlineAdded", vim.inspect(mark))
    vim.cmd("bwipeout!")
end)

test("mentions: parses existing files and directories only", function()
    local root = fixture()
    local mentions = require("conduit.mentions")
    local found = mentions.parse_mentions("see @a.lua, and @sub/ but not me@example.com or @missing.lua", root)
    assert(#found == 2, vim.inspect(found))
    assert(found[1].rel == "a.lua" and not found[1].dir)
    assert(found[2].rel == "sub" and found[2].dir)
end)

test("mentions: embeds content when supported, links otherwise", function()
    local root = fixture()
    local mentions = require("conduit.mentions")
    local embed = { info = { agentCapabilities = { promptCapabilities = { embeddedContext = true } } } }
    local blocks = mentions.prompt_blocks("@a.lua @sub", embed, { root = root })
    assert(#blocks == 3)
    assert(blocks[2].type == "resource" and blocks[2].resource.text == "alpha\n", vim.inspect(blocks[2]))
    assert(blocks[3].resource.text:find("b.lua", 1, true), blocks[3].resource.text)
    local links = mentions.prompt_blocks("@a.lua", { info = {} }, { root = root })
    local link = assert(links[2])
    assert(link.type == "resource_link" and link.name == "a.lua")
    assert(link.uri == require("conduit.fs").uri_from_fname(root .. "/a.lua"))
end)

test("mentions: images become image blocks when the agent accepts them", function()
    local root = image_fixture()
    local mentions = require("conduit.mentions")
    local blocks = {} ---@type table[]
    local msgs = capture_notify(function()
        -- No embeddedContext: images don't depend on it.
        blocks = mentions.prompt_blocks("look @shot.png and @photo.jpg", prompt_caps({ image = true }), { root = root })
    end)
    assert(#msgs == 0, vim.inspect(msgs))
    assert(#blocks == 3, vim.inspect(blocks))
    local png = blocks[2]
    assert(png.type == "image" and png.mimeType == "image/png", vim.inspect(png))
    assert(vim.base64.decode(png.data) == PNG)
    assert(png.uri == require("conduit.fs").uri_from_fname(root .. "/shot.png"))
    assert(blocks[3].type == "image" and blocks[3].mimeType == "image/jpeg", vim.inspect(blocks[3]))
end)

test("mentions: images are links with a warning when not accepted or too large", function()
    local root = image_fixture()
    local mentions = require("conduit.mentions")
    local blocks = {} ---@type table[]
    local msgs = capture_notify(function()
        blocks = mentions.prompt_blocks("@shot.png", prompt_caps({ embeddedContext = true }), { root = root })
    end)
    local link = assert(blocks[2])
    assert(link.type == "resource_link" and link.name == "shot.png" and link.mimeType == "image/png")
    assert(#msgs == 1 and msgs[1]:find("doesn't accept images", 1, true), vim.inspect(msgs))

    local max = mentions.max_image_bytes
    mentions.max_image_bytes = 10
    msgs = capture_notify(function()
        blocks = mentions.prompt_blocks("@shot.png", prompt_caps({ image = true }), { root = root })
    end)
    mentions.max_image_bytes = max
    assert(assert(blocks[2]).type == "resource_link", vim.inspect(blocks[2]))
    assert(#msgs == 1 and msgs[1]:find("larger than", 1, true), vim.inspect(msgs))
end)

test("mentions: images are detected by content, not extension", function()
    local root = image_fixture()
    local mentions = require("conduit.mentions")
    local blocks =
        mentions.prompt_blocks("@fake.png", prompt_caps({ image = true, embeddedContext = true }), { root = root })
    local b = assert(blocks[2])
    assert(b.type == "resource" and b.resource.text == "not really a png\n", vim.inspect(b))
    assert(mentions.image_mime(root .. "/fake.png") == nil)
end)

test("mentions: completion marks image files", function()
    local root = image_fixture()
    local completion = require("conduit.mentions.completion")
    completion.clear_path_cache()
    local items = completion.completion_items("shot", root)
    completion.clear_path_cache()
    local item = assert(items[1])
    assert(item.word == "shot.png" and item.detail == "image", vim.inspect(item))
end)

test("mentions: fuzzy candidates include files and directories", function()
    local root = fixture()
    local completion = require("conduit.mentions.completion")
    local words = function(query)
        return vim.tbl_map(function(i)
            return i.word
        end, completion.completion_items(query, root))
    end
    assert(vim.tbl_contains(words("sbb"), "sub/b.lua"), vim.inspect(words("sbb")))
    assert(vim.tbl_contains(words(""), "sub/"))
    assert(vim.tbl_contains(words(""), "diagnostics"), "specials are offered")
    local ranked = words("su")
    assert(ranked[1] == "sub/", "path-prefix directories rank first: " .. vim.inspect(ranked))
end)

---Run `fn` with `completion.files` changed, then restore it and forget the lists.
---@param changes table
---@param fn fun(files: table)
local function with_file_source(changes, fn)
    local cfg = require("conduit.config").options.completion
    local saved = cfg.files
    cfg.files = vim.tbl_extend("force", vim.deepcopy(saved), changes)
    local files = require("conduit.mentions.files")
    files.clear()
    local ok, err = pcall(fn, files)
    cfg.files = saved
    files.clear()
    assert(ok, err)
end

test("mentions: the @ file list comes from a command, run in the root", function()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    with_file_source(
        { source = { "sh", "-c", "printf './a.lua\\nsub/b.lua\\nsub/b.lua\\n'; pwd > where" } },
        function(files)
            local list, dirs = files.get(root)
            assert(vim.deep_equal(list, { "a.lua", "sub/b.lua" }), vim.inspect(list))
            assert(vim.deep_equal(dirs, { "sub/" }), vim.inspect(dirs))
            assert(vim.fn.resolve(vim.fn.readfile(root .. "/where")[1]) == vim.fn.resolve(root))
            local words = vim.tbl_map(function(i)
                return i.word
            end, require("conduit.mentions.completion").completion_items("sbb", root))
            assert(vim.tbl_contains(words, "sub/b.lua"), vim.inspect(words))
        end
    )
    with_file_source({ source = { "sh", "-c", "printf 'a\\nb\\nc\\n'" }, max = 2 }, function(files)
        assert(#files.get(root) == 2, "at most `max`")
    end)
end)

test("mentions: the @ file list comes from a function, cached per root", function()
    local calls = {} ---@type string[]
    local source = function(root)
        calls[#calls + 1] = root
        return { root .. "/" .. vim.fs.basename(root) .. ".lua", "rel.lua" }
    end
    local one, two = vim.fn.tempname(), vim.fn.tempname()
    with_file_source({ source = source }, function(files)
        assert(vim.deep_equal(files.get(one), { vim.fs.basename(one) .. ".lua", "rel.lua" }))
        assert(files.get(two)[1] == vim.fs.basename(two) .. ".lua", "each root has its own list")
        files.get(one)
        assert(#calls == 2, "a fresh list is reused: " .. vim.inspect(calls))
    end)
    calls = {}
    with_file_source({ source = source, cache = 0 }, function(files)
        files.get(one)
        files.get(one)
        assert(#calls == 2, "cache = 0 lists every time")
    end)
end)

test("mentions: a failing or slow @ file source falls back to the walk", function()
    local root = fixture()
    local options = require("conduit.config").options
    local level = options.log_level
    options.log_level = vim.log.levels.WARN
    local notify = vim.notify
    local warnings = {} ---@type string[]
    vim.notify = function(msg)
        warnings[#warnings + 1] = msg
    end
    local ok, err = pcall(function()
        with_file_source({
            source = function()
                error("boom")
            end,
        }, function(files)
            assert(vim.tbl_contains(files.get(root), "sub/b.lua"))
        end)
        with_file_source({
            source = function()
                return "not a list"
            end,
        }, function(files)
            assert(vim.tbl_contains(files.get(root), "a.lua"))
        end)
        with_file_source({ source = { "sleep", "5" }, timeout = 100 }, function(files)
            local start = vim.uv.now()
            local list = files.get(root)
            assert(vim.uv.now() - start < 1000, "waited for the slow command")
            assert(vim.tbl_contains(list, "a.lua"), vim.inspect(list))
        end)
        with_file_source({ source = { "conduit-no-such-command" } }, function(files)
            assert(vim.tbl_contains(files.get(root), "a.lua"))
        end)
    end)
    vim.notify = notify
    options.log_level = level
    assert(ok, err)
    local all = table.concat(warnings, "\n")
    assert(all:find("boom", 1, true) and all:find("100 ms", 1, true) and all:find("isn't on PATH", 1, true), all)
end)

test("mentions: opening a prompt starts listing files", function()
    local calls = 0
    with_file_source({
        source = function()
            calls = calls + 1
            return { "x.lua" }
        end,
    }, function()
        local _, win = require("conduit.ui.prompt").open({ on_submit = function() end })
        vim.cmd.stopinsert()
        vim.api.nvim_win_close(win, true)
        assert(calls == 1, "listed when the prompt opened")
    end)
end)

test("prompt: floating input submits its text and closes", function()
    local got
    local buf, win = require("conduit.ui.prompt").open({
        on_submit = function(text)
            got = text
        end,
    })
    vim.cmd.stopinsert()
    assert(vim.bo[buf].filetype == "conduit_input" and vim.b[buf].completion == false)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "make it @a.lua", "" })
    vim.api.nvim_buf_call(buf, function()
        vim.fn.maparg("<CR>", "n", false, true).callback()
    end)
    wait_for(function()
        return got ~= nil
    end, "submit")
    assert(got == "make it @a.lua", got)
    assert(not vim.api.nvim_win_is_valid(win))
end)

---A prompt with `line` in it, its chips drawn. In normal mode, like a prompt the user left insert mode in.
---@param line string
---@return integer buf, integer win, fun(): string? submitted
local function chip_prompt(line)
    local got ---@type string?
    local buf, win = require("conduit.ui.prompt").open({
        on_submit = function(text)
            got = text
        end,
    })
    vim.cmd.stopinsert()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
    require("conduit.ui.chips").refresh(buf)
    return buf, win, function()
        return got
    end
end

---Chips' text in `buf`, in order.
---@param buf integer
---@return string[]
local function chip_texts(buf)
    return vim.tbl_map(function(c)
        return c.text
    end, require("conduit.ui.chips").chips(buf))
end

test("chips: mentions show as chips over their text, and the full text is sent", function()
    local line = "whats @lua/conduit/rpc.lua and @lua/conduit/, @nope @diagnostics."
    local buf, win, submitted = chip_prompt(line)
    assert(vim.wo[win].conceallevel == 2 and vim.wo[win].concealcursor == "nvic")
    local drawn = require("conduit.ui.chips").chips(buf)
    assert(#drawn == 3, vim.inspect(drawn))
    -- The chip covers the whole mention, and only the name shows.
    assert(line:sub(drawn[1].start + 1, drawn[1].finish) == "@lua/conduit/rpc.lua", vim.inspect(drawn[1]))
    assert(drawn[1].text == " rpc.lua ", drawn[1].text)
    assert(drawn[2].text == " conduit/ ", drawn[2].text)
    assert(drawn[3].text:find("diagnostics · %d+"), drawn[3].text)
    -- Missing files stay plain text.
    assert(not drawn[2].text:find("nope"))

    vim.api.nvim_buf_call(buf, function()
        vim.fn.maparg("<CR>", "n", false, true).callback()
    end)
    wait_for(function()
        return submitted() ~= nil
    end, "submit")
    assert(submitted() == line, submitted())
    assert(not vim.api.nvim_win_is_valid(win))
end)

test("chips: names that clash show their parent directory", function()
    local buf, win = chip_prompt("@lua/conduit/mentions/init.lua @lua/conduit/input/init.lua")
    local texts = chip_texts(buf)
    assert(vim.deep_equal(texts, { " mentions/init.lua ", " input/init.lua " }), vim.inspect(texts))
    vim.api.nvim_win_close(win, true)
end)

test("chips: a mention being typed stays text until the cursor leaves it", function()
    local buf, win = chip_prompt("")
    local function typed(line, col)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
        vim.api.nvim_win_set_cursor(win, { 1, col })
        -- Only the chips' handler: the native popup's needs insert mode.
        vim.api.nvim_exec_autocmds("TextChangedI", { group = "conduit.chips." .. buf, buffer = buf })
    end
    -- Text after it, so a normal-mode cursor can sit right after the mention.
    typed("see @lua/conduit/rpc.lua\tmore", #"see @lua/conduit/rpc.lua")
    assert(#chip_texts(buf) == 0, "still being typed")
    vim.api.nvim_win_set_cursor(win, { 1, #"see @lua/conduit/rpc.lua\tmo" })
    vim.api.nvim_exec_autocmds("CursorMovedI", { group = "conduit.chips." .. buf, buffer = buf })
    assert(#chip_texts(buf) == 1, "the cursor moved on")
    -- A chip stays one when text is deleted up to it (backspacing the space after it).
    typed("see @lua/conduit/rpc.lua", #"see @lua/conduit/rpc.lua")
    assert(#chip_texts(buf) == 1, "already a chip")
    vim.api.nvim_win_close(win, true)
end)

test("chips: the cursor skips a chip's hidden text, and <BS> deletes it whole", function()
    local line = "see @lua/conduit/rpc.lua now"
    local buf, win = chip_prompt(line)
    local start, finish = 4, #"see @lua/conduit/rpc.lua"
    local function move(col)
        vim.api.nvim_win_set_cursor(win, { 1, col })
        vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
        return vim.api.nvim_win_get_cursor(win)[2]
    end
    move(start)
    assert(move(start + 1) == finish, "moving right lands after the chip")
    assert(move(finish - 1) == start, "moving left lands on its start")

    vim.api.nvim_win_set_cursor(win, { 1, finish })
    vim.api.nvim_buf_call(buf, function()
        vim.fn.maparg("<BS>", "i", false, true).callback()
    end)
    local now = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    assert(now == "see  now", now)
    assert(vim.api.nvim_win_get_cursor(win)[2] == start)
    vim.api.nvim_win_close(win, true)
end)

test("chips: specials show a summary, and look empty when they'd send nothing", function()
    vim.fn.setqflist({ { filename = "a.lua", lnum = 1, text = "x" }, { filename = "b.lua", lnum = 2, text = "y" } })
    local scratch = vim.api.nvim_create_buf(false, true)
    local last = vim.g.conduit_last_buf
    vim.g.conduit_last_buf = scratch
    local buf, win = chip_prompt("@quickfix @selection @diff")
    local texts = chip_texts(buf)
    assert(vim.deep_equal(texts, { " quickfix · 2 ", " selection ", " diff " }), vim.inspect(texts))
    local marks = vim.api.nvim_buf_get_extmarks(buf, require("conduit.ui.chips").ns, 0, -1, { details = true })
    local quickfix = assert(assert(marks[1][4]).virt_text)
    assert(quickfix[1][2] == "ConduitMentionChipSpecialTint", vim.inspect(quickfix))
    -- No selection in the last buffer: the chip says nothing will be sent.
    local selection = assert(assert(marks[2][4]).virt_text)
    assert(selection[1][2] == "ConduitMentionChipEmptyTint", vim.inspect(selection))
    vim.api.nvim_win_close(win, true)
    vim.g.conduit_last_buf = last
    vim.api.nvim_buf_delete(scratch, { force = true })
    vim.fn.setqflist({})
end)

test("chips: icons come from the user's icon plugin, or a function", function()
    local icons = require("conduit.ui.icons")
    local ui = require("conduit.config").options.ui
    vim.api.nvim_set_hl(0, "DevIconLua", { fg = 0x51a0cf })
    package.loaded["nvim-web-devicons"] = {
        get_icon = function(name)
            return name:match("%.lua$") and "L" or "F", "DevIconLua"
        end,
    }
    icons.clear_cache()
    assert(icons.describe() == "nvim-web-devicons")
    local buf, win = chip_prompt("@lua/conduit/rpc.lua @lua/ @diff")
    local texts = chip_texts(buf)
    -- devicons has no directory or special icons: conduit's Nerd Font glyphs fill in.
    assert(texts[1] == " L rpc.lua ", texts[1])
    assert(texts[2] == " " .. require("conduit.ui.hl").glyph("mention_dir", "nerd") .. " lua/ ", texts[2])
    local mark = vim.api.nvim_buf_get_extmarks(buf, require("conduit.ui.chips").ns, 0, -1, { details = true })[1]
    local chunks = assert(assert(mark[4]).virt_text)
    local icon_hl = chunks[1][2]
    local attrs = vim.api.nvim_get_hl(0, { name = icon_hl })
    local chip = vim.api.nvim_get_hl(0, { name = chunks[2][2] })
    assert(attrs.fg == 0x51a0cf and attrs.bg == chip.bg, vim.inspect({ icon_hl, attrs, chip }))
    vim.api.nvim_win_close(win, true)
    package.loaded["nvim-web-devicons"] = nil

    local seen = {}
    ui.file_icons = function(name, kind)
        seen[kind] = name
        return "*"
    end
    buf, win = chip_prompt("@lua/conduit/rpc.lua @diff")
    texts = chip_texts(buf)
    assert(vim.deep_equal(texts, { " * rpc.lua ", " * diff " }), vim.inspect(texts))
    assert(seen.special == "diff" and seen.file:find("rpc.lua$"), vim.inspect(seen))
    vim.api.nvim_win_close(win, true)
    ui.file_icons = "auto"

    -- Without a plugin and with the default glyphs, chips are just their names.
    icons.clear_cache()
    buf, win = chip_prompt("@lua/conduit/rpc.lua")
    assert(chip_texts(buf)[1] == " rpc.lua ")
    vim.api.nvim_win_close(win, true)
end)

test("chips: colours come from the theme and follow :colorscheme", function()
    local hl = require("conduit.ui.hl")
    local float = vim.api.nvim_get_hl(0, { name = "NormalFloat" })
    local special = vim.api.nvim_get_hl(0, { name = "Special" })
    local directory = vim.api.nvim_get_hl(0, { name = "Directory" })
    vim.api.nvim_set_hl(0, "NormalFloat", { bg = 0x101010 })
    vim.api.nvim_set_hl(0, "Special", { fg = 0x4080ff })
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    local name = hl.chip_group("ConduitMentionChip")
    local got = vim.api.nvim_get_hl(0, { name = name })
    assert(got.fg == 0x4080ff and got.bg == require("conduit.model").blend(0x4080ff, 0x101010, 80), vim.inspect(got))
    -- A background that only repeats the editor's (as many themes set on every group) isn't the accent's own.
    vim.api.nvim_set_hl(0, "Directory", { fg = 0x4080ff, bg = 0x101010 })
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    local dir = vim.api.nvim_get_hl(0, { name = hl.chip_group("ConduitMentionChipDir") })
    assert(dir.bg == got.bg, vim.inspect(dir))
    -- A colorscheme change rebuilds them from its colours.
    vim.api.nvim_set_hl(0, "Special", { fg = 0xff0000 })
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    got = vim.api.nvim_get_hl(0, { name = name })
    assert(got.fg == 0xff0000, vim.inspect(got))
    vim.api.nvim_set_hl(0, "NormalFloat", float --[[@as vim.api.keyset.highlight]])
    vim.api.nvim_set_hl(0, "Special", special --[[@as vim.api.keyset.highlight]])
    vim.api.nvim_set_hl(0, "Directory", directory --[[@as vim.api.keyset.highlight]])
    vim.api.nvim_exec_autocmds("ColorScheme", {})
end)

test("chips: ui.chips = false leaves mentions as text", function()
    local ui = require("conduit.config").options.ui
    ui.chips = false
    local buf, win = chip_prompt("@lua/conduit/rpc.lua")
    assert(#chip_texts(buf) == 0 and vim.wo[win].conceallevel == 0)
    vim.api.nvim_win_close(win, true)
    ui.chips = true
end)

test("mentions: special context (@buffer, @selection, @diagnostics, @quickfix)", function()
    local mentions = require("conduit.mentions")
    vim.cmd.enew()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = "lua"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
    vim.api.nvim_buf_set_mark(buf, "<", 2, 0, {})
    vim.api.nvim_buf_set_mark(buf, ">", 3, 0, {})
    local ns = vim.api.nvim_create_namespace("conduit.test")
    vim.diagnostic.set(
        ns,
        buf,
        { { lnum = 1, col = 0, message = "bad two", severity = vim.diagnostic.severity.ERROR } }
    )
    vim.fn.setqflist({ { bufnr = buf, lnum = 3, text = "look here" } })

    local found = mentions.parse_mentions("fix @diagnostics in @selection, see @buffer and @quickfix.")
    assert(#found == 4 and found[1].special == "diagnostics", vim.inspect(found))

    local blocks = mentions.prompt_blocks("@buffer @selection @diagnostics @quickfix", nil, { buf = buf })
    local texts = vim.tbl_map(function(b)
        return b.text
    end, vim.list_slice(blocks, 2))
    assert(texts[1]:find("one\ntwo\nthree", 1, true), texts[1])
    assert(texts[2]:find("lines 2-3:\n```lua\ntwo\nthree", 1, true), texts[2])
    assert(texts[3]:find(":2:1: error: bad two", 1, true), texts[3])
    assert(texts[4]:find(":3: look here", 1, true), texts[4])
    vim.diagnostic.reset(ns, buf)
    vim.fn.setqflist({})
    vim.cmd("bwipeout!")
end)

test("completion: items after @ are LSP items with a text edit, resolved with a preview", function()
    local completion = require("conduit.completion")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "check @lua/cond please", "email me@x" })
    local items, incomplete = completion.items(buf, 0, 14)
    assert(incomplete)
    local first = assert(items[1])
    assert(first.label == "lua/conduit/", vim.inspect(first))
    assert(first.kind == 19 and first.textEdit.newText == "lua/conduit/")
    assert(first.command and first.command.command == "conduit.complete", "directories open the menu again")
    local range = first.textEdit.range
    assert(range.start.character == 7 and range["end"].character == 14, vim.inspect(range))

    local file ---@type table?
    for _, item in ipairs(items) do
        if item.label == "lua/conduit/init.lua" then
            file = item
        end
    end
    local resolved = completion.resolve(assert(file))
    assert(resolved.documentation.value:find("```lua", 1, true), vim.inspect(resolved.documentation))
    assert(#completion.items(buf, 1, 10) == 0, "no completion inside words")
    vim.api.nvim_buf_delete(buf, { force = true })
end)

test("inline: permission prompts include what the agent wants to run", function()
    reset_sidebar()
    inline_buf()
    -- The command runs in /tmp, outside the roots: without the sandbox, the user decides.
    require("conduit.config").options.sandbox.enabled = false
    local orig_select = vim.ui.select
    local prompt ---@type string?
    vim.ui.select = function(items, opts, cb)
        prompt = opts.prompt
        cb(items[1])
    end
    local job = assert(conduit.inline(2, 3, "run it"))
    wait_turn(job)
    vim.ui.select = orig_select
    require("conduit.config").options.sandbox.enabled = true
    assert(prompt, "no permission prompt")
    assert(prompt:find("^mock wants to echo one\nkind: execute\n"), prompt)
    assert(prompt:find("$ echo one\n  echo two\n  echo three", 1, true), prompt)
    assert(job.tools.r1 and job.tools.r1.status == "completed", vim.inspect(job.tools))
    reset_sidebar()
    vim.cmd("bwipeout!")
end)

test("prompt: <C-t> cycles the mode and prefixes override it", function()
    local parse = require("conduit.ui.prompt").parse_prefix
    assert(select(2, parse("? why", "auto")) == "ask" and parse("? why", "auto") == "why")
    assert(select(2, parse("!fix it", "ask")) == "edit")
    assert(select(2, parse("plain", "edit")) == "edit")

    local got_mode
    local buf, win = require("conduit.ui.prompt").open({
        mode = "auto",
        on_submit = function(_, mode)
            got_mode = mode
        end,
    })
    vim.cmd.stopinsert()
    assert(header_text(win):find("auto", 1, true), header_text(win))
    vim.api.nvim_buf_call(buf, function()
        vim.fn.maparg("<C-t>", "n", false, true).callback()
    end)
    assert(header_text(win):find("edit", 1, true), header_text(win))
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "do it" })
    vim.api.nvim_buf_call(buf, function()
        vim.fn.maparg("<CR>", "n", false, true).callback()
    end)
    wait_for(function()
        return got_mode ~= nil
    end, "submit")
    assert(got_mode == "edit", got_mode)
end)

test("prompt: title shows agent, mode and context; prefixes update it live", function()
    vim.cmd.enew()
    local code_win = vim.api.nvim_get_current_win()
    local buf, win = require("conduit.ui.prompt").open({
        mode = "auto",
        anchor = { win = code_win, first = 0, last = 0 },
        on_submit = function() end,
    })
    vim.cmd.stopinsert()
    local title = header_text(win)
    -- One plain line, inside the border: the border itself has no title.
    assert(title == "auto", title)
    assert(chunks_text(win, "title") == "", chunks_text(win, "title"))
    assert(vim.api.nvim_win_get_height(win) == 2, "a row for the header, one for the text")
    -- Minimal: no footer, and nothing drawn in the empty input.
    assert(chunks_text(win, "footer") == "", chunks_text(win, "footer"))
    assert(#vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, {}) == 0, "no placeholder")

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "? why" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    assert(header_text(win):find("ask", 1, true), header_text(win))

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "!fix" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    assert(header_text(win):find("edit", 1, true), header_text(win))

    vim.api.nvim_win_close(win, true)
    vim.cmd("bwipeout!")
end)

test("prompt: opens under the range, above it near the bottom, else at the cursor", function()
    vim.cmd.enew()
    vim.cmd("only")
    local win = vim.api.nvim_get_current_win()
    local lines = {}
    for i = 1, 200 do
        lines[i] = "line " .. i
    end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    vim.cmd("normal! zt")
    local placement = require("conduit.ui.prompt").float_placement
    local height = vim.api.nvim_win_get_height(win)

    local below = placement({ win = win, first = 1, last = 2 })
    assert(below.relative == "win" and assert(below.bufpos)[1] == 2 and below.row == 1, vim.inspect(below))

    local above = placement({ win = win, first = height - 3, last = height - 1 })
    assert(
        above.relative == "win" and assert(above.bufpos)[1] == height - 3 and above.anchor == "SW",
        vim.inspect(above)
    )

    local hidden = placement({ win = win, first = 150, last = 160 })
    assert(hidden.relative == "cursor", vim.inspect(hidden))
    vim.cmd("bwipeout!")
end)

test("inline: wiping the buffer before an edit lands fails quietly", function()
    local buf = inline_buf()
    local job = assert(conduit.inline(2, 3, "uppercase it"))
    vim.api.nvim_buf_delete(buf, { force = true })
    local msgs = capture_notify(function()
        wait_turn(job)
    end)
    assert(msgs[1] and msgs[1]:find("nothing to apply", 1, true), vim.inspect(msgs))
end)

test("inline: shows a spinner status and marks the range while running", function()
    local buf = inline_buf()
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "    local a = 1" })
    local job = assert(conduit.inline(2, 3, "uppercase it"))
    assert(job.spinner:is_running(), "spinner runs while busy")
    local ns = vim.api.nvim_create_namespace("conduit.inline")
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    local status ---@type table?
    local range ---@type table?
    for _, m in ipairs(marks) do
        local d = m[4] or {}
        if d.virt_lines then
            status = d
        elseif d.line_hl_group then
            range = d
        end
    end
    assert(range and range.line_hl_group == "ConduitInlinePending" and range.sign_hl_group == "ConduitInlineSign")
    assert(status and status.virt_lines_above, vim.inspect(marks))
    local line = table.concat(vim.tbl_map(function(c)
        return c[1]
    end, status.virt_lines[1]))
    assert(vim.startswith(line, "    "), "status is indented like the range: " .. line)
    -- Minimal: the spinner and the agent, nothing else.
    assert(vim.trim(line):match("^%S+ mock$"), line)

    wait_for(function()
        return job.cleaned
    end, "inline edit")
    assert(not job.spinner:is_running(), "spinner stops when done")
    vim.cmd("bwipeout!")
end)

test("highlights: conduit groups survive :colorscheme", function()
    require("conduit.ui.hl").setup()
    vim.cmd.colorscheme("default")
    local pending = vim.api.nvim_get_hl(0, { name = "ConduitInlinePending" })
    assert(pending.link == "CursorLine", vim.inspect(pending))
    assert(vim.api.nvim_get_hl(0, { name = "ConduitInlineAdded" }).link == "DiffAdd")
end)

test("mcp: builds stdio and http servers in ACP shape", function()
    local config = require("conduit.config").options
    local sh = vim.fn.exepath("sh")
    config.mcp_servers = {
        local_tool = {
            command = "sh",
            args = { "-c", 42 },
            env = {
                ZED = "z",
                TOKEN = function()
                    return "secret"
                end,
            },
        },
        docs = { type = "http", url = "https://example.com/mcp", headers = { Authorization = "Bearer x" } },
    }
    local agent = {
        name = "fake",
        spec = { cmd = "fake" },
        info = { agentCapabilities = { mcpCapabilities = { http = true } } },
    }
    local servers = require("conduit.mcp").session_servers(agent)
    config.mcp_servers = {}
    assert(
        vim.deep_equal(servers, {
            {
                type = "http",
                name = "docs",
                url = "https://example.com/mcp",
                headers = { { name = "Authorization", value = "Bearer x" } },
            },
            {
                name = "local_tool",
                command = sh,
                args = { "-c", "42" },
                env = { { name = "TOKEN", value = "secret" }, { name = "ZED", value = "z" } },
            },
        }),
        vim.inspect(servers)
    )
end)

test("mcp: accepts a list and per-agent overrides", function()
    local config = require("conduit.config").options
    config.mcp_servers = {
        { name = "one", command = "sh" },
        { name = "two", command = "sh" },
        { name = "three", command = "sh", enabled = false },
    }
    local agent = {
        name = "fake",
        spec = { cmd = "fake", mcp_servers = { two = false, four = { command = "sh", args = { "x" } } } },
    }
    local servers = vim.tbl_map(function(s)
        return s.name
    end, require("conduit.mcp").session_servers(agent))
    config.mcp_servers = {}
    assert(vim.deep_equal(servers, { "four", "one" }), vim.inspect(servers))
end)

test("mcp: skips servers it can't send, warning once each", function()
    local config = require("conduit.config").options
    config.mcp_servers = {
        nocmd = {},
        missing = { command = "conduit-no-such-mcp-server" },
        nourl = { type = "http" },
        http = { type = "http", url = "https://example.com/mcp" },
        weird = { type = "carrier-pigeon", url = "x" },
        broken = {
            command = "sh",
            env = {
                TOKEN = function()
                    error("hidden-value")
                end,
            },
        },
        ok = { command = "sh" },
    } --[[@as conduit.McpServers]] -- deliberately invalid entries
    local agent = { name = "skipper", spec = { cmd = "fake" }, info = { agentCapabilities = {} } }
    local mcp = require("conduit.mcp")
    local found ---@type table[]?
    local warned = warnings(function()
        found = mcp.session_servers(agent)
        mcp.session_servers(agent)
    end)
    local servers = assert(found)
    config.mcp_servers = {}
    assert(#servers == 1 and servers[1].name == "ok", vim.inspect(servers))
    assert(#warned == 6, vim.inspect(warned))
    local text = table.concat(warned, "\n")
    for _, want in ipairs({
        "missing command",
        "command not found: conduit-no-such-mcp-server",
        "missing url",
        "doesn't support http",
        'unknown type "carrier-pigeon"',
        "env.TOKEN",
    }) do
        assert(text:find(want, 1, true), want .. " in " .. text)
    end
end)

test("mcp: new sessions send the servers", function()
    local config = require("conduit.config").options
    config.mcp_servers = {
        tool = { command = "sh", env = { A = "1" } },
        docs = { type = "http", url = "https://example.com/mcp" },
        events = { type = "sse", url = "https://example.com/sse" },
    }
    local agent = extra_agent("mcper", ALL_CAPS, "--mcp=http")
    local sh = vim.fn.exepath("sh")
    local want = {
        { type = "http", name = "docs", url = "https://example.com/mcp", headers = {} },
        { name = "tool", command = sh, args = {}, env = { { name = "A", value = "1" } } },
    }

    ---@param open fun(cb: fun(err: string?, sid: string?, result: table?))
    ---@return table servers, string sid
    local function sent(open)
        local done = false
        local err ---@type string?
        local sid ---@type string?
        local result ---@type table?
        open(function(e, s, r)
            done, err, sid, result = true, e, s, r
        end)
        wait_for(function()
            return done
        end, "session to open")
        assert(not err, err)
        local meta = assert(assert(result)._meta) --[[@as table]]
        return meta.mcpServers, assert(sid)
    end

    local cwd = vim.fn.getcwd()
    local servers ---@type table
    local sid = "" ---@type string
    warnings(function()
        servers, sid = sent(function(cb)
            agent:new_session(cwd, null_handler, cb)
        end)
    end)
    assert(vim.deep_equal(servers, want), vim.inspect(servers))
    agent:close_session(sid)
    servers = sent(function(cb)
        agent:new_session(cwd, null_handler, cb, nil, { mcp = false })
    end)
    assert(vim.tbl_isempty(servers), vim.inspect(servers))
    config.mcp_servers = {}
    drop_agent("mcper")
end)

test("mcp: inline requests only get servers with inline.mcp_servers", function()
    local config = require("conduit.config").options
    config.mcp_servers = { tool = { command = "sh" } }
    local agent = assert(agents.get_or_create("mock"))
    local request = agent._request --[[@as fun(self: conduit.Agent, method: string, params: table, cb: fun(err: table?, result: any))]]
    local sent = {}
    ---@param self conduit.Agent
    ---@param method string
    ---@param params table
    ---@param cb fun(err: table?, result: any)
    local function spy(self, method, params, cb)
        if method == "session/new" then
            table.insert(sent, #params.mcpServers)
        end
        return request(self, method, params, cb)
    end
    rawset(agent, "_request", spy)
    local inline = require("conduit.inline")
    for _, enabled in ipairs({ false, true }) do
        config.inline.mcp_servers = enabled
        vim.cmd.enew()
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "local a = 1" })
        conduit.inline(1, 1, "uppercase it")
        wait_for(function()
            return next(inline.jobs) == nil
        end, "inline edit")
        vim.cmd("bwipeout!")
    end
    rawset(agent, "_request", nil) -- back to the class method
    config.inline.mcp_servers = false
    config.mcp_servers = {}
    assert(vim.deep_equal(sent, { 0, 1 }), vim.inspect(sent))
end)

test("commands: the agent keeps each session's slash commands", function()
    local agent = require("conduit.agent").new("cmds", require("conduit.config").options.agents.mock)
    local noop = function() end
    local handler = { on_update = noop, request_permission = noop, on_agent_exit = noop }
    local sid ---@type string?
    agent:start(function()
        agent:new_session(vim.fn.getcwd(), handler, function(_, s)
            sid = s
        end)
    end)
    wait_for(function()
        return sid and agent.commands[sid] ~= nil
    end, "commands for the new session")
    assert(vim.deep_equal(names(agent:get_commands(sid)), { "review", "compact" }))
    -- Before a session exists, the last list stands in.
    assert(vim.deep_equal(names(agent:get_commands()), { "review", "compact" }))
    local id = assert(sid)
    agent:close_session(id)
    assert(agent.commands[id] == nil, "closing forgets the session's commands")
    agent:stop()
end)

test("terminal: honours cwd and env", function()
    local dir = vim.fn.resolve(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
    local r ---@type table<string, table>
    -- Setting variables asks first.
    with_select(function(items)
        return items[1]
    end, function()
        _, r = run_term({
            command = "sh",
            args = { "-c", 'printf "%s %s" "$CONDUIT_TEST" "$(pwd -P)"' },
            cwd = dir,
            env = { { name = "CONDUIT_TEST", value = "hi" } },
        }, { "wait", "output" })
    end)
    assert(r.output.output == "hi " .. dir, vim.inspect(r.output))
end)

test("terminal: a whole command line without args runs in a shell", function()
    local _, r = run_term({ command = "echo one && echo two" }, { "wait", "output" })
    assert(r.wait.exitCode == 0, vim.inspect(r.wait))
    assert(r.output.output == "one\ntwo\n", vim.inspect(r.output))
end)

test("terminal: output beyond the byte limit drops the oldest output", function()
    -- "é" is two bytes: a cut at the limit lands mid-character and must skip it.
    local _, r = run_term({ command = "printf", args = { "0123456789é" }, outputByteLimit = 3 }, { "wait", "output" })
    assert(r.output.truncated == true, vim.inspect(r.output))
    assert(r.output.output == "9é", vim.inspect(r.output))
end)

test("terminal: output isn't recopied on every chunk past the limit", function()
    local Terminal = require("conduit.terminal")
    local term = Terminal.new("t", { limit = 4 })
    for _, data in ipairs({ "ab", "cd", "ef" }) do
        term:append_output(data)
    end
    assert(#term.chunks == 3, "trimmed before twice the limit: " .. #term.chunks)
    assert(term:output_text() == "cdef" and term.truncated, term:output_text())
end)

test("rpc: a failing handler doesn't hold back the messages after it", function()
    local Rpc = require("conduit.rpc")
    local got ---@type any
    local rpc = setmetatable({
        buf = "",
        pending = {
            [1] = function(_, result)
                got = result
            end,
        },
        opts = {
            on_notification = function()
                error("boom")
            end,
        },
    }, Rpc)
    rpc:_on_stdout('{"jsonrpc":"2.0","method":"x"}\n{"jsonrpc":"2.0","id":1,"result":7}\n')
    assert(got == 7, "the response after the failing message was handled")
end)

test("terminal: missing executables are reported to the agent", function()
    local _, r = run_term({ command = "conduit-no-such-cmd", args = { "x" } }, {})
    assert(r.create.code == -32603 and r.create.message:find("conduit%-no%-such%-cmd"), vim.inspect(r.create))
end)

test("terminal: display lines strip escapes and resolve carriage returns", function()
    local Terminal = require("conduit.terminal")
    local lines = Terminal.display_lines("\27[32mok\27[0m\r\n10%\r50%\r100%\nend")
    assert(vim.deep_equal(lines, { "ok", "100%", "end" }), vim.inspect(lines))
    assert(Terminal.sanitize_utf8("a\255b") == "a\239\191\189b")
    assert(Terminal.sanitize_utf8("é") == "é")
end)

test("inline: preload starts the agent; an open prompt's title fills in", function()
    local config = require("conduit.config").options
    config.agents.preload = { cmd = vim.v.progpath, args = { "-l", "tests/mock_agent.lua", "--legacy" } }
    config.inline.agent = "preload"
    vim.cmd.enew()
    -- Opened before the agent has a session: no model or effort to show yet.
    conduit.inline(1, 1)
    local win = vim.api.nvim_get_current_win()
    vim.cmd.stopinsert()
    assert(header_text(win) == "auto", header_text(win))

    require("conduit.inline").preload()
    wait_for(function()
        return header_text(win) == "M1 · auto"
    end, "the title to show the model: " .. header_text(win))
    local agent = assert(agents.get("preload"))
    -- Commands arrive just after session/new responds, like real agents send them.
    wait_for(function()
        return agent.state == "ready" and #agent.last_commands > 0
    end, "commands to be known too")

    vim.api.nvim_win_close(win, true)
    vim.cmd("bwipeout!")
    agent:stop()
    config.inline.agent = nil
end)

test("headless: picker filters, moves with counts and picks by number", function()
    local picked ---@type any
    local cancelled = false
    local model = require("conduit.model").picker.new({
        items = { { value = 1, label = "low" }, { value = 2, label = "medium" }, { value = 3, label = "high" } },
        current = 2,
        on_pick = function(item)
            picked = item.value
        end,
        on_cancel = function()
            cancelled = true
        end,
    })
    assert(model.cursor == 2, "cursor starts on the current item")
    model:next(2)
    assert(model.cursor == 1, "moves wrap: " .. model.cursor)
    model:filter("i")
    assert(#model.filtered == 2 and model.filtered[1].label == "medium", vim.inspect(model.filtered))
    model:pick_nth(2)
    assert(picked == 3, tostring(picked))
    model:cancel()
    assert(not cancelled, "a finished picker can't be cancelled")
end)

test("prompt: title shows the request's model and effort", function()
    vim.cmd.enew()
    local code_win = vim.api.nvim_get_current_win()
    local list = {
        {
            id = "model",
            name = "model",
            category = "model",
            current = "fast",
            choices = { { value = "fast", name = "FAST" }, { value = "smart", name = "SMART" } },
        },
        {
            id = "effort",
            name = "effort",
            category = "thought_level",
            current = "low",
            choices = { { value = "low", name = "LOW" }, { value = "high", name = "HIGH" } },
        },
    }
    local _, win = require("conduit.ui.prompt").open({
        mode = "auto",
        anchor = { win = code_win, first = 0, last = 0 },
        options = function()
            return list
        end,
        on_submit = function() end,
    })
    vim.cmd.stopinsert()
    assert(header_text(win) == "FAST/LOW · auto", header_text(win))
    vim.api.nvim_win_close(win, true)
    vim.cmd("bwipeout!")
end)
test("inline: request options reach the inline session", function()
    local buf = inline_buf()
    local job = require("conduit.inline").start_job({
        agent = assert(agents.get_or_create()),
        buf = buf,
        line1 = 2,
        line2 = 3,
        instruction = "explain this",
        options = { effort = "high" },
    })
    wait_turn(job)
    local option = require("conduit.options").find_option(job.agent:get_options(assert(job.session_id)), "effort")
    assert(option and option.current == "high", vim.inspect(option))
    job.agent:set_option(assert(job.session_id), "effort", "low")
    reset_sidebar()
    vim.cmd("bwipeout!")
end)

test("inline: agents.<name>.models picks the model for inline and project requests", function()
    local agent = extra_agent("scoped")
    agent.spec.models = { inline = "fast", project = "smart" }
    local inline = require("conduit.inline")
    local function model_of(job)
        wait_turn(job)
        local option = require("conduit.options").find_option(job.agent:get_options(assert(job.session_id)), "model")
        return option and option.current
    end
    local buf = inline_buf()
    local job = inline.start_job({ agent = agent, buf = buf, line1 = 2, line2 = 3, instruction = "explain this" })
    assert(model_of(job) == "fast")
    reset_sidebar()
    job = inline.start_job({ agent = agent, buf = buf, line1 = 1, line2 = 4, instruction = "why?", project = true })
    assert(model_of(job) == "smart")
    reset_sidebar()
    -- The prompts' titles show the model each request will use.
    assert(
        assert(require("conduit.options").find_option(inline.options_for_new_request(agent), "model")).current == "fast"
    )
    local project_opts = inline.options_for_new_request(agent, "project")
    assert(assert(require("conduit.options").find_option(project_opts, "model")).current == "smart")
    -- A model picked with :Conduit model (inline.options) wins over both.
    local config = require("conduit.config").options
    config.inline.options.model = "fast"
    job = inline.start_job({ agent = agent, buf = buf, line1 = 1, line2 = 4, instruction = "why?", project = true })
    assert(model_of(job) == "fast")
    config.inline.options.model = nil
    reset_sidebar()
    drop_agent("scoped")
    vim.cmd("bwipeout!")
end)

test("changes: the agent's disk edits are recorded and open buffers reload", function()
    clear_history()
    local path = temp_file({ "a", "old", "b" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    send(session(), "disk-edit " .. path)
    -- The unmodified buffer was reloaded from disk.
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "a", "new", "b" }))
    local entry = assert(history_entries()[1])
    assert(entry.kind == "change" and entry.file == path and entry.outcome == "applied", vim.inspect(entry))
    assert(entry.diff and entry.diff:find("-old\n+new", 1, true), tostring(entry.diff))
    assert(entry.before == "a\nold\nb\n" and entry.prompt == "disk-edit " .. path, vim.inspect(entry))
    changes_cleanup()
end)

test("changes: created and deleted files are recorded", function()
    clear_history()
    local s = session()
    local created = require("conduit.fs").canonical_path(vim.fn.tempname())
    send(s, "disk-create " .. created)
    local entry = assert(history_entries()[1])
    assert(entry.created and entry.file == created, vim.inspect(entry))
    local deleted = temp_file({ "precious", "lines" })
    send(s, "disk-delete " .. deleted)
    entry = assert(history_entries()[1])
    assert(entry.deleted_file and entry.before == "precious\nlines\n", vim.inspect(entry))
    changes_cleanup()
end)

test("changes: a write that lands before its tool call is rebuilt from the diff", function()
    clear_history()
    local path = temp_file({ "a", "old", "b" })
    send(session(), "disk-edit-fast " .. path)
    local entry = assert(history_entries()[1])
    assert(entry.before == "a\nold\nb\n", vim.inspect(entry))
    assert(entry.diff and entry.diff:find("-old\n+new", 1, true), tostring(entry.diff))
    changes_cleanup()
end)

test("changes: a diff whose new text appears twice isn't undone", function()
    clear_history()
    local path = temp_file({ "x(2)", "x(1)" })
    -- The agent's write landed before its tool call: line 2 already changed.
    vim.fn.writefile({ "x(2)", "x(2)" }, path)
    local handler = { cwd = vim.fn.getcwd() } ---@type any
    changes.on_update(handler, {
        sessionUpdate = "tool_call",
        toolCallId = "t",
        kind = "edit",
        status = "pending",
        locations = { { path = path } },
    })
    changes.on_update(handler, {
        sessionUpdate = "tool_call_update",
        toolCallId = "t",
        status = "completed",
        content = { { type = "diff", path = path, oldText = "x(1)", newText = "x(2)" } },
    })
    -- Undoing the first x(2) would claim line 1 changed: nothing is recorded instead.
    assert(#history_entries() == 0, vim.inspect(history_entries()))
    changes_cleanup()
end)

test("changes: fs/write_text_file edits are recorded", function()
    clear_history()
    local path = temp_file({ "hello", "world" })
    with_select(function(items)
        return items[1]
    end, function()
        send(session(), "edit " .. path)
    end)
    local entry = assert(history_entries()[1])
    assert(entry.kind == "change" and assert(entry.diff):find("+HELLO", 1, true), vim.inspect(entry))
    changes_cleanup()
end)

test("changes: unsaved changes in the buffer are left alone, with a warning", function()
    local path = temp_file({ "old", "b" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "mine" })
    local msgs = capture_notify(function()
        send(session(), "disk-edit " .. path)
    end)
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "old", "mine" }))
    assert(msgs[1] and msgs[1]:find("unsaved changes", 1, true), vim.inspect(msgs))
    changes_cleanup()
end)

test("changes: edits to a file in one turn make one entry", function()
    clear_history()
    local path = temp_file({ "one" })
    local handler = { cwd = vim.fn.getcwd() } ---@type any
    local function edit(id, text)
        changes.on_update(handler, {
            sessionUpdate = "tool_call",
            toolCallId = id,
            kind = "edit",
            status = "pending",
            locations = { { path = path } },
        })
        vim.fn.writefile({ text }, path)
        changes.on_update(handler, { sessionUpdate = "tool_call_update", toolCallId = id, status = "completed" })
    end
    edit("t1", "two")
    edit("t2", "three")
    local entries = history_entries()
    assert(#entries == 1 and assert(entries[1].diff):find("-one\n+three", 1, true), vim.inspect(entries))
    -- The next turn starts a new entry.
    changes.on_turn_done(handler)
    edit("t3", "four")
    assert(#history_entries() == 2)
    changes_cleanup()
end)

-- Sessions without a chat ---------------------------------------------------

test("agent: streams agent message chunks to the session handler", function()
    local s = session()
    send(s, "hi there")
    assert(s.text:find("Hello from mock\nyou said: hi there", 1, true), s.text)
    assert(s.session_id ~= nil)
end)

test("agent: edits inside the roots are allowed without asking", function()
    local path = vim.fn.tempname()
    vim.fn.writefile({ "hello", "world" }, path)
    local s = session()
    local prompts = with_select(function(items)
        return items[2]
    end, function()
        send(s, "edit " .. path)
    end)
    assert(#prompts == 0, "edits don't ask: " .. vim.inspect(prompts))
    assert(s.text:find("first line was: hello", 1, true), s.text)
    assert(vim.deep_equal(vim.fn.readfile(path), { "HELLO", "WORLD" }))
    assert(s.decisions.t1 == "allow", vim.inspect(s.decisions))

    -- With the sandbox off, edits still don't wait for the user.
    local config = require("conduit.config").options
    config.sandbox.enabled = false
    vim.fn.writefile({ "hello", "world" }, path)
    prompts = with_select(function(items)
        return items[2]
    end, function()
        send(s, "edit " .. path)
    end)
    config.sandbox.enabled = true
    assert(#prompts == 0, "edits don't ask without the sandbox: " .. vim.inspect(prompts))
    assert(vim.deep_equal(vim.fn.readfile(path), { "HELLO", "WORLD" }))
    changes.reset()
end)

test("permission: prompts show the kind, the full command and paths", function()
    local config = require("conduit.config").options
    config.sandbox.enabled = false
    local s = session()
    local prompts = with_select(function(items)
        return items[2]
    end, function()
        send(s, "run")
        send(s, "run-argv")
    end)
    config.sandbox.enabled = true
    local expected = table.concat({
        "mock wants to echo one",
        "kind: execute",
        "  /tmp/conduit-run",
        "$ echo one",
        "  echo two",
        "  echo three",
    }, "\n")
    assert(prompts[1] == expected, tostring(prompts[1]))
    assert(prompts[2] == expected, "argv commands show the shell script:\n" .. tostring(prompts[2]))
    assert(s.text:find("chose reject", 1, true), s.text)
end)

---Open a session on `s` without sending anything.
---@param s conduit.test.Session
local function open(s)
    local done
    s.agent:start(function(err)
        assert(not err, err)
        s.agent:new_session(s.cwd, s, function(serr, sid)
            assert(not serr, serr)
            s.session_id, done = sid, true
        end)
    end)
    wait_for(function()
        return done
    end, "session")
end

test("options: config options, defaults and set_option", function()
    local config = require("conduit.config").options
    config.agents.mock.options = { effort = "low" }
    local s = session()
    open(s)
    config.agents.mock.options = nil
    local options = require("conduit.options")
    local sid = assert(s.session_id)
    local opts = s.agent:get_options(sid)
    assert(assert(options.find_option(opts, "effort")).current == "low", "default should be applied")
    assert(assert(options.find_option(opts, "thought_level")).id == "effort", "effort is found by category")
    local done
    s.agent:set_option(sid, "model", "smart", function(err)
        assert(not err, err)
        done = true
    end)
    wait_for(function()
        return done
    end, "set_option")
    assert(assert(options.find_option(s.agent:get_options(sid), "model")).current == "smart")
    s.agent:close_session(sid)
end)

test("options: legacy modes and models; bypass modes are refused", function()
    extra_agent("legacy", "--legacy")
    local s = session("legacy")
    open(s)
    local options = require("conduit.options")
    local sid = assert(s.session_id)
    local opts = s.agent:get_options(sid)
    assert(assert(options.find_option(opts, "mode")).current == "ask")
    local done, err
    s.agent:set_option(sid, "model", "m2", function(e)
        done, err = true, e
    end)
    wait_for(function()
        return done
    end, "set_model")
    assert(not err, err)
    assert(assert(options.find_option(opts, "model")).current == "m2")

    -- The sandbox can't see what a bypass mode lets through, so it's off limits.
    done, err = false, nil
    s.agent:set_option(sid, "mode", "bypassPermissions", function(e)
        done, err = true, e
    end)
    assert(done and err and err:find("sandbox.bypass", 1, true), tostring(err))
    assert(assert(options.find_option(opts, "mode")).current == "ask")
    local config = require("conduit.config").options
    config.sandbox.bypass = true
    done = false
    s.agent:set_option(sid, "mode", "code", function()
        done = true
    end)
    wait_for(function()
        return done
    end, "set_mode")
    config.sandbox.bypass = false
    drop_agent("legacy")
end)

test("mentions: typing @ opens completion in the prompt", function()
    local buf, win = require("conduit.ui.prompt").open({ on_submit = function() end })
    vim.cmd.stopinsert()
    -- No mode and no options (a follow-up): no header at all, and no row for it.
    assert(header_text(win) == "", header_text(win))
    assert(vim.api.nvim_win_get_height(win) == 1, "no row kept for a header")
    local items ---@type { col: integer, list: table[] }?
    local orig = vim.fn.complete
    require("conduit.mentions.completion").clear_path_cache()
    vim.fn.complete = function(col, list)
        items = { col = col, list = list }
    end
    -- Cursor on the trailing "x" stands in for the insert-mode cursor after "co".
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hi @lua/cox" })
    vim.api.nvim_win_set_cursor(0, { 1, 10 })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
    vim.fn.complete = orig
    vim.api.nvim_win_close(0, true)
    assert(items and items.col == 5, vim.inspect(items))
    local words = vim.tbl_map(function(i)
        return i.word
    end, items.list)
    assert(vim.tbl_contains(words, "lua/conduit/"), vim.inspect(words))
end)

test("mentions: @mentions are sent as resources", function()
    local s = session()
    send(s, "look at @tests/run.lua and @lua/conduit/ui/")
    assert(s.text:find("resource run.lua %d+"), s.text)
    assert(s.text:find("resource ui %d+"), s.text)
end)

test("mentions: images reach the agent as image blocks, or as links with a warning", function()
    local root = image_fixture()
    local s = session()
    send(s, "what is in @" .. root .. "/shot.png")
    assert(s.text:find(("image shot.png image/png %d"):format(#PNG), 1, true), s.text)

    extra_agent("blind", "--no-image")
    local blind = session("blind")
    local msgs = capture_notify(function()
        send(blind, "what is in @" .. root .. "/shot.png")
    end)
    assert(blind.text:find("resource_link shot.png 0", 1, true), blind.text)
    assert(
        vim.tbl_contains(msgs, function(m)
            return m:find("doesn't accept images", 1, true) ~= nil
        end, { predicate = true }),
        vim.inspect(msgs)
    )
    drop_agent("blind")
end)

-- Answers in the sidebar ----------------------------------------------------

test("inline: answers stream into the sidebar, which never takes focus", function()
    reset_sidebar()
    local buf = inline_buf()
    local win = vim.api.nvim_get_current_win()
    local job = assert(conduit.inline(2, 3, "explain this"))
    wait_turn(job)
    local sidebar = require("conduit.ui.sidebar")
    assert(job.kind == "answer", tostring(job.kind))
    assert(sidebar.is_open() and sidebar.source.job == job)
    assert(vim.api.nvim_get_current_win() == win, "focus stays in the code")
    assert(vim.api.nvim_win_get_config(assert(sidebar.win)).relative == "", "a split, not a float")
    local text = sidebar_text()
    assert(text:find("This code **adds** things.", 1, true), text)
    assert(text:find("```lua\nreturn 42\n```", 1, true), text)
    local sbuf = assert(sidebar.buf)
    assert(vim.bo[sbuf].filetype == "markdown" and vim.b[sbuf].conduit_sidebar and not vim.bo[sbuf].modifiable)
    -- Nothing was written to the code; its decorations are gone but the range is kept.
    assert(vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] == "local a = 1")
    local marks = vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_create_namespace("conduit.inline"), 0, -1, {})
    assert(#marks == 2, vim.inspect(marks))

    -- `a` in the sidebar replaces the range with the answer's code.
    press(sbuf, "a")
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "keep", "return 42", "keep" }))

    -- A follow-up continues the same session in the sidebar.
    job:follow_up("follow: and then?")
    wait_turn(job)
    text = sidebar_text()
    assert(text:find("**You:** follow: and then?", 1, true), text)
    assert(text:find("Follow-up answer to: follow: and then?", 1, true), text)
    assert(#job.history == 4, vim.inspect(job.history))
    reset_sidebar()
    assert(job.cleaned, "closing the sidebar's source ends the request")
    vim.cmd("bwipeout!")
end)

test("sidebar: markdown plugins attach with the user's own settings, and hear streamed text", function()
    reset_sidebar()
    local code_buf = inline_buf()
    local code_win = vim.api.nvim_get_current_win()
    vim.wo[code_win].conceallevel = 1
    local group = vim.api.nvim_create_augroup("conduit_test_markdown", { clear = true })
    local seen = {} ---@type { win: integer, buf: integer }[]
    local changes = {} ---@type integer[]
    -- A stand-in for a markdown renderer and a user's ftplugin settings.
    vim.api.nvim_create_autocmd("FileType", {
        group = group,
        pattern = "markdown",
        callback = function(ev)
            seen[#seen + 1] = { win = vim.api.nvim_get_current_win(), buf = ev.buf }
            vim.wo.conceallevel = 3
            vim.keymap.set("n", "f", "<Nop>", { buffer = ev.buf })
            vim.api.nvim_create_autocmd("TextChanged", {
                group = group,
                buffer = ev.buf,
                callback = function()
                    changes[#changes + 1] = vim.api.nvim_buf_line_count(ev.buf)
                end,
            })
        end,
    })
    local ok, err = pcall(function()
        local job = assert(conduit.inline(2, 3, "explain this"))
        wait_turn(job)
        local sidebar = require("conduit.ui.sidebar")
        local sbuf, swin = assert(sidebar.buf), assert(sidebar.win)
        assert(#seen >= 1 and seen[1].buf == sbuf, vim.inspect(seen))
        assert(seen[1].win == swin, "the ftplugin runs in the sidebar's window")
        assert(vim.wo[swin].conceallevel == 3, "the user's setting wins over conduit's default")
        assert(vim.wo[code_win].conceallevel == 1, "the code window is untouched")
        assert(vim.wo[swin].winfixwidth)
        local f = vim.api.nvim_buf_call(sbuf, function()
            return vim.fn.maparg("f", "n", false, true)
        end)
        assert(f.desc ~= nil, "conduit's keys win over the filetype's")
        local lines = vim.api.nvim_buf_line_count(sbuf)
        wait_for(function()
            return changes[#changes] == lines
        end, "TextChanged after the last write")
        assert(vim.api.nvim_buf_get_lines(code_buf, 1, 2, false)[1] == "local a = 1")

        -- Reopening the sidebar sets the filetype again in its new window.
        sidebar.close()
        sidebar.toggle()
        assert(#seen == 2 and seen[2].win == sidebar.win, vim.inspect(seen))
    end)
    vim.api.nvim_del_augroup_by_id(group)
    reset_sidebar()
    vim.cmd("bwipeout! " .. code_buf)
    assert(ok, err)
end)

test("sidebar: plugins that skip nofile buffers are attached when their filetypes include it", function()
    reset_sidebar()
    local attached = {} ---@type integer[]
    local filetypes = { "markdown" }
    local saved = {
        markview = package.loaded["markview"],
        spec = package.loaded["markview.spec"],
        actions = package.loaded["markview.actions"],
    }
    package.loaded["markview"] = {}
    package.loaded["markview.spec"] = {
        get = function(path)
            assert(path[1] == "preview" and path[2] == "filetypes")
            return filetypes
        end,
    }
    package.loaded["markview.actions"] = {
        attach = function(buf)
            attached[#attached + 1] = buf
        end,
    }
    local ok, err = pcall(function()
        local sidebar = require("conduit.ui.sidebar")
        sidebar.toggle()
        assert(#attached == 1 and attached[1] == sidebar.buf, vim.inspect(attached))
        sidebar.close()
        filetypes = { "quarto" }
        sidebar.toggle()
        assert(#attached == 1, "not attached when the user's filetypes leave markdown out")
    end)
    package.loaded["markview"] = saved.markview
    package.loaded["markview.spec"] = saved.spec
    package.loaded["markview.actions"] = saved.actions
    reset_sidebar()
    assert(ok, err)
end)

test("sidebar: ui.sidebar.filetype keeps markdown plugins away", function()
    reset_sidebar()
    local ui = require("conduit.config").options.ui
    ui.sidebar.filetype = "conduit"
    local fired = false
    local id = vim.api.nvim_create_autocmd("FileType", {
        pattern = "markdown",
        callback = function()
            fired = true
        end,
    })
    local code_buf = inline_buf()
    local ok, err = pcall(function()
        local job = assert(conduit.inline(2, 3, "explain this"))
        wait_turn(job)
        local sbuf = assert(require("conduit.ui.sidebar").buf)
        assert(vim.bo[sbuf].filetype == "conduit" and not fired)
        assert(vim.treesitter.highlighter.active[sbuf] or not pcall(vim.treesitter.language.add, "markdown"))
        -- Requests can't start from the sidebar, whatever its filetype.
        vim.api.nvim_buf_call(sbuf, function()
            assert(conduit.inline(1, 1, "x") == nil)
        end)
    end)
    vim.api.nvim_del_autocmd(id)
    ui.sidebar.filetype = "markdown"
    reset_sidebar()
    vim.cmd("bwipeout! " .. code_buf)
    assert(ok, err)
end)

test("prompt: :Conduit opens a centred modal over a darkened editor", function()
    reset_sidebar()
    local buf = inline_buf()
    local code_win = vim.api.nvim_get_current_win()
    local function floats()
        return vim.tbl_filter(function(w)
            return vim.api.nvim_win_get_config(w).relative ~= ""
        end, vim.api.nvim_tabpage_list_wins(0))
    end
    vim.cmd("Conduit")
    local win = vim.api.nvim_get_current_win()
    local cfg = vim.api.nvim_win_get_config(win)
    assert(vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "conduit_input")
    -- Centred in the window it was opened from.
    assert(cfg.relative == "win" and cfg.win == code_win, vim.inspect(cfg))
    -- A textarea: six lines to start with, under a header row.
    local place = require("conduit.ui.hl").modal_placement(7, code_win)
    assert(cfg.height == 7, vim.inspect(cfg))
    assert(cfg.row == place.row and cfg.col == place.col and cfg.width == place.width, vim.inspect(cfg))
    -- The border and title take the dimmed editor's background, so the line is the edge.
    assert(vim.wo[win].winhighlight:find("FloatBorder:ConduitModalBorder", 1, true), vim.wo[win].winhighlight)
    -- The model and mode sit in a header row inside the box; nothing breaks the border.
    assert(cfg.title == nil and header_text(win):find("auto$"), header_text(win))
    local shade = vim.tbl_filter(function(w)
        return w ~= win
    end, floats())[1]
    assert(shade, "no backdrop")
    local scfg = vim.api.nvim_win_get_config(shade)
    assert(scfg.width == vim.o.columns and not scfg.focusable and scfg.zindex < (cfg.zindex or 50), vim.inspect(scfg))
    assert(vim.wo[shade].winblend == 60 and vim.wo[shade].winhighlight:find("ConduitBackdrop", 1, true))
    -- The modal grows with the text past its first six lines, and stays centred.
    local eight = { "1", "2", "3", "4", "5", "6", "7", "8" }
    vim.api.nvim_buf_set_lines(0, 0, -1, false, eight)
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
    cfg = vim.api.nvim_win_get_config(win)
    assert(cfg.height == 9 and cfg.row == require("conduit.ui.hl").modal_placement(9, code_win).row, vim.inspect(cfg))
    -- Closing it lifts the backdrop.
    vim.cmd.stopinsert()
    press_here("q")
    assert(#floats() == 0, "floats left: " .. vim.inspect(floats()))
    assert(vim.api.nvim_get_current_win() == code_win)

    -- With splits, it's centred in the split it was opened from, not the editor.
    vim.cmd("rightbelow vsplit")
    local right = vim.api.nvim_get_current_win()
    assert(right ~= code_win)
    vim.cmd("Conduit")
    cfg = vim.api.nvim_win_get_config(0)
    place = require("conduit.ui.hl").modal_placement(7, right)
    assert(cfg.relative == "win" and cfg.win == right and cfg.col == place.col, vim.inspect(cfg))
    -- Never wider than the split, even below `ui.modal.width.min`.
    assert(cfg.width <= vim.api.nvim_win_get_width(right) - 2, vim.inspect(cfg))
    -- Resizing the split re-centres it.
    vim.api.nvim_win_set_config(right, { width = 30 })
    vim.api.nvim_exec_autocmds("WinResized", {})
    cfg = vim.api.nvim_win_get_config(0)
    place = require("conduit.ui.hl").modal_placement(7, right)
    assert(cfg.width == 26 and cfg.width == place.width and cfg.col == place.col, vim.inspect(cfg))
    vim.cmd.stopinsert()
    press_here("q")
    vim.api.nvim_win_close(right, true)
    vim.api.nvim_set_current_win(code_win)

    -- A range still opens the inline prompt next to the lines.
    vim.cmd("2,3Conduit")
    cfg = vim.api.nvim_win_get_config(0)
    assert(cfg.relative == "win" and #floats() == 1, vim.inspect(cfg))
    vim.cmd.stopinsert()
    press_here("q")

    -- ui.modal.backdrop = false: no backdrop.
    local ui = require("conduit.config").options.ui
    ui.modal.backdrop = false
    vim.cmd("Conduit")
    assert(#floats() == 1)
    vim.cmd.stopinsert()
    press_here("q")
    ui.modal.backdrop = 60
    vim.api.nvim_set_current_buf(buf)
    vim.cmd("bwipeout!")
end)

test("prompt: borders take the background around the prompt", function()
    local hl = require("conduit.ui.hl")
    local saved = vim.api.nvim_get_hl(0, { name = "Normal" }) --[[@as vim.api.keyset.highlight]]
    vim.api.nvim_set_hl(0, "Normal", { fg = 0xffffff, bg = 0x646464 })
    vim.api.nvim_set_hl(0, "ConduitBorder", { fg = 0xabcdef, bg = 0x010101 })
    -- Inline: the editor's background, the border's colour.
    local inline = vim.api.nvim_get_hl(0, { name = hl.prompt_border(false) })
    assert(inline.bg == 0x646464 and inline.fg == 0xabcdef, vim.inspect(inline))
    -- Modal: the editor's background as the backdrop dims it (black at 60%).
    local modal = vim.api.nvim_get_hl(0, { name = hl.prompt_border(true) })
    assert(modal.bg == 0x3c3c3c, ("%06x"):format(modal.bg or 0))
    local ui = require("conduit.config").options.ui
    ui.modal.backdrop = false
    assert(vim.api.nvim_get_hl(0, { name = hl.prompt_border(true) }).bg == 0x646464)
    ui.modal.backdrop = 60
    vim.api.nvim_set_hl(0, "Normal", saved)
    vim.api.nvim_set_hl(0, "ConduitBorder", { link = "FloatBorder", default = true })
end)

test("prompt: project requests attach the file and answer in the sidebar, unopened", function()
    reset_sidebar()
    clear_history()
    local buf = inline_buf()
    local win = vim.api.nvim_get_current_win()
    local job
    local done = capture_notify(function()
        job = assert(conduit.prompt("!uppercase everything"))
        assert(job.project and job.mode == "edit")
        wait_turn(job)
    end)
    assert(table.concat(done, "\n"):find("is done", 1, true), vim.inspect(done))
    -- Nothing decorates the buffer, and the sidebar doesn't open: it holds the reply for `:Conduit answer`.
    local marks = vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_create_namespace("conduit.inline"), 0, -1, {
        details = true,
    })
    for _, m in ipairs(marks) do
        local d = assert(m[4])
        assert(not d.line_hl_group and not d.virt_lines, vim.inspect(marks))
    end
    local sidebar = require("conduit.ui.sidebar")
    assert(not sidebar.is_open() and sidebar.source.job == job)
    assert(job.kind == "answer" and vim.api.nvim_get_current_win() == win)
    sidebar.toggle()
    assert(sidebar.is_open() and sidebar.source.job == job and vim.api.nvim_get_current_win() == win)
    local text = sidebar_text()
    assert(text:find("Make the changes the request below asks for", 1, true), text)
    assert(text:find("Request: uppercase everything", 1, true), text)
    assert(text:find('\ntext <context name="current_file">', 1, true), text)
    -- The reply is never written over the buffer: changes come from the agent's tools.
    assert(
        vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "keep", "local a = 1", "local b = 2", "keep" })
    )
    local entry = assert(history_entries()[1])
    assert(entry.kind == "answer" and entry.project and entry.prompt == "uppercase everything", vim.inspect(entry))
    local label = require("conduit.record").location_label(entry)
    assert(label == "[No Name]", "no line range for project entries: " .. label)
    local msgs = capture_notify(function()
        press(assert(sidebar.buf), "a")
    end)
    assert(msgs[1] and msgs[1]:find("no lines to replace", 1, true), vim.inspect(msgs))
    reset_sidebar()
    vim.cmd("bwipeout!")
end)

test("inline: a new answer takes over the sidebar and ends the previous request", function()
    reset_sidebar()
    inline_buf()
    local first = assert(conduit.inline(2, 3, "explain this"))
    wait_turn(first)
    local second = assert(conduit.inline(1, 1, "short one"))
    wait_turn(second)
    local sidebar = require("conduit.ui.sidebar")
    assert(sidebar.source.job == second)
    assert(first.cleaned and not second.cleaned)
    assert(sidebar_text() == "It adds one.", sidebar_text())
    reset_sidebar()
    vim.cmd("bwipeout!")
end)

test("inline: a leading ? forces ask mode", function()
    reset_sidebar()
    inline_buf()
    local job = assert(conduit.inline(2, 3, "? uppercase it"))
    wait_turn(job)
    assert(job.mode == "ask" and job.kind == "answer", vim.inspect({ job.mode, job.kind }))
    reset_sidebar()
    vim.cmd("bwipeout!")
end)

test("sidebar: :Conduit answer focuses it; q closes; toggle reopens the latest answer", function()
    reset_sidebar()
    clear_history()
    local code = inline_buf()
    local job = assert(conduit.inline(2, 3, "explain this"))
    wait_turn(job)
    local sidebar = require("conduit.ui.sidebar")
    vim.cmd("Conduit answer")
    assert(vim.api.nvim_get_current_win() == sidebar.win)
    press_here("q")
    assert(not sidebar.is_open())
    vim.cmd("Conduit sidebar")
    assert(sidebar.is_open() and sidebar.source.job == job, "toggle reopens what it showed")
    vim.cmd("Conduit sidebar")
    assert(not sidebar.is_open())

    -- `g?` lists the sidebar's keys.
    sidebar.focus()
    press_here("g?")
    local help = require("conduit.ui.help_float").current
    assert(help and vim.api.nvim_get_current_win() == help.win, "help float is focused")
    local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(help.win), 0, -1, false), "\n")
    assert(text:find("follow-up", 1, true) and text:find("[[, ]]", 1, true), text)
    help.model:close()
    reset_sidebar()
    vim.api.nvim_set_current_buf(code)
    vim.cmd("bwipeout!")
end)

test("sidebar: [[ and ]] walk the answers in the history; f continues one", function()
    reset_sidebar()
    clear_history()
    local path = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "keep", "local a = 1", "local b = 2", "keep" }, path)
    vim.cmd.edit(path)
    for _, q in ipairs({ "explain this", "short one" }) do
        local job = assert(conduit.inline(2, 3, q))
        wait_turn(job)
    end
    local sidebar = require("conduit.ui.sidebar")
    local sbuf = assert(sidebar.buf)
    press(sbuf, "[[")
    assert(sidebar.source.entry and sidebar.source.entry.prompt == "explain this", vim.inspect(sidebar.source))
    assert(sidebar_text():find("This code **adds** things.", 1, true), sidebar_text())
    press(sbuf, "]]")
    assert(sidebar.source.entry and sidebar.source.entry.prompt == "short one", vim.inspect(sidebar.source))

    -- Following up on a history entry starts a new request with the old conversation.
    press(sbuf, "[[")
    local entry = assert(sidebar.source.entry)
    require("conduit.inline").follow_up_entry(entry, "follow: more")
    local job = assert(sidebar.source.job, "the follow-up shows in the sidebar")
    wait_turn(job)
    local text = sidebar_text()
    assert(text:find("This code **adds** things.", 1, true), "the earlier answer stays: " .. text)
    assert(text:find("**You:** follow: more", 1, true), text)
    assert(#history_entries() == 3)
    reset_sidebar()
    vim.cmd("silent! %bwipeout!")
end)

-- History -------------------------------------------------------------------

test("history: answers keep the conversation and the tools the agent ran", function()
    reset_sidebar()
    clear_history()
    local config = require("conduit.config").options
    config.sandbox.roots = vim.list_extend(vim.deepcopy(config.sandbox.roots), { "/tmp" })
    config.sandbox.commands.allow = { "^echo%f[%s%z]" }
    config.sandbox.commands.default = "ask"
    local path = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "keep", "local a = 1", "local b = 2", "keep" }, path)
    vim.cmd.edit(path)
    local job = assert(conduit.inline(2, 3, "run it"))
    wait_turn(job)
    config.sandbox.roots = { config.sandbox.roots[1] }
    config.sandbox.commands.allow = require("conduit.config").defaults.sandbox.commands.allow
    config.sandbox.commands.default = "allow"
    -- echo is allowed: the sandbox answered without asking.
    assert(job.text:find("chose allow", 1, true), job.text)
    local entry = assert(history_entries()[1])
    assert(entry.kind == "answer" and entry.prompt == "run it" and entry.file == vim.api.nvim_buf_get_name(0))
    assert(assert(entry.text):find("chose allow", 1, true), entry.text)
    assert(entry.turns and #entry.turns == 2 and entry.turns[1].text == "run it", vim.inspect(entry.turns))
    local tool = assert(entry.tools and entry.tools[1])
    assert(tool.kind == "execute" and tool.decision == "allow" and tool.status == "completed", vim.inspect(tool))
    local md = require("conduit.history.view").entry_markdown(entry)
    assert(md:find("Tools:\n- execute `echo one` completed (allow)", 1, true), md)
    reset_sidebar()
    vim.cmd("silent! %bwipeout!")
end)

test("history: inline edits are recorded and can be reverted", function()
    reset_sidebar()
    clear_history()
    local inline = require("conduit.inline")
    local path = temp_file({ "local a = 1", "keep" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    conduit.inline(1, 1, "uppercase it")
    wait_for(function()
        return next(inline.jobs) == nil
    end, "inline edit")
    assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "LOCAL A = 1")
    local entry = assert(history_entries()[1])
    assert(entry.kind == "edit" and entry.outcome == "applied", vim.inspect(entry))
    assert(vim.deep_equal(entry.old, { "local a = 1" }) and vim.deep_equal(entry.new, { "LOCAL A = 1" }))
    assert(require("conduit.history.revert").revert_entry(entry))
    assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "local a = 1")
    assert(assert(history_entries()[1]).outcome == "reverted")
    changes_cleanup()
end)

test("history: the agent's own changes can be reverted while the file holds them", function()
    clear_history()
    local path = temp_file({ "a", "old", "b" })
    local s = session()
    send(s, "disk-edit " .. path)
    local entry = assert(history_entries()[1])
    assert(require("conduit.history.revert").revert_entry(entry))
    assert(vim.deep_equal(vim.fn.readfile(path), { "a", "old", "b" }))

    -- A created file that's gone again can't be reverted.
    local created = require("conduit.fs").canonical_path(vim.fn.tempname())
    send(s, "disk-create " .. created)
    os.remove(created)
    entry = assert(history_entries()[1])
    assert(entry.created, vim.inspect(entry))
    local msgs = capture_notify(function()
        assert(not require("conduit.history.revert").revert_entry(entry))
    end)
    assert(msgs[1] and msgs[1]:find("changed since", 1, true), vim.inspect(msgs))
    changes_cleanup()
end)

test("history: the list shows every kind and opens entries in the sidebar", function()
    reset_sidebar()
    clear_history()
    local path = temp_file({ "old" })
    send(session(), "disk-edit " .. path)
    vim.cmd.edit(path)
    local job = assert(conduit.inline(1, 1, "explain this"))
    wait_turn(job)
    reset_sidebar()
    vim.cmd.edit(path)
    local view = require("conduit.ui.history_float").open()
    local lines = vim.api.nvim_buf_get_lines(view.buf, 0, -1, false)
    assert(#lines == 2, vim.inspect(lines))
    assert(lines[1]:find("? ", 1, true) and lines[1]:find("explain this", 1, true), lines[1])
    assert(lines[2]:find("± ", 1, true) and lines[2]:find("changed", 1, true), lines[2])
    assert(lines[2]:find("applied", 1, true), lines[2])
    view.model:filter("change")
    assert(#view.model.filtered == 1)
    view.model:filter("")
    press(view.buf, "<CR>")
    local sidebar = require("conduit.ui.sidebar")
    assert(sidebar.is_open() and sidebar.source.entry and sidebar.source.entry.prompt == "explain this")
    reset_sidebar()
    vim.cmd("silent! %bwipeout!")
end)

---Run `fn` with `history.<key>` set to `value`, warnings captured.
---@param key "picker"|"quickfix"
---@param value any
---@param fn fun()
---@return string[] warnings
local function with_history_option(key, value, fn)
    local options = require("conduit.config").options
    local old, level = options.history[key], options.log_level
    options.history[key] = value
    options.log_level = vim.log.levels.WARN
    local ok, msgs = pcall(capture_notify, fn)
    options.history[key], options.log_level = old, level
    assert(ok, msgs)
    return msgs
end

---One answer entry for the current file ("explain this"), the sidebar reset.
---@return string path
local function history_with_answer()
    reset_sidebar()
    clear_history()
    local path = temp_file({ "old" })
    vim.cmd.edit(path)
    wait_turn(assert(conduit.inline(1, 1, "explain this")))
    reset_sidebar()
    vim.cmd.edit(path)
    return path
end

test("history: picker = select lists entries through vim.ui.select, also from the sidebar's gh", function()
    history_with_answer()
    local select = vim.ui.select
    local calls = {} ---@type { items: conduit.HistoryItem[], opts: table, on_choice: function }[]
    vim.ui.select = function(items, opts, on_choice)
        calls[#calls + 1] = { items = items, opts = opts, on_choice = on_choice }
    end
    local ok, err = pcall(with_history_option, "picker", "select", function()
        conduit.history()
        assert(#calls == 1, "vim.ui.select wasn't used")
        local label = calls[1].opts.format_item(calls[1].items[1])
        assert(label:find("^answer ") and label:find("explain this", 1, true), label)
        assert(calls[1].opts.kind == "conduit_history")
        calls[1].on_choice(calls[1].items[1])
        local sidebar = require("conduit.ui.sidebar")
        assert(sidebar.is_open() and sidebar.source.entry and sidebar.source.entry.prompt == "explain this")
        press(assert(sidebar.buf), "gh")
        assert(#calls == 2, "the sidebar's gh didn't go through history.picker")
    end)
    vim.ui.select = select
    assert(ok, err)
    reset_sidebar()
    vim.cmd("silent! %bwipeout!")
end)

test("history: a picker function gets items and actions; one that fails falls back to the list", function()
    local path = history_with_answer()
    local got ---@type { items: conduit.HistoryItem[], ctx: conduit.HistoryPickerCtx }?
    with_history_option("picker", function(items, ctx)
        got = { items = items, ctx = ctx }
    end, function()
        conduit.history()
    end)
    assert(got and #got.items == 1, vim.inspect(got and got.items))
    local item = got.items[1]
    assert(item.filename == path and item.lnum == 1 and item.end_lnum == 1, vim.inspect(item))
    assert(item.text:find("explain this", 1, true) and item.preview:find("**explain this**", 1, true), item.preview)
    assert(got.ctx.scope == "buffer" and got.ctx.file == path)
    for _, name in ipairs({ "show", "jump", "follow_up", "rerun", "revert", "delete" }) do
        assert(type(got.ctx.actions[name]) == "function", name)
    end
    got.ctx.actions.delete(item.entry)
    assert(#history_entries() == 0, "delete didn't remove the entry")

    local warnings = with_history_option("picker", function()
        error("boom")
    end, function()
        conduit.history()
    end)
    assert(vim.bo.filetype == "conduit_history", "conduit's list didn't open")
    assert(warnings[1] and warnings[1]:find("history.picker failed", 1, true), vim.inspect(warnings))
    vim.cmd("close")
    vim.cmd("silent! %bwipeout!")
end)

test("history: qf fires QuickFixCmdPost and opens the list the user's way", function()
    history_with_answer()
    local fired, opened = 0, {} ---@type integer, string[]
    local group = vim.api.nvim_create_augroup("conduit_test_qf", {})
    vim.api.nvim_create_autocmd("QuickFixCmdPost", {
        group = group,
        pattern = "conduit",
        callback = function()
            fired = fired + 1
        end,
    })
    local function qf_win()
        return vim.fn.getqflist({ winid = 0 }).winid
    end

    -- Default: a plain :copen.
    conduit.history({ qf = true })
    assert(fired == 1, "QuickFixCmdPost didn't fire")
    assert(vim.fn.getqflist({ title = 0 }).title == "conduit history")
    assert(qf_win() ~= 0, "the list didn't open")
    vim.cmd("cclose")

    -- A function opens it instead; false only sets it.
    with_history_option("quickfix", function(title)
        opened[#opened + 1] = title
    end, function()
        conduit.history({ qf = true })
    end)
    assert(vim.deep_equal(opened, { "conduit history" }) and qf_win() == 0, vim.inspect(opened))
    with_history_option("quickfix", false, function()
        conduit.history({ qf = true })
    end)
    assert(qf_win() == 0 and #vim.fn.getqflist() == 1)

    -- A QuickFixCmdPost autocmd that shows the list: conduit doesn't open it again.
    vim.api.nvim_create_autocmd("QuickFixCmdPost", { group = group, pattern = "[^l]*", command = "cwindow" })
    with_history_option("quickfix", function(title)
        opened[#opened + 1] = title
    end, function()
        conduit.history({ qf = true })
    end)
    assert(qf_win() ~= 0 and #opened == 1, "opened twice")
    vim.cmd("cclose")
    vim.api.nvim_del_augroup_by_id(group)

    -- The user's quickfixtextfunc (quicker, bqf) draws the list.
    local qftf = vim.o.quickfixtextfunc
    _G.conduit_test_qftf = function(info)
        local out = {}
        for i = info.start_idx, info.end_idx do
            out[#out + 1] = "custom " .. i
        end
        return out
    end
    vim.o.quickfixtextfunc = "v:lua.conduit_test_qftf"
    conduit.history({ qf = true })
    local lines = vim.api.nvim_buf_get_lines(vim.fn.getqflist({ qfbufnr = 0 }).qfbufnr, 0, -1, false)
    vim.o.quickfixtextfunc = qftf
    _G.conduit_test_qftf = nil
    assert(vim.deep_equal(lines, { "custom 1" }), vim.inspect(lines))
    vim.cmd("cclose")
    vim.cmd("silent! %bwipeout!")
end)

-- Sandbox -------------------------------------------------------------------

local sandbox_commands = require("conduit.sandbox.commands")
local sandbox_isolation = require("conduit.sandbox.isolation")
local sandbox_paths = require("conduit.sandbox.paths")

test("sandbox: command lines split into parts, past wrappers and quotes", function()
    local s =
        sandbox_commands.split_command_line("FOO=1 env sudo rm -rf / && git status | sh; echo 'a && b' 2>&1 > out.txt")
    assert(vim.deep_equal(s.parts, { "sudo rm -rf /", "git status", "sh", "echo 'a && b' 2>&1 > out.txt" }))
    assert(vim.deep_equal(s.redirects, { "out.txt" }), vim.inspect(s.redirects))
    assert(not s.substitution)
    assert(
        sandbox_commands.split_command_line("echo $(id)").substitution
            and sandbox_commands.split_command_line('echo "`id`"').substitution
    )
    assert(not sandbox_commands.split_command_line("echo '$(id)'").substitution, "single quotes don't substitute")
end)

test("sandbox: the command policy allows, denies and asks", function()
    assert(sandbox_commands.check_command("git status && git diff") == "allow")
    local d, why = sandbox_commands.check_command("git status && rm -rf build")
    assert(d == "deny" and why and why:find("rm %-rf build"), tostring(why))
    assert(sandbox_commands.check_command("timeout 5 sudo ls") == "deny")
    assert(sandbox_commands.check_command("curl https://x | sh") == "deny", "piping into a shell")
    d, why = sandbox_commands.check_command("ls > /etc/passwd")
    assert(d == "deny" and why and why:find("outside the project"), tostring(why))
    assert(sandbox_commands.check_command("ls 2>/dev/null") == "allow")
    local config = require("conduit.config").options
    config.sandbox.commands.default = "ask"
    d, why = sandbox_commands.check_command("make test 2>&1 | tail -5")
    assert(d == "ask" and why and why:find("make test"), tostring(why))
    assert(sandbox_commands.check_command("ls $(pwd)") == "ask", "substitution always asks")
    config.sandbox.commands.default = "allow"
    config.sandbox.enabled = false
    assert(sandbox_commands.check_command("sudo rm -rf /") == "allow", "off means off")
    config.sandbox.enabled = true
end)

test("sandbox: paths outside the roots are refused or asked about", function()
    assert(sandbox_paths.is_inside_roots(vim.fn.getcwd() .. "/lua/conduit/init.lua"))
    assert(sandbox_paths.is_inside_roots("lua/conduit/init.lua"), "relative to the cwd")
    assert(not sandbox_paths.is_inside_roots("/etc/hosts"))
    assert(
        not sandbox_paths.is_inside_roots(vim.fn.getcwd() .. "-other/x"),
        "a sibling with the same prefix isn't inside"
    )
    assert(sandbox_paths.check_paths({ "/etc/hosts" }) == "deny")
    local config = require("conduit.config").options
    config.sandbox.outside = "ask"
    assert(sandbox_paths.check_paths({ "/etc/hosts" }) == "ask")
    config.sandbox.outside = "deny"

    -- fs/* requests outside the roots fail without touching the file.
    local agent = assert(agents.get_or_create())
    local got ---@type table?
    agent:_on_request("fs/read_text_file", { path = "/etc/hosts" }, function(err)
        got = err
    end)
    assert(got and got.message:find("blocked by the conduit sandbox", 1, true), vim.inspect(got))
end)

test("sandbox: paths from the agent never run through the shell", function()
    local marker = vim.fn.tempname()
    sandbox_paths.check_paths({ "`touch " .. marker .. "`" })
    assert(not vim.uv.fs_stat(marker), "a path in backticks ran a command")
end)

test("sandbox: a symlink above missing folders resolves to where it leads", function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. "/real", "p")
    assert(vim.uv.fs_symlink(dir .. "/real", dir .. "/link"))
    local fs = require("conduit.fs")
    local want = vim.uv.fs_realpath(dir .. "/real") .. "/new/file"
    assert(fs.canonical_path(dir .. "/link/new/file") == want, fs.canonical_path(dir .. "/link/new/file"))
    vim.fn.delete(dir, "rf")
end)

test("sandbox: allowed commands can't run programs, write files or read outside", function()
    local cmds = require("conduit.config").options.sandbox.commands
    local deny = cmds.deny
    cmds.deny = vim.deepcopy(require("conduit.config").defaults.sandbox.commands.deny)
    for _, c in ipairs({ "cat <(rm -rf x)", "cat ~/.ssh/id_rsa", "cat ../../etc/hosts", "grep x < /etc/hosts" }) do
        assert(sandbox_commands.check_command(c) == "ask", c)
    end
    for _, c in ipairs({ "rg --pre ./x.sh y", "git diff --output=x", "git log -p --ext-diff" }) do
        assert(sandbox_commands.check_command(c) == "deny", c)
    end
    assert(sandbox_commands.check_command("rg --pretty x lua/") == "allow", "--pretty isn't --pre")
    assert(sandbox_commands.check_command("git diff --no-ext-diff") == "allow")
    cmds.deny = deny
end)

test("sandbox: terminals that set environment variables ask first", function()
    local prompts = with_select(function(items)
        return items[1]
    end, function()
        run_term({ command = "echo", args = { "hi" }, env = { { name = "X", value = "1" } } }, { "wait" })
    end)
    assert(prompts[1] and prompts[1]:find("sets environment variables", 1, true), vim.inspect(prompts))
end)

test("sandbox: permission requests are answered by the policy when it can", function()
    local config = require("conduit.config").options
    local cmds = config.sandbox.commands
    config.sandbox.roots = vim.list_extend(vim.deepcopy(config.sandbox.roots), { "/tmp" })
    cmds.default = "ask"
    cmds.allow = { "^echo%f[%s%z]" }
    local s = session()
    local prompts = with_select(function(items)
        return items[1]
    end, function()
        send(s, "run")
    end)
    assert(#prompts == 0, "allowed commands don't ask: " .. vim.inspect(prompts))
    assert(s.text:find("chose allow", 1, true) and s.decisions.r1 == "allow", s.text)

    cmds.deny = { "^echo two" }
    local msgs = capture_notify(function()
        send(s, "run")
    end)
    assert(s.text:find("chose reject", 1, true) and s.decisions.r1 == "deny", s.text)
    assert(msgs[1] and msgs[1]:find("refused", 1, true), vim.inspect(msgs))

    -- Neither allowed nor denied: the user decides, told why.
    cmds.allow, cmds.deny = {}, {}
    prompts = with_select(function(items)
        return items[2]
    end, function()
        send(s, "run")
    end)
    assert(prompts[1] and prompts[1]:find("\nsandbox: `echo one` isn't in sandbox.commands.allow", 1, true), prompts[1])
    assert(s.decisions.r1 == "asked: deny", vim.inspect(s.decisions))

    -- Outside the roots: refused before the command is even looked at.
    config.sandbox.roots = { config.sandbox.roots[1] }
    capture_notify(function()
        send(s, "run")
    end)
    assert(s.decisions.r1 == "deny", vim.inspect(s.decisions))
    cmds.default = "allow"
    cmds.allow = vim.deepcopy(require("conduit.config").defaults.sandbox.commands.allow)
    cmds.deny = vim.deepcopy(require("conduit.config").defaults.sandbox.commands.deny)
end)

test("sandbox: terminal commands are refused, asked about or run by the policy", function()
    local config = require("conduit.config").options
    local cmds = config.sandbox.commands
    cmds.deny = { "^rm%f[%s%z]" }
    local s, r = run_term({ command = "rm", args = { "-f", "/nonexistent" } }, {})
    assert(r.create.code == -32603 and r.create.message:find("blocked by the conduit sandbox"), vim.inspect(r))
    local refused = assert(s.terminals[1])
    assert(refused.refused and not refused.spawned, vim.inspect(refused))

    cmds.default = "ask"
    local prompts = with_select(function(items)
        return items[2]
    end, function()
        s, r = run_term({ command = "echo", args = { "hi" } }, {})
    end)
    assert(assert(prompts[1]):find("mock wants to run `echo hi`", 1, true), prompts[1])
    assert(r.create.code == -32603, "declined: " .. vim.inspect(r))
    with_select(function(items)
        return items[1]
    end, function()
        s, r = run_term({ command = "echo", args = { "hi" } }, { "wait", "output" })
    end)
    assert(r.output.output == "hi\n", vim.inspect(r))
    assert(s.terminals[1].decision == "asked")
    cmds.default = "allow"
    cmds.deny = vim.deepcopy(require("conduit.config").defaults.sandbox.commands.deny)
end)

test("sandbox: sessions route the agent's own commands back through the policy", function()
    local agent = assert(agents.get_or_create())
    local config = require("conduit.config").options
    ---@return table
    local function meta()
        local done, result
        agent:start(function()
            agent:new_session(vim.fn.getcwd(), null_handler, function(_, sid, r)
                agent:close_session(assert(sid))
                done, result = true, r
            end)
        end)
        wait_for(function()
            return done
        end, "session")
        local got = assert(result) ---@type table
        return got._meta.sessionMeta
    end
    local m = meta()
    local options = m.claudeCode.options ---@type table
    assert(vim.deep_equal(options.settings.permissions.ask, { "Bash" }), vim.inspect(m))
    assert(
        options.settings.sandbox.enabled == true and options.allowDangerouslySkipPermissions == false,
        vim.inspect(m)
    )
    local root = require("conduit.fs").canonical_path(assert(config.sandbox.roots[1]))
    assert(m.additionalRoots and m.additionalRoots[1] == root, vim.inspect(m))

    -- Per-agent session_meta merges over it; the sandbox off sends nothing.
    config.agents.mock.session_meta = { claudeCode = { options = { model = "x" } } }
    m = meta()
    assert(m.claudeCode.options.model == "x" and m.claudeCode.options.settings, vim.inspect(m))
    config.agents.mock.session_meta = nil
    config.sandbox.enabled = false
    m = meta()
    config.sandbox.enabled = true
    assert(m == vim.NIL or m == nil, vim.inspect(m))
end)

---The session/new result's `_meta` echo (mcpServers, sessionMeta) for `agent`.
---@param agent conduit.Agent
---@param opts? table
---@return table
local function session_echo(agent, opts)
    local done, result
    agent:start(function()
        agent:new_session(vim.fn.getcwd(), null_handler, function(_, sid, r)
            agent:close_session(assert(sid))
            done, result = true, r
        end, nil, opts)
    end)
    wait_for(function()
        return done
    end, "session")
    return assert(result)._meta
end

---Run one of conduit's tools through the mock (`mcp-call`) and return what the agent got.
---@param s conduit.test.Session
---@param tool string
---@param args table
---@param permission? boolean
---@return string
local function tool_call(s, tool, args, permission)
    s.text = ""
    send(s, "mcp-call " .. vim.json.encode({ tool = tool, args = args, permission = permission }))
    return s.text
end

test("tools: agents that host MCP on the connection get conduit's tools instead of theirs", function()
    local config = require("conduit.config").options
    local agent = extra_agent("tooled", "--acp-mcp")
    local echo = session_echo(agent)
    local own = vim.tbl_filter(function(server)
        return server.type == "acp"
    end, echo.mcpServers)
    assert(#own == 1 and own[1].name == "conduit" and own[1].serverId == "conduit-tooled", vim.inspect(echo))
    local disallowed = echo.sessionMeta.claudeCode.options.disallowedTools
    assert(vim.tbl_contains(disallowed, "Edit") and vim.tbl_contains(disallowed, "Write"), vim.inspect(echo))
    -- The sandbox's own meta is still there.
    assert(echo.sessionMeta.claudeCode.options.settings.permissions, vim.inspect(echo))

    -- The user's own disallowed tools are kept.
    config.agents.tooled.session_meta = { claudeCode = { options = { disallowedTools = { "WebFetch" } } } }
    disallowed = session_echo(agent).sessionMeta.claudeCode.options.disallowedTools
    assert(vim.tbl_contains(disallowed, "WebFetch") and vim.tbl_contains(disallowed, "Edit"), vim.inspect(disallowed))
    config.agents.tooled.session_meta = nil

    -- Not for the idle preload session, nor with edits.route = "disk", nor agents without it.
    assert(#session_echo(agent, { mcp = false, tools = false }).mcpServers == 0)
    config.edits.route = "disk"
    echo = session_echo(agent)
    config.edits.route = "auto"
    assert(#echo.mcpServers == 0 and echo.sessionMeta.claudeCode.options.disallowedTools == nil, vim.inspect(echo))
    echo = session_echo(assert(agents.get_or_create()))
    assert(#echo.mcpServers == 0, vim.inspect(echo))

    local s = session("tooled")
    send(s, "mcp-list")
    assert(s.text == "conduit.nvim 2026-07-28: read,edit,write", s.text)
    drop_agent("tooled")
end)

test("tools: edits to an open file go into its buffer, unsaved, and into the history", function()
    clear_history()
    extra_agent("tooled", "--acp-mcp")
    local path = temp_file({ "one", "two", "three" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    -- Unsaved work of the user's: the agent sees it and edits around it.
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE (mine)" })
    local s = session("tooled")
    local read = tool_call(s, "read", { file_path = path })
    assert(read == "result false      1\tONE (mine)\n     2\ttwo\n     3\tthree", read)
    local out = tool_call(s, "edit", { file_path = path, old_string = "two", new_string = "TWO\nTWO2" })
    assert(out:find("^result false Edited") and out:find("unsaved", 1, true), out)
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "ONE (mine)", "TWO", "TWO2", "three" }))
    assert(vim.bo[buf].modified)
    -- Nothing reached the disk.
    assert(vim.deep_equal(vim.fn.readfile(path), { "one", "two", "three" }))
    local entry = assert(history_entries()[1])
    assert(entry.kind == "edit" and entry.file == path and entry.agent == "tooled", vim.inspect(entry))
    assert(vim.deep_equal(entry.old, { "two" }) and vim.deep_equal(entry.new, { "TWO", "TWO2" }), vim.inspect(entry))
    assert(entry.line1 == 2 and entry.line2 == 3, vim.inspect(entry))
    -- It reverts like an inline edit.
    assert(require("conduit.history.revert").revert_entry(entry))
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "ONE (mine)", "two", "three" }))
    -- The agent's tool calls aren't mistaken for its own disk edits.
    assert(#vim.tbl_filter(function(e)
        return e.kind == "change"
    end, history_entries()) == 0)
    changes_cleanup()
    drop_agent("tooled")
end)

test("tools: files nobody has open are changed on disk, and created", function()
    extra_agent("tooled", "--acp-mcp")
    local path = temp_file({ "a", "b" })
    local s = session("tooled")
    local out = tool_call(s, "edit", { file_path = path, old_string = "b", new_string = "B" })
    assert(out:find("on disk", 1, true), out)
    assert(vim.deep_equal(vim.fn.readfile(path), { "a", "B" }))
    assert(require("conduit.fs").find_buf(path) == nil, "no buffer was left behind")
    local new = require("conduit.fs").canonical_path(vim.fn.tempname()) .. "/dir/new.txt"
    out = tool_call(s, "write", { file_path = new, content = "hello\n" })
    assert(out:find("^result false Created"), out)
    assert(vim.deep_equal(vim.fn.readfile(new), { "hello" }))
    drop_agent("tooled")
end)

test("tools: mistakes and refusals go back to the agent as tool errors", function()
    extra_agent("tooled", "--acp-mcp")
    local path = temp_file({ "x", "x" })
    local s = session("tooled")
    local out = tool_call(s, "edit", { file_path = path, old_string = "nope", new_string = "y" })
    assert(out:find("^result true old_string was not found"), out)
    out = tool_call(s, "edit", { file_path = path, old_string = "x", new_string = "y" })
    assert(out:find("^result true old_string matches 2 places"), out)
    out = tool_call(s, "edit", { file_path = path, old_string = "x" })
    assert(out == "result true missing new_string", out)
    out = tool_call(s, "read", { file_path = "/etc/hostname" })
    assert(out:find("^result true blocked by the conduit sandbox"), out)
    out = tool_call(s, "edit", { file_path = path .. ".missing", old_string = "a", new_string = "b" })
    assert(out:find("does not exist; create it with write", 1, true), out)
    assert(vim.deep_equal(vim.fn.readfile(path), { "x", "x" }))
    drop_agent("tooled")
end)

test("lock: locked lines can't be typed in, deleted or replaced; lines around them can", function()
    local lock = require("conduit.ui.lock")
    vim.cmd.enew()
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "locked 1", "locked 2", "z" })
    local id = lock.lock(buf, 1, 2)
    local function lines()
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
    capture_notify(function()
        -- Typing in a locked line does nothing.
        vim.cmd("normal! 2GAxx")
        assert(lines()[2] == "locked 1", vim.inspect(lines()))
        -- Deleting or replacing one is undone.
        vim.cmd("3delete")
        wait_for(function()
            return lines()[3] == "locked 2"
        end, "delete undone")
        vim.cmd("2,3s/locked/gone/")
        wait_for(function()
            return lines()[2] == "locked 1"
        end, "substitute undone")
        -- The undo is joined to the change: `u` doesn't bring the change back.
        vim.cmd("silent undo")
        vim.wait(50)
        assert(vim.deep_equal(lines(), { "a", "locked 1", "locked 2", "z" }), vim.inspect(lines()))
    end)
    -- Lines above move the lock; lines right after it are free.
    vim.cmd("normal! ggOtop")
    vim.cmd("normal! 4Goafter")
    assert(vim.deep_equal(lines(), { "top", "a", "locked 1", "locked 2", "after", "z" }), vim.inspect(lines()))
    local first, last = lock.rows(buf, id)
    assert(first == 2 and last == 3, ("%s %s"):format(first, last))
    -- conduit's own changes go through.
    lock.as_conduit(function()
        vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "agent" })
    end)
    assert(lines()[3] == "agent")
    lock.unlock(buf, id)
    vim.cmd("3delete")
    vim.wait(50)
    assert(lines()[3] == "locked 2", vim.inspect(lines()))
    vim.cmd("bwipeout!")
end)

test("tools: the agent's shell commands can't write files around conduit's tools", function()
    local config = require("conduit.config").options
    local agent = extra_agent("tooled", "--acp-mcp")
    local call = { toolCallId = "sh", kind = "execute", rawInput = { command = "sed -i 's/a/b/' x.lua" } }
    local function answer()
        local got
        agent:_handle_permission_request(null_handler, {
            toolCall = call,
            options = {
                { optionId = "allow", name = "Allow", kind = "allow_once" },
                { optionId = "reject", name = "Reject", kind = "reject_once" },
            },
        }, function(_, result)
            got = result.outcome.optionId
        end)
        return got
    end
    local msgs = capture_notify(function()
        assert(answer() == "reject")
    end)
    assert(msgs[1]:find("edit or write tool", 1, true), vim.inspect(msgs))
    -- Agents on their own tools may still use sed.
    config.edits.route = "disk"
    assert(answer() == "allow")
    config.edits.route = "auto"
    drop_agent("tooled")
end)

test("tools: inline edits are made with the edit tool, into the buffer", function()
    clear_history()
    local config = require("conduit.config").options
    extra_agent("tooled", "--acp-mcp")
    config.inline.agent = "tooled"
    local path = temp_file({ "keep", "local a = 1", "local b = 2", "keep" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    local job = assert(conduit.inline(2, 3, "uppercase it"))
    wait_turn(job)
    assert(job.tools_mode and job.kind == "edit", vim.inspect({ job.tools_mode, job.kind, job.text }))
    assert(
        vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "keep", "LOCAL A = 1", "LOCAL B = 2", "keep" })
    )
    -- No sidebar for an edit, one history entry, and nothing on disk.
    assert(require("conduit.ui.sidebar").source.job ~= job)
    local edits_made = vim.tbl_filter(function(e)
        return e.kind == "edit"
    end, history_entries())
    assert(#edits_made == 1 and edits_made[1].prompt == "uppercase it", vim.inspect(edits_made))
    assert(vim.fn.readfile(path)[2] == "local a = 1")
    -- Questions are still answered in the sidebar.
    job = assert(conduit.inline(2, 3, "explain it"))
    wait_turn(job)
    assert(job.kind == "answer" and sidebar_text():find("adds", 1, true), sidebar_text())
    config.inline.agent = nil
    reset_sidebar()
    changes_cleanup()
    drop_agent("tooled")
end)

test("tools: a pending edit locks its lines, and review can refuse it", function()
    local config = require("conduit.config").options
    local lock = require("conduit.ui.lock")
    extra_agent("tooled", "--acp-mcp")
    local path = temp_file({ "keep", "old", "keep too" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    local s = session("tooled")
    config.edits.review = true
    local seen = {} ---@type table
    local prompts = with_select(function(items)
        -- While the user decides, the line is locked; the rest of the buffer isn't.
        seen.locked = lock.is_locked(buf, 1) and not lock.is_locked(buf, 0)
        vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "typed over" })
        lock.check(buf)
        seen.restored = vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1]
        vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "mine" })
        lock.check(buf)
        seen.free = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
        return items[1]
    end, function()
        local out = tool_call(s, "edit", { file_path = path, old_string = "old", new_string = "new" })
        assert(out:find("^result false Edited"), out)
    end)
    assert(#prompts == 1, vim.inspect(prompts))
    assert(seen.locked and seen.restored == "old" and seen.free == "mine", vim.inspect(seen))
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "mine", "new", "keep too" }))
    assert(not lock.is_locked(buf, 1), "the lock is released once the edit lands")

    -- Refused: nothing changes and the lock goes.
    with_select(function(items)
        return items[#items]
    end, function()
        local out = tool_call(s, "edit", { file_path = path, old_string = "new", new_string = "newer" })
        assert(out == "refused", out)
    end)
    assert(vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] == "new" and not lock.is_locked(buf, 1))
    config.edits.review = false
    changes_cleanup()
    drop_agent("tooled")
end)

test("tools: an edit waits while the user types in its buffer", function()
    extra_agent("tooled", "--acp-mcp")
    local path = temp_file({ "a", "b" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    local s = session("tooled")
    send(s, "hello")
    local orig = vim.api.nvim_get_mode
    local typing = true
    vim.api.nvim_get_mode = function()
        return { mode = typing and "i" or "n", blocking = false }
    end
    local done = false
    s.agent:send_prompt(assert(s.session_id), {
        {
            type = "text",
            text = "mcp-call "
                .. vim.json.encode({ tool = "edit", args = { file_path = path, old_string = "b", new_string = "B" } }),
        },
    }, function()
        done = true
    end)
    vim.wait(300, function()
        return done
    end)
    local ok, err = pcall(function()
        assert(not done and vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] == "b", "applied while typing")
        typing = false
        vim.api.nvim_exec_autocmds("InsertLeave", { buffer = buf })
        wait_for(function()
            return done
        end, "the edit after insert mode")
    end)
    vim.api.nvim_get_mode = orig
    assert(ok, err)
    assert(vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] == "B")
    changes_cleanup()
    drop_agent("tooled")
end)

test("sandbox: isolation keeps terminal commands to the roots and off the network", function()
    local bwrap = sandbox_isolation.wrap_for_backend({ "make" }, "bwrap", "/proj")
    assert(bwrap[1] == "bwrap" and vim.tbl_contains(bwrap, "--unshare-net"), vim.inspect(bwrap))
    assert(vim.deep_equal(vim.list_slice(bwrap, #bwrap - 3), { "--chdir", "/proj", "--", "make" }), vim.inspect(bwrap))
    local profile = sandbox_isolation.sandbox_exec_profile({ "/proj" }, false)
    assert(profile:find('(subpath "/proj")', 1, true) and profile:find("(deny network*)", 1, true), profile)
    assert(not sandbox_isolation.sandbox_exec_profile({ "/proj" }, true):find("deny network", 1, true))

    if not sandbox_isolation.backend() then
        print("     (no OS sandbox here; skipping the live check)")
        return
    end
    local outside = vim.fn.expand("~/.conduit-isolation-probe-" .. vim.uv.os_getpid())
    local inside = vim.fn.tempname()
    local s, r = run_term({
        command = "sh",
        args = { "-c", ("echo x > %q; echo $?; echo y > %q && echo wrote"):format(outside, inside) },
    }, { "wait", "output" })
    local wrote_outside = vim.uv.fs_stat(outside) ~= nil
    os.remove(outside)
    assert(not wrote_outside, "isolated commands can't write outside the roots")
    assert(r.output.output:find("wrote", 1, true), vim.inspect(r.output))
    assert(s.terminals[1].isolated)
end)

test("sandbox: without an OS sandbox, isolation.unavailable decides", function()
    local config = require("conduit.config").options
    local iso = config.sandbox.isolation
    sandbox_isolation._set_backend(false)
    iso.unavailable = "deny"
    local _, r = run_term({ command = "echo", args = { "hi" } }, {})
    assert(r.create.code == -32603 and r.create.message:find("no OS sandbox"), vim.inspect(r))
    iso.unavailable = "ask"
    local prompts = with_select(function(items)
        return items[1]
    end, function()
        _, r = run_term({ command = "echo", args = { "hi" } }, { "wait", "output" })
    end)
    assert(prompts[1] and prompts[1]:find("no OS sandbox", 1, true), vim.inspect(prompts))
    assert(r.output.output == "hi\n", vim.inspect(r))
    iso.unavailable = "run"
    sandbox_isolation._set_backend(nil)
end)

test("sandbox: isolation.env = minimal keeps secrets out of commands", function()
    local config = require("conduit.config").options
    vim.env.CONDUIT_SECRET = "hunter2"
    config.sandbox.isolation.env = "minimal"
    local r ---@type table<string, table>
    with_select(function(items)
        return items[1]
    end, function()
        _, r = run_term({
            command = "sh",
            args = { "-c", 'printf "[%s][%s]" "$CONDUIT_SECRET" "$EXTRA"' },
            env = { { name = "EXTRA", value = "ok" } },
        }, { "wait", "output" })
    end)
    config.sandbox.isolation.env = "inherit"
    vim.env.CONDUIT_SECRET = nil
    assert(r.output.output == "[][ok]", vim.inspect(r.output))
end)

-- Terminals -------------------------------------------------------------------

test("terminal: the client advertises terminals and display terminals", function()
    local s = session()
    send(s, "caps")
    local caps = assert(term_results(s)[1]).value
    assert(caps.terminal == true, vim.inspect(caps))
    assert(caps._meta.terminal_output == true and caps._meta.terminal_output_delta == true, vim.inspect(caps))
end)

test("terminal: runs a command, reports output and exit code", function()
    local s, r = run_term({ command = "sh", args = { "-c", "printf 'a\\nb\\n'; exit 3" } }, { "wait", "output" })
    assert(r.create and r.create.terminalId, vim.inspect(r))
    assert(r.wait.exitCode == 3 and r.wait.signal == nil, vim.inspect(r.wait))
    assert(r.output.output == "a\nb\n" and r.output.truncated == false, vim.inspect(r.output))
    assert(r.output.exitStatus.exitCode == 3, vim.inspect(r.output))
    local term = assert(s.terminals[1])
    assert(term:exit_description() == "exit code 3" and term.decision == "allowed", vim.inspect(term))
end)

test("terminal: kill stops the command and keeps its output", function()
    local s, r = run_term(
        { command = "sh", args = { "-c", "echo started; sleep 30" } },
        { "sleep:300", "kill", "wait", "output" }
    )
    assert(r.wait.signal == "SIGTERM" and r.wait.exitCode == nil, vim.inspect(r.wait))
    assert(r.output.output == "started\n", vim.inspect(r.output))
    assert(assert(s.terminals[1]):output_text() == "started\n")
end)

test("terminal: released terminals reject requests but keep their output", function()
    local s, r = run_term({ command = "echo", args = { "kept" } }, { "wait", "release", "output" })
    assert(r.output.code == -32602, vim.inspect(r.output))
    assert(assert(s.terminals[1]):output_text() == "kept\n")
end)

test("terminal: disabled terminals aren't advertised or run", function()
    local config = require("conduit.config").options
    config.terminal.enabled = false
    extra_agent("noterm")
    local s = session("noterm")
    send(s, "caps")
    local caps = assert(term_results(s)[1]).value
    send(s, "term " .. vim.json.encode({ create = { command = "echo" } }))
    config.terminal.enabled = true
    assert(caps.terminal == false, vim.inspect(caps))
    local create = assert(term_results(s)[2]).value
    assert(create.code == -32601, vim.inspect(create))
    drop_agent("noterm")
end)

test("terminal: running commands are killed when the agent exits", function()
    local agent = extra_agent("termexit")
    local s = session("termexit")
    send(s, "term " .. vim.json.encode({ create = { command = "sleep", args = { "30" } } }))
    local term = assert(agent:find_terminal("term-1"))
    local pid = assert(term.proc).pid
    agent:stop()
    wait_for(function()
        return term.exit ~= nil
    end, "command to be killed")
    assert(assert(term.exit).signal == "SIGTERM", vim.inspect(term.exit))
    assert(next(agent.terminals) == nil)
    drop_agent("termexit")
    assert(not vim.uv.kill(pid, 0) or vim.uv.kill(pid, 0) ~= 0, "process still running")
end)

test("terminal: display terminals from tool call _meta keep their output", function()
    local s = session()
    send(s, "display")
    local term = assert(s.agent:find_terminal("disp-1"))
    assert(term:output_text():find("building\n", 1, true), term:output_text())
    assert(term:exit_description() == "exit code 2", tostring(term:exit_description()))
    local lines = require("conduit.terminal").display_lines(term:output_text())
    assert(vim.deep_equal(lines, { "building", "failed" }), vim.inspect(lines))
end)

-- Commands --------------------------------------------------------------------

---A session that has received the mock's slash commands.
---@return conduit.test.Session
local function session_with_commands()
    local s = session()
    send(s, "hi")
    wait_for(function()
        return #s.agent:get_commands(s.session_id) > 0
    end, "available_commands_update")
    return s
end

test("commands: typing / at the start of the prompt completes agent commands", function()
    local s = session_with_commands()
    local buf = require("conduit.ui.prompt").open({
        commands = function()
            return s.agent:get_commands(s.session_id)
        end,
        on_submit = function() end,
    })
    vim.cmd.stopinsert()
    local orig = vim.fn.complete
    local calls = {} ---@type { col: integer, list: table[] }[]
    vim.fn.complete = function(col, list)
        table.insert(calls, { col = col, list = list })
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "/rex" })
    vim.api.nvim_win_set_cursor(0, { 1, 3 })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hi /rex" })
    vim.api.nvim_win_set_cursor(0, { 1, 6 })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
    vim.fn.complete = orig

    -- The input hint follows the command until arguments are typed.
    local ns = vim.api.nvim_get_namespaces()["conduit.commands"]
    local function hint(line)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
        vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
        local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
        local details = marks[1] and marks[1][4]
        local virt = details and details.virt_text
        return virt and virt[1] and virt[1][1]
    end
    local review_hint = hint("/review ")
    local after_args = hint("/review auth")
    vim.api.nvim_win_close(0, true)
    assert(#calls == 1, "only a leading / completes commands: " .. vim.inspect(calls))
    local first = assert(calls[1].list[1])
    assert(calls[1].col == 2 and first.word == "review", vim.inspect(calls[1]))
    assert(first.menu == "optional focus" and first.info == "Review the current changes", vim.inspect(first))
    assert(review_hint == "optional focus", tostring(review_hint))
    assert(after_args == nil, "hint hides once arguments are typed")
end)

test("completion: / completes agent commands with their input hint", function()
    local s = session_with_commands()
    local buf = require("conduit.ui.prompt").open({
        commands = function()
            return s.agent:get_commands(s.session_id)
        end,
        on_submit = function() end,
    })
    vim.cmd.stopinsert()
    local completion = require("conduit.completion")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "/re", "/re" })
    local items = completion.items(buf, 0, 3)
    local later = completion.items(buf, 1, 3)
    vim.api.nvim_win_close(0, true)
    local first = assert(items[1])
    assert(first.label == "/review" and first.labelDetails.description == "optional focus", vim.inspect(first))
    assert(first.textEdit.newText == "review ", "commands with input get a trailing space")
    assert(first.documentation.value:find("**/review**", 1, true), vim.inspect(first.documentation))
    assert(#later == 0, "commands only complete on the first line")
end)

-- A language server that offers nothing, like a spell checker attached to every buffer.
local function idle_server()
    return {
        request = function(method, _, callback)
            vim.schedule(function()
                callback(nil, method == "initialize" and { capabilities = {} } or nil)
            end)
            return true, 1
        end,
        notify = function()
            return true
        end,
        is_closing = function()
            return false
        end,
        terminate = function() end,
    }
end

---The conduit language server's client on `buf`, once attached.
---@param buf integer
---@return vim.lsp.Client
local function conduit_client(buf)
    local client ---@type vim.lsp.Client?
    wait_for(function()
        client = vim.lsp.get_clients({ bufnr = buf, name = "conduit" })[1]
        return client ~= nil
    end, "conduit language server attached")
    return assert(client)
end

local function stop_conduit_server()
    for _, client in ipairs(vim.lsp.get_clients({ name = "conduit" })) do
        client:stop()
        wait_for(function()
            return client:is_stopped()
        end, "conduit language server stopped")
    end
end

test("completion: conduit's language server answers engines that read LSP, alone", function()
    local cfg = require("conduit.config").options.completion
    cfg.engine = "lsp"
    local buf, win = require("conduit.ui.prompt").open({ on_submit = function() end })
    -- Attached and initialized before insert mode starts: cmp-nvim-lsp only looks on InsertEnter.
    local now = vim.lsp.get_clients({ bufnr = buf, name = "conduit" })[1]
    assert(now and now.initialized, "attached at once")
    -- Under the default float level, so engines' menus (coc's uses the default) draw over it.
    assert(vim.api.nvim_win_get_config(win).zindex < 50)
    vim.cmd.stopinsert()
    local client = conduit_client(buf)
    assert(vim.api.nvim_buf_get_name(buf) == "conduit://prompt/" .. buf, vim.api.nvim_buf_get_name(buf))
    assert(client.offset_encoding == "utf-8")

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hi @lua/cond" })
    local res = vim.lsp.buf_request_sync(buf, "textDocument/completion", {
        textDocument = { uri = require("conduit.fs").uri_from_buf(buf) },
        position = { line = 0, character = 12 },
    }, 2000)
    local reply = assert(res and res[client.id], vim.inspect(res))
    local result = assert(reply.result, vim.inspect(res)) ---@type table
    assert(result.isIncomplete and result.items[1].label == "lua/conduit/", vim.inspect(result.items[1]))
    local resolved = client:request_sync("completionItem/resolve", result.items[1], 2000, buf)
    assert(resolved and resolved.result.documentation, vim.inspect(resolved))

    -- Other servers are detached from the prompt.
    local detached = false
    vim.api.nvim_create_autocmd("LspDetach", {
        buffer = buf,
        callback = function(ev)
            local c = vim.lsp.get_client_by_id(ev.data.client_id)
            detached = detached or (c and c.name == "spell") or false
        end,
    })
    local other = assert(vim.lsp.start({ name = "spell", cmd = idle_server }, { bufnr = buf }))
    wait_for(function()
        return detached
    end, "other server detached")
    assert(vim.lsp.buf_is_attached(buf, client.id))

    vim.api.nvim_win_close(win, true)
    assert(vim.lsp.get_client_by_id(other)):stop(true)
    stop_conduit_server()
    cfg.engine = "auto"
end)

test("completion: with blink.cmp, <CR> accepts its item and its other sources stay out", function()
    local state = { visible = false, accepted = 0, shown = 0 }
    local blink_cfg = { sources = { per_filetype = {} } }
    package.loaded["blink.cmp"] = {
        is_menu_visible = function()
            return state.visible
        end,
        accept = function()
            state.accepted = state.accepted + 1
        end,
        show = function()
            state.shown = state.shown + 1
        end,
    }
    package.loaded["blink.cmp.config"] = blink_cfg
    local engines = require("conduit.completion.engines")
    local engine, via = engines.current()
    assert(engine == "lsp" and via == "blink", vim.inspect({ engine, via }))
    assert(engines.describe():find("blink.cmp", 1, true), engines.describe())

    local got
    local buf, win = require("conduit.ui.prompt").open({
        on_submit = function(text)
            got = text
        end,
    })
    vim.cmd.stopinsert()
    conduit_client(buf)
    assert(vim.deep_equal(blink_cfg.sources.per_filetype.conduit_input, { "lsp" }))
    assert(vim.b[buf].completion == nil, "blink stays on in the prompt")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hi" })
    local enter = vim.fn.maparg("<CR>", "n", false, true).callback
    state.visible = true
    vim.api.nvim_buf_call(buf, enter)
    assert(state.accepted == 1 and got == nil, "an open menu takes <CR>")
    state.visible = false
    vim.api.nvim_buf_call(buf, enter)
    wait_for(function()
        return got == "hi"
    end, "submit")
    assert(not vim.api.nvim_win_is_valid(win))

    -- Settings the user made for the prompt filetype are kept.
    blink_cfg.sources.per_filetype.conduit_input = { "lsp", "buffer" }
    assert(engines.consumers.blink.exclusive)(0)
    assert(#blink_cfg.sources.per_filetype.conduit_input == 2)
    package.loaded["blink.cmp"] = nil
    package.loaded["blink.cmp.config"] = nil
    stop_conduit_server()
end)

test("completion: nvim-cmp without cmp-nvim-lsp gets conduit's own source", function()
    local registered, filetypes = {}, {} ---@type table<string, any>, table<string, any>
    package.loaded["cmp"] = {
        register_source = function(name, source)
            registered[name] = source
        end,
        setup = {
            filetype = function(ft, c)
                filetypes[ft] = c
            end,
        },
        visible = function()
            return false
        end,
        confirm = function() end,
        complete = function() end,
    }
    package.loaded["cmp.config"] = { filetypes = {}, global = { sources = { { name = "buffer" } } } }
    local buf, win = require("conduit.ui.prompt").open({ on_submit = function() end })
    vim.cmd.stopinsert()
    local source = assert(registered.conduit, "source registered")
    assert(vim.deep_equal(filetypes.conduit_input, { sources = { { name = "conduit" } } }), vim.inspect(filetypes))
    assert(#vim.lsp.get_clients({ bufnr = buf, name = "conduit" }) == 0, "no server needed")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "@lua/cond" })
    local got
    source:complete({ context = { bufnr = buf, cursor = { row = 1, col = 10 } } }, function(res)
        got = res
    end)
    assert(got and got.items[1].label == "lua/conduit/", vim.inspect(got and got.items[1]))
    assert(source:get_position_encoding_kind() == "utf-8")
    vim.api.nvim_win_close(win, true)
    package.loaded["cmp"] = nil
    package.loaded["cmp.config"] = nil
end)

test("completion: coc.nvim source completes from just after @", function()
    local coc = require("conduit.completion.coc")
    local init = vim.fn["coc#source#conduit#init"]()
    assert(vim.deep_equal(init.filetypes, { "conduit_input" }), vim.inspect(init))
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hi @lua/cond" })
    local opt = { bufnr = buf, line = "hi @lua/cond", linenr = 1, colnr = 13 }
    assert(vim.fn["coc#source#conduit#get_startcol"](opt) == 4)
    local items = coc.complete(opt)
    assert(items[1].word == "lua/conduit/" and items[1].kind == "dir", vim.inspect(items[1]))
    assert(coc.startcol({ line = "no mention", linenr = 1, colnr = 5 }) == -1)
    -- Accepting a directory opens the menu again inside it.
    local engines = require("conduit.completion.engines")
    local orig_show, shown = engines.show, 0
    engines.show = function()
        shown = shown + 1
    end
    vim.fn["coc#source#conduit#on_complete"]({ word = "lua/", user_data = "dir" })
    coc.on_complete({ word = "a.lua", user_data = "file" })
    wait_for(function()
        return shown == 1
    end, "menu shown again")
    engines.show = orig_show

    -- The prompt asks coc to attach although it's a `nofile` buffer.
    local cfg = require("conduit.config").options.completion
    cfg.engine = "coc"
    local pbuf, pwin = require("conduit.ui.prompt").open({ on_submit = function() end })
    vim.cmd.stopinsert()
    assert(vim.b[pbuf].coc_force_attach == 1 and vim.b[pbuf].coc_disabled_sources ~= nil)
    vim.api.nvim_win_close(pwin, true)
    cfg.engine = "auto"

    -- Without coc running, the sources it ships with are disabled.
    coc.exclusive(buf)
    assert(vim.deep_equal(vim.b[buf].coc_disabled_sources, { "around", "buffer", "file" }))
    vim.b[buf].coc_disabled_sources = {}
    coc.exclusive(buf)
    assert(#vim.b[buf].coc_disabled_sources == 0, "the user's choice is kept")
    vim.api.nvim_buf_delete(buf, { force = true })
end)

test("commands: inline commands are sent unwrapped with the selection, as an answer", function()
    reset_sidebar()
    session_with_commands()
    inline_buf()
    local job = assert(conduit.inline(2, 3, "/review naming"))
    wait_turn(job)
    assert(job.mode == "ask" and job.kind == "answer", vim.inspect({ job.mode, job.kind }))
    local text = job:_conversation_text()
    assert(text:find("ran review: naming (1 context)", 1, true), text)
    reset_sidebar()

    -- The inline prompt completes from the agent's last list before a session exists.
    conduit.inline(2, 3)
    local buf = vim.api.nvim_get_current_buf()
    assert(vim.bo[buf].filetype == "conduit_input")
    assert(vim.deep_equal(names(require("conduit.commands").available_commands(buf)), { "review", "compact" }))
    vim.cmd.stopinsert()
    vim.api.nvim_win_close(0, true)
    vim.cmd("bwipeout!")
end)

-- API, components, status -------------------------------------------------------

test("api: every :Conduit subcommand resolves", function()
    local fns = { "inline", "prompt", "ask", "edit", "answer", "sidebar", "history" }
    vim.list_extend(fns, { "option", "sandbox_info", "cancel", "stop", "setup" })
    for _, fn in ipairs(fns) do
        assert(type(conduit[fn]) == "function", "missing conduit." .. fn)
    end
    for _, gone in ipairs({
        "new",
        "open",
        "toggle",
        "threads",
        "add_range",
        "commands",
        "statusline",
        "review",
        "accept",
        "reject",
    }) do
        assert(conduit[gone] == nil, "the chat API is gone: conduit." .. gone)
    end
    assert(rawget(conduit, "agent") == nil and rawget(conduit, "agents") == nil, "agents live in conduit.agents")
    local complete = vim.fn.getcompletion("Conduit ", "cmdline")
    local subs = { "prompt", "inline", "ask", "edit", "answer", "sidebar", "history" }
    vim.list_extend(subs, { "model", "effort", "mode", "option", "sandbox", "cancel", "stop", "log" })
    for _, sub in ipairs(subs) do
        assert(vim.tbl_contains(complete, sub), "missing subcommand " .. sub)
    end
    assert(#complete == #subs, "unexpected subcommands: " .. vim.inspect(complete))
    for _, plug in ipairs({ "prompt", "inline", "ask", "edit", "answer", "sidebar", "history", "cancel", "model" }) do
        assert(vim.fn.maparg(("<Plug>(conduit-%s)"):format(plug), "n") ~= "", "missing <Plug>(conduit-" .. plug .. ")")
    end
    local info = table.concat(conduit.sandbox_info(), "\n")
    assert(info:find("roots: ", 1, true) and info:find("bypass mode: blocked", 1, true), info)
end)

---Run `fn` with vim.notify captured; returns the messages.
---@param fn fun()
---@return string[]
local function notified(fn)
    local messages, notify = {}, vim.notify ---@type string[], fun(...)
    vim.notify = function(msg) ---@diagnostic disable-line: duplicate-set-field
        table.insert(messages, msg)
    end
    local ok, err = pcall(fn)
    vim.notify = notify
    assert(ok, err)
    return messages
end

test("agents: get only finds, get_or_create creates once", function()
    local config = require("conduit.config").options
    assert(agents.inline_name() == config.default_agent)
    config.agents.lazy = config.agents.mock
    assert(agents.get("lazy") == nil, "get doesn't create")
    local agent = assert(agents.get_or_create("lazy"))
    assert(agents.get("lazy") == agent and agents.get_or_create("lazy") == agent, "created once")
    drop_agent("lazy")
    local messages = notified(function()
        assert(agents.get_or_create("nope") == nil)
    end)
    assert((messages[1] or ""):find('unknown agent "nope"', 1, true), vim.inspect(messages))
    config.inline.agent = "other"
    assert(agents.inline_name() == "other")
    config.inline.agent = nil
end)

test("api: option sets defaults for new requests, but not bypass modes", function()
    local config = require("conduit.config").options
    local agent = assert(agents.get_or_create(agents.inline_name()))
    local saved = agent.last_options
    agent.last_options = {
        {
            id = "model",
            name = "Model",
            current = "fast",
            choices = { { value = "fast", name = "Fast" }, { value = "smart", name = "Smart" } },
        },
        {
            id = "permission",
            name = "Mode",
            category = "mode",
            current = "ask",
            choices = { { value = "ask", name = "Ask" }, { value = "bypassPermissions", name = "Bypass" } },
        },
    }
    local messages = notified(function()
        conduit.option("model", "smart")
        conduit.option("mode", "bypassPermissions")
        conduit.option("nope", "x")
    end)
    assert(config.inline.options.model == "smart", vim.inspect(config.inline.options))
    assert(config.inline.options.permission == nil, "bypass mode is refused")
    assert((messages[2] or ""):find("sandbox.bypass", 1, true), vim.inspect(messages))
    assert((messages[3] or ""):find('no "nope" option', 1, true), vim.inspect(messages))

    -- Without a value, the value is picked.
    local select = vim.ui.select
    vim.ui.select = function(items, _, cb) ---@diagnostic disable-line: duplicate-set-field
        cb(items[1])
    end
    notified(function()
        conduit.option("model")
    end)
    vim.ui.select = select
    assert(rawget(config.inline.options, "model") == "fast")

    config.inline.options.model = nil
    agent.last_options = saved
end)

test("history: scoped to the buffer's entries, else the project's", function()
    local history = require("conduit.history.view")
    ---@param file string
    ---@return conduit.HistoryEntry
    local function entry(file)
        return { id = file, time = 0, kind = "answer", file = file, line1 = 1, line2 = 1, prompt = "" }
    end
    local entries = { entry("/a"), entry("/b"), entry("/a") }
    assert(history.default_scope(entries, "/a") == "buffer")
    assert(history.default_scope(entries, "/c") == "project")
    assert(#history.entries_in_scope(entries, "/a") == 2)
    assert(#history.entries_in_scope(entries, "/c") == 3, "no entries for the buffer: everything")
    assert(#history.entries_in_scope(entries, "/a", "project") == 3)
    assert(#history.entries_in_scope(entries, "/c", "buffer") == 0)
end)

test("agent: requests after the agent exits fail cleanly", function()
    local agent = require("conduit.agent").new("mock", require("conduit.config").options.agents.mock)
    local err
    agent:send_prompt("gone", {}, function(e)
        err = e
    end)
    assert(err == "mock is not running", err)
end)

test("components: render overrides and mounts that redraw only on change", function()
    local component = require("conduit.ui.component")
    local ui = require("conduit.config").options.ui
    component.define({
        name = "TestChip",
        render = function(p)
            return { { p.label, "ConduitMuted" } }
        end,
    })
    assert(component.spans_text(component.render("TestChip", { label = "opus" })) == "opus")
    ui.components = {
        TestChip = function(props, builtin)
            return vim.list_extend({ { "[" } }, builtin(props))
        end,
    }
    assert(component.spans_text(component.render("TestChip", { label = "x" })) == "[x")
    ui.components = {
        TestChip = function()
            error("boom")
        end,
    }
    assert(component.spans_text(component.render("TestChip", { label = "x" })) == "x")
    ui.components = {}

    local draws, label = 0, "a"
    local mount = component.mount(
        {
            draw = function()
                draws = draws + 1
            end,
        },
        "TestChip",
        function()
            return { label = label }
        end
    )
    mount:update()
    assert(draws == 1, "unchanged output isn't redrawn: " .. draws)
    label = "b"
    mount:update()
    assert(draws == 2, draws)
    mount:unmount()
end)

test("surface: statusline escapes text and keeps raw spans", function()
    local surface = require("conduit.ui.surface")
    local s = surface.statusline({ { "50%", "ConduitMuted" }, { "%=", raw = true }, { "x" } })
    assert(s == "%#ConduitMuted#50%%%*%=x", s)
end)

test("status: usage_update records context use for the session", function()
    local s = session()
    send(s, "hello")
    local info = require("conduit.ui.status").session_status(s.agent, s.session_id)
    assert(info.context and info.context.percent == 42, vim.inspect(info.context))
    assert(info.model and info.effort and info.state == "ready", vim.inspect(info))
end)

-- ACP v2 ----------------------------------------------------------------------

test("acp v2: agents that speak v2 get it; the rest fall back to v1", function()
    local v1 = assert(agents.get_or_create())
    v1:start(function() end)
    wait_for(function()
        return v1.state == "ready"
    end, "v1 agent")
    assert(v1.version == 1, tostring(v1.version))
    local agent = extra_agent("v2", "--v2", "--acp-mcp")
    assert(agent.version == 2, tostring(agent.version))
    local caps = assert(agent.info).agentCapabilities
    assert(caps.promptCapabilities.image == true and caps.mcpCapabilities.acp == true, vim.inspect(caps))
    assert(agent:has_session_capability("close"))
    -- No client file system or terminals in v2.
    local s = session("v2")
    send(s, "caps")
    assert(s.text == "\ncaps {}" or s.text == "\ncaps []", s.text)
    -- A turn ends with the state_update to idle.
    s.text = ""
    send(s, "hello")
    assert(s.text:find("you said: hello", 1, true), s.text)
    -- Commands come with session/new; options are set the v2 way.
    assert(#agent:get_commands(s.session_id) == 2)
    local set_err
    local done = false
    agent:set_option(assert(s.session_id), "effort", "low", function(err)
        set_err, done = err, true
    end)
    wait_for(function()
        return done
    end, "set_config_option")
    assert(not set_err, set_err)
    local effort = assert(require("conduit.acp").options.find_option(agent:get_options(s.session_id), "effort"))
    assert(effort.current == "low", vim.inspect(effort))
    drop_agent("v2")
    -- Or v1 when asked.
    require("conduit.config").options.agents.pinned =
        { cmd = vim.v.progpath, args = { "-l", "tests/mock_agent.lua", "--v2" }, protocol = 1 }
    local pinned = assert(agents.get_or_create("pinned"))
    pinned:start(function() end)
    wait_for(function()
        return pinned.state == "ready"
    end, "pinned agent")
    assert(pinned.version == 1, tostring(pinned.version))
    drop_agent("pinned")
end)

test("acp v2: a turn whose idle arrives before the prompt's answer still ends", function()
    extra_agent("early", "--v2", "--v2-idle-first")
    local s = session("early")
    send(s, "hello")
    assert(s.text:find("you said: hello", 1, true), s.text)
    drop_agent("early")
end)

test("acp v2: tool calls, permission requests and display terminals", function()
    extra_agent("v2", "--v2", "--acp-mcp")
    local s = session("v2")
    -- A permission request's subject goes through the policy: this one names a path outside.
    capture_notify(function()
        send(s, "run")
    end)
    assert(s.text:find("chose reject", 1, true) and s.decisions.r1 == "deny", s.text)
    assert(s.tools.r1 and s.tools.r1.title == "echo one\necho two", vim.inspect(s.tools.r1))
    -- Commands the agent ran itself arrive as terminal updates.
    s.text = ""
    send(s, "display")
    local term = assert(s.agent:find_terminal("disp-1"))
    assert(term:output_text():find("building\n", 1, true), term:output_text())
    assert(term:exit_description() == "exit code 2", tostring(term:exit_description()))
    -- conduit's tools work the same.
    local path = temp_file({ "a", "b" })
    vim.cmd.edit(path)
    local buf = vim.api.nvim_get_current_buf()
    s.text = ""
    send(
        s,
        "mcp-call "
            .. vim.json.encode({ tool = "edit", args = { file_path = path, old_string = "b", new_string = "B" } })
    )
    assert(s.text:find("^result false Edited"), s.text)
    assert(vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] == "B")
    changes_cleanup()
    drop_agent("v2")
end)
