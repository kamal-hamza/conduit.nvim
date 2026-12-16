--- Inline requests on a range of a buffer: the only way to use the agent. In
--- "auto" mode the agent decides whether to rewrite the range in place or
--- answer; "edit" and "ask" force one or the other. Edits land in the file as
--- they're ready; answers stream into the sidebar, which
--- never takes focus. Each request runs in its own session and is kept in the
--- history. This module starts requests; `inline.job` runs them and
--- `conduit.prompt` holds what's sent.
local Job = require("conduit.inline.job")
local acp = require("conduit.acp")
local agents = require("conduit.agents")
local config = require("conduit.config")
local fs = require("conduit.fs")
local history_view = require("conduit.history.view")
local input = require("conduit.input")
local log = require("conduit.log")
local options = require("conduit.options")
local prompt = require("conduit.ui.prompt")
local prompts = require("conduit.prompt")
local sandbox = require("conduit.sandbox")
local sidebar = require("conduit.ui.sidebar")
local tools = require("conduit.tools")

local M = {}

-- Jobs with a turn in flight, for :Conduit cancel (the same table as `inline.job.running`).
M.jobs = Job.running

-- Kept here for callers and tests that read replies.
M.extract_replacement = prompts.extract_replacement

---@alias conduit.RequestScope "inline"|"project"

---Session options a request of `scope` sets on `agent`, over the agent's own
---`options`: its model for the scope (`agents.<name>.models`), then
---`inline.options` (what `:Conduit model` and friends set).
---@param agent conduit.Agent
---@param scope? conduit.RequestScope Defaults to "inline"
---@return table<string, string>
function M.request_options(agent, scope)
    local models = agent.spec.models or {}
    local model = models[scope or "inline"]
    return vim.tbl_extend("force", model and { model = model } or {}, config.options.inline.options)
end

---The options a request of `scope` on `agent` would start with: the agent's
---last known options with its defaults applied. Empty before the agent has
---opened a session.
---@param agent? conduit.Agent
---@param scope? conduit.RequestScope Defaults to "inline"
---@return conduit.Option[]
function M.options_for_new_request(agent, scope)
    if not agent then
        return {}
    end
    local defaults = vim.tbl_extend("force", agent.spec.options or {}, M.request_options(agent, scope))
    return acp.options.with_defaults(agent.last_options, defaults)
end

-- The idle session `preload` opens: it only reports options and commands.
---@type conduit.SessionHandler
local idle_handler = {
    on_update = function() end,
    request_permission = function(_, _, respond)
        respond(nil, acp.session.permission_result(nil))
    end,
    on_agent_exit = function() end,
}

---Start the inline agent and open an idle session, so its options (model,
---effort) and commands are known before the first request. The session gets no
---MCP servers, and stays open: some agents send their commands a moment later.
function M.preload()
    local agent = agents.get_or_create(agents.inline_name())
    if not agent or next(agent.last_options) then
        return
    end
    agent:start(function(err)
        if err then
            -- Reported when a request needs the agent; startup stays quiet.
            return log.debug("preload: " .. err)
        end
        agent:new_session(vim.fn.getcwd(), idle_handler, function(serr)
            if serr then
                log.debug("preload: " .. serr)
            end
        end, nil, { mcp = false, tools = false })
    end)
end

---@class conduit.InlineOpts
---@field agent conduit.Agent
---@field buf integer
---@field win? integer
---@field line1 integer 1-based, inclusive
---@field line2 integer 1-based, inclusive
---@field instruction string
---@field mode? conduit.InlineMode Defaults to "auto"
---@field options? table<string, string> Session options for this request, over `inline.options`
---@field continues? conduit.HistoryEntry An earlier answer this request follows up on
---@field project? boolean About the whole project, the buffer attached (`:Conduit`)

