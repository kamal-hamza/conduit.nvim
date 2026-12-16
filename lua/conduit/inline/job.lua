--- An inline request in flight: its session, the reply as it streams, the
--- spinner over the range, and what happens when the turn ends (an edit lands in
--- the buffer, an answer stays in the sidebar).
local edits = require("conduit.edits")
local history = require("conduit.history")
local hl = require("conduit.ui.hl")
local mentions = require("conduit.mentions")
local permission = require("conduit.ui.permission")
local prompt = require("conduit.ui.prompt")
local prompts = require("conduit.prompt")
local sidebar = require("conduit.ui.sidebar")
local spinner = require("conduit.ui.spinner")
local text = require("conduit.text")

local M = {}

-- Extmarks that follow the range as the buffer changes: its first and last row, highlight and spinner.
local ns = vim.api.nvim_create_namespace("conduit.inline")

---@class conduit.InlineJob: conduit.SessionHandler
---@field cwd string Where the request was made (the session's working directory)
---@field agent conduit.Agent
---@field buf integer
---@field win integer Window the request was made from
---@field line1 integer 1-based first line when the request was made
---@field line2 integer
---@field mode conduit.InlineMode
---@field project? boolean About the whole project (`:Conduit`): no range decorations, always an answer
---@field kind? "edit"|"answer" What the reply turned out to be; nil until known
---@field tools_mode? boolean The agent makes its edits with conduit's edit tool, not `<replace>`
---@field session_id? string
---@field text string The current turn's reply
---@field history { role: "user"|"agent", text: string }[]
---@field tools table<string, table> Tool calls seen this session, by id
---@field tool_order string[] Tool call ids in the order they started
---@field terminals conduit.Terminal[] Commands run (or refused) through ACP terminals
---@field prior string Earlier turns of the answer conversation, as shown
---@field history_id? string The job's entry in the history
---@field busy boolean
---@field cancelled boolean
---@field detached? boolean The sidebar moved on while this was still answering
---@field marks { first: integer, last: integer, hl?: integer, status?: integer } Extmark ids
---@field spinner conduit.Spinner
---@field phase? string What the agent is doing, while busy
---@field indent string Leading whitespace of the range's first line, for the status line
---@field writes integer `b:conduit_writes` when the request started
---@field cleaned? boolean
local Job = {}
Job.__index = Job

---Jobs with a turn in flight, for :Conduit cancel.
---@type table<conduit.InlineJob, true>
M.running = {}

---A job for `opts`, its range marked and its spinner running; the request itself isn't sent yet.
---@param opts conduit.InlineOpts
---@return conduit.InlineJob self, string[] lines The range's lines
function M.new(opts)
    hl.setup()
    local buf = opts.buf
    local count = vim.api.nvim_buf_line_count(buf)
    local line2 = math.max(1, math.min(opts.line2, count))
    local line1 = math.max(1, math.min(opts.line1, line2))
    local lines = vim.api.nvim_buf_get_lines(buf, line1 - 1, line2, false)
    local self = setmetatable({
        agent = opts.agent,
        buf = buf,
        win = opts.win or vim.api.nvim_get_current_win(),
        line1 = line1,
        line2 = line2,
        mode = opts.mode or "auto",
        project = opts.project,
        text = "",
        prior = "",
        history = {},
        tools = {},
        tool_order = {},
        terminals = {},
        busy = false,
        cancelled = false,
        writes = vim.b[buf].conduit_writes or 0,
        indent = (" "):rep(vim.api.nvim_buf_call(buf, function()
            return vim.fn.indent(line1)
        end)),
        cwd = vim.fn.getcwd(),
    }, Job)
    self.spinner = spinner.new(function()
        self:_render_progress()
    end)
    self.marks = {
        first = vim.api.nvim_buf_set_extmark(buf, ns, line1 - 1, 0, {}),
        last = vim.api.nvim_buf_set_extmark(buf, ns, line2 - 1, 0, {}),
    }
    if not opts.project then
        -- One ranged mark puts the line highlight and the sign on every line.
        self.marks.hl = vim.api.nvim_buf_set_extmark(buf, ns, line1 - 1, 0, {
            end_row = line2 - 1,
            end_col = #(lines[#lines] or ""),
            line_hl_group = "ConduitInlinePending",
            sign_text = "▎",
            sign_hl_group = "ConduitInlineSign",
        })
    end
    M.running[self] = true
    self:_set_phase("starting…")
    return self, lines
end

---@return integer? first, integer? last 0-based rows of the range
function Job:_selection_rows()
    if not vim.api.nvim_buf_is_valid(self.buf) then
        return nil, nil
    end
    local first = vim.api.nvim_buf_get_extmark_by_id(self.buf, ns, self.marks.first, {})[1]
    local last = vim.api.nvim_buf_get_extmark_by_id(self.buf, ns, self.marks.last, {})[1]
    return first, last
end

---@param msg? string What the agent is doing; nil when it's done
function Job:_set_phase(msg)
    self.phase = msg
    if msg then
        self.spinner:start()
    else
        self.spinner:stop()
    end
    self:_render_progress()
end

---Show the spinner above the range, and the phase in the sidebar while it shows this job.
function Job:_render_progress()
    if sidebar.source.job == self then
        sidebar.render_winbar()
    end
    local first = self:_selection_rows()
    if self.cleaned or not first or self.project then
        -- Project requests show their progress in the sidebar only.
        return
    end
    if not self.phase then
        if self.marks.status then
            vim.api.nvim_buf_del_extmark(self.buf, ns, self.marks.status)
            self.marks.status = nil
        end
        return
    end
    self.marks.status = vim.api.nvim_buf_set_extmark(self.buf, ns, first, 0, {
        id = self.marks.status,
        virt_lines = {
            {
                { self.indent },
                { self.spinner:frame() .. " ", "ConduitSpinner" },
                -- Just the spinner and the agent: what it's doing shows in the sidebar.
                { self.agent.name, "ConduitInlineStatus" },
            },
        },
        virt_lines_above = true,
    })
end

---Decide whether the reply so far is an edit or an answer.
function Job:_detect_reply_kind()
    if self.kind then
        return
    end
    -- Project requests change files through tools: their text is always an answer.
    local kind = self.project and "answer"
        or prompts.classify(self.text, self.mode, self.tools_mode and prompts.EDITED or nil)
    if kind == "answer" then
        self:_show_answer()
    else
        self.kind = kind
    end
end

---The reply is an explanation: show it in the sidebar, without taking focus.
---Project requests (`:Conduit`) don't open the sidebar; they show in it only
---when it's already open, and `:Conduit answer` reads them.
function Job:_show_answer()
    self.kind = "answer"
    sidebar.show({ job = self }, { open = not self.project or self.prior ~= "" })
end

---The window showing the code, if any.
---@return integer?
function Job:_find_code_window()
    if not vim.api.nvim_buf_is_valid(self.buf) then
        return nil
    end
    if vim.api.nvim_win_is_valid(self.win) and vim.api.nvim_win_get_buf(self.win) == self.buf then
        return self.win
    end
    local win = vim.fn.bufwinid(self.buf)
    return win ~= -1 and win or nil
end

---The answer conversation as shown: earlier turns plus the current reply.
---@return string
function Job:_conversation_text()
    return self.prior .. self.text
end

---How many of conduit's edit and write calls the agent made this session.
---@return integer
function Job:_tool_edit_count()
    local count = 0
    for _, call in pairs(self.tools) do
        local own = edits.tools.tool_of_call(call)
        if (own == "edit" or own == "write") and call.status == "completed" then
            count = count + 1
        end
    end
    return count
end

---@param id string
---@param fields table
function Job:_remember_tool_call(id, fields)
    if not self.tools[id] then
        table.insert(self.tool_order, id)
    end
    -- Remember what we learn about tool calls: permission requests may only carry the id.
    self.tools[id] = vim.tbl_extend("force", self.tools[id] or {}, fields)
end

function Job:on_update(update)
    local kind = update.sessionUpdate
    if kind == "agent_message_chunk" and update.content and update.content.type == "text" then
        self.text = self.text .. update.content.text
        self:_detect_reply_kind()
        if self.kind == "answer" then
            self:_set_phase("writing…")
            if not self.detached then
                sidebar.redraw_if_showing(self)
            end
        elseif self.kind == "edit" then
            self:_set_phase(self.tools_mode and "editing…" or prompts.edit_progress(self.text))
        end
    elseif kind == "agent_thought_chunk" then
        self:_set_phase("thinking…")
    elseif kind == "tool_call" and type(update.toolCallId) == "string" then
        self:_remember_tool_call(update.toolCallId, update)
        local title = type(update.title) == "string" and update.title:match("^[^\n]*") or nil
        local own = edits.tools.tool_of_call(update)
        if own then
            local input = type(update.rawInput) == "table" and update.rawInput or {}
            local file = type(input.file_path) == "string" and vim.fn.fnamemodify(input.file_path, ":t") or ""
            title = vim.trim((own == "read" and "reading " or "editing ") .. file)
        end
        self:_set_phase(title or "running a tool…")
    elseif kind == "tool_call_update" and type(update.toolCallId) == "string" then
        self:_remember_tool_call(update.toolCallId, update)
    end
end

---@param params table
---@param respond fun(err: table?, result: any)
---@param reason? string Why the sandbox is asking
function Job:request_permission(params, respond, reason)
    local call = params.toolCall or {}
    permission.ask(
        self.agent.name,
        permission.merge_tool_call(self.tools[call.toolCallId], call),
        params,
        respond,
        reason
    )
end

---@param id string
---@param decision string
---@param reason? string
function Job:on_decision(id, decision, reason)
    if id ~= "" then
        self:_remember_tool_call(id, { toolCallId = id, decision = decision, reason = reason })
    end
end

---@param term conduit.Terminal
function Job:on_terminal(term)
    table.insert(self.terminals, term)
end

function Job:on_agent_exit(code)
    self.session_id = nil
    self:_on_turn_done(("agent exited (code %d)"):format(code))
end

---Send `full` (with mention blocks resolved from `request`) as a turn.
---@param full string Full prompt text
---@param request string What the user typed, for mentions and history
---@param extra? table[] Content blocks to send after the mentions
function Job:_send_turn(full, request, extra)
    self.busy = true
    self.text = ""
    M.running[self] = true
    table.insert(self.history, { role = "user", text = request })
    local blocks = mentions.prompt_blocks(request, self.agent, { buf = self.buf })
    blocks[1] = { type = "text", text = full }
    vim.list_extend(blocks, extra or {})
    self.agent:send_prompt(assert(self.session_id), blocks, function(err, result)
        if not err and result and result.stopReason == "cancelled" then
            self.cancelled = true
        end
        self:_on_turn_done(err)
    end)
end

---@param err? string
function Job:_on_turn_done(err)
    if not self.busy then
        return
    end
    self.busy = false
    M.running[self] = nil
    if self.text ~= "" then
        table.insert(self.history, { role = "agent", text = self.text })
    end

    if not self.kind and vim.trim(self.text) ~= "" and not err and not self.cancelled then
        -- A reply too short to have committed either way (e.g. "<rep") is an answer.
        self:_show_answer()
    end

    if self.kind == "answer" then
        local suffix = prompts.answer_suffix(err, self.cancelled)
        if suffix then
            self.text = self.text .. suffix
            self.cancelled = false
        end
        self:_set_phase(nil)
        self:_clear_progress()
        history.record_answer(self)
        if self.project and not (sidebar.is_open() and sidebar.source.job == self) then
            -- Nothing else shows that a project request ended.
            local what = err and ("failed: " .. err) or "is done"
            vim.notify(
                ("[conduit] %s %s (:Conduit answer shows the reply)"):format(self.agent.name, what),
                err and vim.log.levels.WARN or vim.log.levels.INFO
            )
        end
        if self.detached then
            return self:close()
        end
        sidebar.redraw_if_showing(self)
        return
    end

    -- Edit (or nothing at all): apply and finish.
    local first, last = self:_selection_rows()
    self:_end_session()
    if self.tools_mode and not self.cancelled and not err then
        -- The edit tool already put the changes in place, and in the history.
        if self:_tool_edit_count() == 0 then
            vim.notify("[conduit] the agent made no edits", vim.log.levels.WARN)
        end
        return
    end
    if self.cancelled then
        return vim.notify("[conduit] inline request cancelled", vim.log.levels.INFO)
    elseif err then
        return vim.notify("[conduit] inline request failed: " .. err, vim.log.levels.ERROR)
    elseif vim.api.nvim_buf_is_valid(self.buf) and (vim.b[self.buf].conduit_writes or 0) ~= self.writes then
        return vim.notify("[conduit] the agent edited the file directly; not applying its reply", vim.log.levels.WARN)
    elseif not first or not last or vim.trim(self.text) == "" then
        if #self.tool_order > 0 then
            -- It worked through tools alone (e.g. edited other files): keep a record.
            history.record_answer(self)
            return vim.notify("[conduit] the agent replied with tools only; see :Conduit history", vim.log.levels.INFO)
        end
        return vim.notify("[conduit] inline request produced nothing to apply", vim.log.levels.WARN)
    end
    local lines = prompts.replacement_lines(self.text)
    local old = vim.api.nvim_buf_get_lines(self.buf, first, last + 1, false)
    vim.api.nvim_buf_set_lines(self.buf, first, last + 1, false, lines)
    M.flash_rows(self.buf, first, first + #lines - 1)
    history.record_edit(self, first, old, lines)
end

---Remove the request's highlight and spinner, keeping the range marks (for `a`).
function Job:_clear_progress()
    if not vim.api.nvim_buf_is_valid(self.buf) then
        return
    end
    local marks = self.marks
    if marks.hl then
        pcall(vim.api.nvim_buf_del_extmark, self.buf, ns, marks.hl)
        marks.hl = nil
    end
    if marks.status then
        pcall(vim.api.nvim_buf_del_extmark, self.buf, ns, marks.status)
        marks.status = nil
    end
end

---Drop the session and buffer decorations. Idempotent.
function Job:_end_session()
    if self.cleaned then
        return
    end
    self.cleaned = true
    self.spinner:stop()
    if self.busy then
        self:cancel()
    end
    M.running[self] = nil
    if self.session_id then
        self.agent:close_session(self.session_id)
    end
    if vim.api.nvim_buf_is_valid(self.buf) then
        for _, id in pairs(self.marks) do
            pcall(vim.api.nvim_buf_del_extmark, self.buf, ns, id)
        end
    end
end

function Job:close()
    self:_end_session()
end

---Replace the range with the last code block of the answer.
function Job:apply_last_code_block()
    local code = text.last_code_block(self:_conversation_text())
    local first, last = self:_selection_rows()
    if self.project then
        return vim.notify("[conduit] project requests have no lines to replace", vim.log.levels.INFO)
    elseif self.cleaned then
        return vim.notify("[conduit] that request is over", vim.log.levels.WARN)
    elseif not code then
        return vim.notify("[conduit] the answer has no code block to apply", vim.log.levels.WARN)
    elseif not first or not last then
        return vim.notify("[conduit] the original lines are gone", vim.log.levels.WARN)
    end
    local old = vim.api.nvim_buf_get_lines(self.buf, first, last + 1, false)
    vim.api.nvim_buf_set_lines(self.buf, first, last + 1, false, code)
    vim.api.nvim_buf_set_extmark(self.buf, ns, first + #code - 1, 0, { id = self.marks.last })
    history.record_outcome(self, "applied", { first = first, old = old, new = code })
    M.flash_rows(self.buf, first, first + #code - 1)
end

---Ask a follow-up question in the same session.
---@param question? string Prompted for when omitted
function Job:follow_up(question)
    if self.busy then
        return vim.notify("[conduit] still answering, <C-c> to cancel", vim.log.levels.WARN)
    elseif not self.session_id or self.cleaned then
        return vim.notify("[conduit] the session has ended", vim.log.levels.WARN)
    end
    local function send(question_text)
        self.prior = prompts.with_follow_up(self:_conversation_text(), question_text)
        self.text = ""
        self:_send_turn(question_text, question_text)
        sidebar.redraw_if_showing(self)
        self:_set_phase("thinking…")
    end
    if question then
        return send(question)
    end
    local anchor ---@type conduit.PromptAnchor?
    local win, first, last = self:_find_code_window(), self:_selection_rows()
    if not self.project and win and first and last and vim.api.nvim_get_current_win() == win then
        anchor = { win = win, first = first, last = last }
    end
    prompt.open({
        anchor = anchor,
        modal = self.project,
        commands = function()
            return self.session_id and self.agent:get_commands(self.session_id) or {}
        end,
        on_submit = send,
    })
end

function Job:cancel()
    if not self.busy then
        return
    end
    self.cancelled = true
    if self.session_id then
        self.agent:cancel(self.session_id)
    end
end

local flash_ns = vim.api.nvim_create_namespace("conduit.inline.flash")

---Briefly highlight rows `first`..`last` (0-based) that an edit just replaced.
---@param buf integer
---@param first integer
---@param last integer
function M.flash_rows(buf, first, last)
    if not vim.api.nvim_buf_is_valid(buf) or last < first then
        return
    end
    local id = vim.api.nvim_buf_set_extmark(buf, flash_ns, first, 0, {
        end_row = last,
        line_hl_group = "ConduitInlineAdded",
    })
    vim.defer_fn(function()
        if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_del_extmark, buf, flash_ns, id)
        end
    end, 1500)
end

return M
