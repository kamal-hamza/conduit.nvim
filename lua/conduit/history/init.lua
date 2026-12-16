--- History of everything the agent did, per project: answers, inline edits and
--- the agent's own file changes, each with what became of it. This module
--- stores and records entries; `history.revert` undoes them and `history.view`
--- shows them.
---
--- Stored as append-only JSONL under stdpath("state")/conduit/history/: each
--- line is a whole entry or a patch to one (`{ id, outcome }`, `{ id, removed }`),
--- merged on load and compacted when the file grows past twice the cap.
local config = require("conduit.config")
local fs = require("conduit.fs")
local log = require("conduit.log")
local record = require("conduit.record")
local status = require("conduit.ui.status")

local M = {}

---Where the history files live. Tests point it elsewhere.
M.dir = vim.fn.stdpath("state") .. "/conduit/history"

-- Files larger than this keep only their diff, so a change can't be reverted from the history.
local MAX_SNAPSHOT = 256 * 1024

---A tool call the agent made during a request.
---@class conduit.HistoryTool
---@field id string
---@field kind? string
---@field title string
---@field status? string
---@field decision? string How its permission request was answered
---@field reason? string

---A command run (or refused) through an ACP terminal.
---@class conduit.HistoryCommand
---@field command string
---@field decision? string
---@field isolated? boolean
---@field refused? string
---@field exit? string

---@class conduit.HistoryEntry
---@field id string
---@field time integer Unix time
---@field kind "answer"|"edit"|"change"
---@field file string Absolute path ("" for unnamed buffers)
---@field project? boolean A request about the whole project (`:Conduit`), not the lines
---@field line1 integer 1-based, inclusive
---@field line2 integer
---@field prompt string What the user asked
---@field agent? string
---@field model? string
---@field effort? string
---@field text? string The conversation as shown (answers)
---@field turns? { role: "user"|"agent", text: string }[] The conversation (answers)
---@field old? string[] The lines before (edits)
---@field new? string[] The lines after (edits)
---@field diff? string The agent's change as a unified diff (changes)
---@field before? string The file before the change (changes; small files only)
---@field after? string The file after the change
---@field created? boolean The agent created the file (changes)
---@field deleted_file? boolean The agent deleted the file (changes)
---@field tools? conduit.HistoryTool[]
---@field commands? conduit.HistoryCommand[]
---@field outcome? "applied"|"reverted"|"accepted"|"rejected"|"partial"|"pending" The last four only in
---entries from before review was removed
---@field removed? boolean Deleted from the history

local counter = 0

---@return boolean
local function is_enabled()
    return config.options.history.enabled
end

---The history file for the current project (one per working directory).
---@return string
function M.file_path()
    return ("%s/%s"):format(M.dir, record.project_file_name(vim.fn.getcwd()))
end

---@param entry table
local function append_record(entry)
    if not is_enabled() then
        return
    end
    local path = M.file_path()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local ok, err = pcall(vim.fn.writefile, { vim.json.encode(entry) }, path, "a")
    if not ok then
        log.warn("could not write the history: " .. tostring(err))
    end
end

---@return string
local function new_id()
    counter = counter + 1
    return ("%d-%d-%d"):format(os.time(), vim.uv.os_getpid(), counter)
end

---All entries of this project, newest first, patches applied, removed ones dropped.
---@return conduit.HistoryEntry[]
function M.load()
    local path = M.file_path()
    if vim.fn.filereadable(path) == 0 then
        return {}
    end
    local lines = vim.fn.readfile(path)
    local out = record.merge_records(lines)
    local max = config.options.history.max_entries
    if #lines > 2 * max then
        M._compact(out, max)
    end
    if #out > max then
        out = vim.list_slice(out, 1, max)
    end
    return out
end