---Start an inline request: mark the range, open a session and send the prompt.
---@param opts conduit.InlineOpts
---@return conduit.InlineJob
function M.start_job(opts)
    local job, lines = Job.new(opts)

    local buf = opts.buf
    local path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":~:.")
    path = path ~= "" and path or "[No Name]"
    local where = {
        line1 = job.line1,
        line2 = job.line2,
        path = path,
        ft = vim.bo[buf].filetype,
        code = table.concat(lines, "\n"),
    }
    local name = vim.api.nvim_buf_get_name(buf)
    ---The prompt, once the agent has started: whether it has conduit's tools decides how edits are made.
    ---@return string text, table[]? extra
    local function build()
        local text, extra, mode
        if opts.project then
            -- An empty, unnamed buffer is no context worth sending.
            local has_file = name ~= "" or where.code ~= ""
            text, extra, mode = prompts.build_project(opts, job.mode, has_file and where or nil)
        else
            if name ~= "" and tools.is_enabled(job.agent) then
                where.file = fs.canonical_path(name)
                job.tools_mode = true
            end
            text, extra, mode = prompts.build(opts, job.mode, where)
            if mode == "ask" then
                job.tools_mode = nil
            end
        end
        job.mode = mode
        return text, extra
    end
    if opts.continues then
        job.prior = (opts.continues.text or "") .. ("\n\n---\n\n**You:** %s\n\n"):format(opts.instruction)
        -- Asked from the sidebar: it shows the conversation from the start.
        job:_show_answer()
    elseif opts.project then
        -- Nothing marks the lines: the sidebar shows the request's progress from the start.
        job:_show_answer()
    end

    local function fail_start(err)
        job.busy = true
        job:_on_turn_done(err)
    end
    job.agent:start(function(err)
        if err or job.cancelled then
            return fail_start(err)
        end
        job.agent:new_session(
            job.cwd,
            job,
            function(serr, sid)
                job.session_id = sid
                if serr or job.cancelled then
                    return fail_start(serr)
                end
                job:_set_phase("thinking…")
                local text, extra = build()
                job:_send_turn(text, opts.instruction, extra)
            end,
            vim.tbl_extend(
                "force",
                M.request_options(job.agent, opts.project and "project" or "inline"),
                opts.options or {}
            ),
            { mcp = config.options.inline.mcp_servers }
        )
    end)
    return job
end

---Follow up on a history entry: a new request on the same lines, with the
---earlier conversation as context, answered in the sidebar.
---@param entry conduit.HistoryEntry
---@param question? string Prompted for when omitted
function M.follow_up_entry(entry, question)
    local buf = history_view.load_entry_buf(entry)
    if not buf then
        return vim.notify("[conduit] that entry's file is gone", vim.log.levels.WARN)
    end
    local agent = agents.get_or_create(entry.agent or agents.inline_name())
    if not agent then
        return
    end
    local function run(text)
        if not text or vim.trim(text) == "" then
            return
        end
        local win = vim.fn.bufwinid(buf)
        M.start_job({
            agent = agent,
            buf = buf,
            win = win ~= -1 and win or sidebar.find_code_window(),
            line1 = entry.project and 1 or entry.line1,
            line2 = entry.project and vim.api.nvim_buf_line_count(buf) or entry.line2,
            instruction = text,
            -- Project follow-ups may change files again; line follow-ups only answer.
            mode = entry.project and "auto" or "ask",
            continues = entry,
            project = entry.project,
        })
    end
    if question then
        return run(question)
    end
    prompt.open({
        modal = entry.project,
        commands = function()
            return agent:get_commands()
        end,
        on_submit = run,
    })
end

---A request about lines `line1`..`line2` of the current buffer, from the
---current window. Opens the prompt when `instruction` is omitted; a mode
---prefix in `instruction` (`?` ask, `!` edit) overrides `mode`.
---@param line1 integer
---@param line2 integer
---@param instruction? string
---@param mode? conduit.InlineMode Defaults to "auto"
---@return conduit.InlineJob? job When `instruction` is given
function M.request(line1, line2, instruction, mode)
    local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
    if vim.b[buf].conduit_sidebar then
        vim.notify("[conduit] make requests from a file, not the sidebar (f follows up)", vim.log.levels.INFO)
        return nil
    end
    local agent_name = agents.inline_name()
    ---@param text string
    ---@param chosen? conduit.InlineMode
    ---@return conduit.InlineJob?
    local function run(text, chosen)
        local agent = agents.get_or_create(agent_name)
        if agent then
            return M.start_job({
                agent = agent,
                buf = buf,
                win = win,
                line1 = line1,
                line2 = line2,
                instruction = text,
                mode = chosen or mode,
            })
        end
    end
    if instruction and instruction ~= "" then
        return run(input.parse_prefix(instruction, mode or "auto"))
    end
    prompt.open({
        -- Read lazily: before a session exists, these are what the agent reported last time.
        commands = function()
            local agent = agents.get(agent_name)
            return agent and agent:get_commands() or {}
        end,
        options = function()
            return M.options_for_new_request(agents.get(agent_name))
        end,
        mode = mode or "auto",
        anchor = { win = win, first = line1 - 1, last = line2 - 1 },
        on_submit = run,
    })
end

---A request about the whole project, with the current buffer attached: the
---agent reads and changes files with its own tools, and its reply streams into
---the sidebar. Opens the modal prompt when `instruction` is omitted; a mode
---prefix in `instruction` (`?` ask, `!` edit) overrides `mode`.
---@param instruction? string
---@param mode? conduit.InlineMode Defaults to "auto"
---@return conduit.InlineJob? job When `instruction` is given
function M.project_request(instruction, mode)
    local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
    if vim.bo[buf].buftype ~= "" then
        -- From the sidebar or another special window: attach the last file instead.
        local last = vim.g.conduit_last_buf
        if last and vim.api.nvim_buf_is_valid(last) then
            buf = last
            local shown = vim.fn.bufwinid(last)
            win = shown ~= -1 and shown or sidebar.find_code_window() or win
        end
    end
    local agent_name = agents.inline_name()
    ---@param text string
    ---@param chosen? conduit.InlineMode
    ---@return conduit.InlineJob?
    local function run(text, chosen)
        local agent = agents.get_or_create(agent_name)
        if agent and vim.api.nvim_buf_is_valid(buf) then
            return M.start_job({
                agent = agent,
                buf = buf,
                win = win,
                line1 = 1,
                line2 = vim.api.nvim_buf_line_count(buf),
                instruction = text,
                mode = chosen or mode,
                project = true,
            })
        end
    end
    if instruction and instruction ~= "" then
        return run(input.parse_prefix(instruction, mode or "auto"))
    end
    prompt.open({
        commands = function()
            local agent = agents.get(agent_name)
            return agent and agent:get_commands() or {}
        end,
        options = function()
            return M.options_for_new_request(agents.get(agent_name), "project")
        end,
        mode = mode or "auto",
        modal = true,
        -- Centred on the window the request is about.
        anchor = { win = win, first = 0, last = 0 },
        on_submit = run,
    })
end

---Set the default of a session option for new requests (`inline.options`),
---picking whichever of the option and its value isn't given.
---@param key? string Option id or category (`model`, `effort`, `mode`, ...)
---@param value? string
function M.set_default_option(key, value)
    local agent = agents.get_or_create(agents.inline_name())
    if not agent then
        return
    end
    local list = M.options_for_new_request(agent)
    if #list == 0 then
        return vim.notify(
            "[conduit] make a request first: the agent lists its options per session",
            vim.log.levels.INFO
        )
    end
    ---@param option conduit.Option
    ---@param v string
    local function set_default(option, v)
        local err = sandbox.check_option(option, v)
        if err then
            return vim.notify("[conduit] " .. err, vim.log.levels.WARN)
        end
        config.options.inline.options[option.id] = v
        vim.notify(("[conduit] %s = %s for new requests"):format(option.name or option.id, v), vim.log.levels.INFO)
    end
    if key and value then
        local option = acp.options.find_option(list, key)
        if not option then
            return vim.notify(("[conduit] %s has no %q option"):format(agent.name, key), vim.log.levels.WARN)
        end
        return set_default(option, value)
    end
    options.pick_option_value(list, key, set_default)
end

---Go to `job`'s range in `win` (default: the window showing it, else the current one).
---@param job conduit.InlineJob
---@param win? integer
function M.jump_to_job(job, win)
    if not vim.api.nvim_buf_is_valid(job.buf) then
        return
    end
    win = job:_find_code_window() or win or vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(win)
    if vim.api.nvim_win_get_buf(win) ~= job.buf then
        vim.api.nvim_win_set_buf(win, job.buf)
    end
    local first = job:_selection_rows()
    if first then
        vim.api.nvim_win_set_cursor(win, { first + 1, 0 })
    end
end

---Cancel all running inline requests.
---@return boolean any Whether there was anything to cancel
function M.cancel_all()
    local any = false
    for job in pairs(Job.running) do
        job:cancel()
        any = true
    end
    return any
end

return M