---Rewrite the file with the newest `max` entries only.
---@param entries conduit.HistoryEntry[] Newest first
---@param max integer
function M._compact(entries, max)
    local keep = {}
    for i = math.min(#entries, max), 1, -1 do
        table.insert(keep, vim.json.encode(entries[i]))
    end
    pcall(vim.fn.writefile, keep, M.file_path())
end

---@param job conduit.InlineJob
---@return table
local function common_entry_fields(job)
    local session = job.session_id and status.session_status(job.agent, job.session_id) or nil
    local first, last = job:_selection_rows()
    local name = vim.api.nvim_buf_is_valid(job.buf) and vim.api.nvim_buf_get_name(job.buf) or ""
    local request = job.history[1]
    return {
        id = new_id(),
        time = os.time(),
        file = name,
        line1 = (first or job.line1 - 1) + 1,
        line2 = (last or first or job.line2 - 1) + 1,
        prompt = request and request.text or "",
        project = job.project or nil,
        agent = job.agent.name,
        model = session and session.model,
        effort = session and session.effort,
    }
end

---What the job did besides replying: its tool calls and terminal commands.
---@param job conduit.InlineJob
---@return { tools?: conduit.HistoryTool[], commands?: conduit.HistoryCommand[] }
local function job_activity(job)
    return record.activity(job.tool_order, job.tools, job.terminals)
end

---Remember an answer, or update it after a follow-up.
---@param job conduit.InlineJob
function M.record_answer(job)
    local act = job_activity(job)
    local text = job:_conversation_text()
    if job.history_id then
        return append_record({
            id = job.history_id,
            text = text,
            turns = job.history,
            tools = act.tools,
            commands = act.commands,
        })
    end
    local entry = common_entry_fields(job)
    entry.kind, entry.text, entry.turns = "answer", text, job.history
    entry.tools, entry.commands = act.tools, act.commands
    job.history_id = entry.id
    append_record(entry)
end

---Remember an applied inline edit.
---@param job conduit.InlineJob
---@param first integer 0-based first row of the range
---@param old string[]
---@param new string[]
function M.record_edit(job, first, old, new)
    local entry = common_entry_fields(job)
    local act = job_activity(job)
    entry.kind, entry.old, entry.new = "edit", old, new
    entry.line1, entry.line2 = record.edit_range(first, new)
    entry.outcome = "applied"
    entry.tools, entry.commands = act.tools, act.commands
    job.history_id = entry.id
    append_record(entry)
end

---An edit the agent made through conduit's own tools (`tools.files`).
---@class conduit.AgentEditRecord
---@field file string
---@field first integer 0-based first row it replaced
---@field old string[]
---@field new string[]
---@field created? boolean It made the file
---@field prompt? string
---@field agent? string

---Remember an edit the agent made through conduit's tools: an `edit` entry,
---revertible like an inline edit while the lines still hold it.
---@param edit conduit.AgentEditRecord
function M.record_agent_edit(edit)
    local line1, line2 = record.edit_range(edit.first, edit.new)
    append_record({
        id = new_id(),
        time = os.time(),
        kind = "edit",
        file = edit.file,
        line1 = line1,
        line2 = line2,
        prompt = edit.prompt or "",
        agent = edit.agent,
        old = edit.old,
        new = edit.new,
        created = edit.created,
        outcome = "applied",
    })
end

---@class conduit.ChangeRecord
---@field file string
---@field diff string
---@field before? string
---@field created? boolean
---@field deleted_file? boolean
---@field prompt? string
---@field agent? string

---Remember a change the agent made to a file itself. Returns the entry's id.
---@param change conduit.ChangeRecord
---@return string
function M.record_change(change)
    local id = new_id()
    local before = change.before
    if before and #before > MAX_SNAPSHOT then
        before = nil
    end
    local line = record.change_line(change.diff)
    append_record({
        id = id,
        time = os.time(),
        kind = "change",
        file = change.file,
        line1 = line,
        line2 = line,
        prompt = change.prompt or "",
        agent = change.agent,
        diff = change.diff,
        before = before,
        after = not change.deleted_file and fs.current_text(change.file, MAX_SNAPSHOT) or nil,
        created = change.created or nil,
        deleted_file = change.deleted_file or nil,
        outcome = "applied",
    })
    return id
end

---Update fields of an entry. A change's new diff also refreshes its snapshot.
---@param id string
---@param fields table
---@param file? string The change's file, when `fields.diff` is set
function M.patch_entry(id, fields, file)
    if fields.diff and file then
        fields.after = fs.current_text(file, MAX_SNAPSHOT)
    end
    append_record(vim.tbl_extend("force", fields, { id = id }))
end

---Record what became of a job's entry (an answer's code applied, ...).
---@param job conduit.InlineJob
---@param outcome "applied"|"reverted"
---@param edit? { first: integer, old: string[], new: string[] } The lines an applied answer replaced
function M.record_outcome(job, outcome, edit)
    if not job.history_id then
        return
    end
    local patch = { id = job.history_id, outcome = outcome } ---@type table
    if edit then
        patch.old, patch.new = edit.old, edit.new
        patch.line1, patch.line2 = record.edit_range(edit.first, edit.new)
    end
    append_record(patch)
end

---@param id string
---@param outcome "applied"|"reverted"
function M.set_entry_outcome(id, outcome)
    append_record({ id = id, outcome = outcome })
end

---@param id string
function M.delete_entry(id)
    append_record({ id = id, removed = true })
end

return M
