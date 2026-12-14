--- The public API: each function hands off to the module that does the work.
---@class conduit.Api
local M = {}

-- Only config loads here: the rest is required on first use, so setup() stays cheap at startup.
local config = require("conduit.config")

M.version = config.version

---Apply user options over the defaults.
---@param opts? table
function M.setup(opts)
    config.setup(opts)
    if config.options.inline.preload then
        -- After startup: the agent is a subprocess, started asynchronously.
        vim.schedule(function()
            require("conduit.inline").preload()
        end)
    end
end

---Make an inline request about lines `line1`..`line2` of the current buffer:
---the agent rewrites them in place or answers in the sidebar.
---@param line1 integer
---@param line2 integer
---@param instruction? string Prompted for when omitted
---@param mode? conduit.InlineMode "auto" (default: the agent decides), "edit" or "ask"
---@return conduit.InlineJob? job When `instruction` is given
function M.inline(line1, line2, instruction, mode)
    return require("conduit.inline").request(line1, line2, instruction, mode)
end

---A request about the whole project, the current file attached: the agent
---reads and changes files with its own tools, and its reply streams into the
---sidebar. Opens a modal prompt when `instruction` is omitted.
---@param instruction? string
---@param mode? conduit.InlineMode "auto" (default), "edit" or "ask" (don't change files)
---@return conduit.InlineJob? job When `instruction` is given
function M.prompt(instruction, mode)
    return require("conduit.inline").project_request(instruction, mode)
end

---Inline question about lines `line1`..`line2`, answered in the sidebar.
---@param line1 integer
---@param line2 integer
---@param question? string Prompted for when omitted
---@return conduit.InlineJob? job When `question` is given
function M.ask(line1, line2, question)
    return M.inline(line1, line2, question, "ask")
end

---Inline edit of lines `line1`..`line2`, applied in place.
---@param line1 integer
---@param line2 integer
---@param instruction? string Prompted for when omitted
---@return conduit.InlineJob? job When `instruction` is given
function M.edit(line1, line2, instruction)
    return M.inline(line1, line2, instruction, "edit")
end

---Focus the answer sidebar (opening it on the latest answer). Answers never
---take focus on their own; this is how you get into one.
---@return boolean focused
function M.answer()
    return require("conduit.ui.sidebar").focus()
end

---Open the sidebar on the latest answer, or close it.
function M.sidebar()
    require("conduit.ui.sidebar").toggle()
end

---Browse the history: answers, edits and the agent's changes to files. Opens on
---the current buffer's entries (or the project's when it has none).
---@param opts? { scope?: conduit.HistoryScope, qf?: boolean } `qf` sends the entries to the quickfix list
function M.history(opts)
    opts = opts or {}
    if opts.qf then
        local history = require("conduit.history")
        local view = require("conduit.history.view")
        return view.open_qf(view.entries_in_scope(history.load(), vim.api.nvim_buf_get_name(0), opts.scope))
    end
    require("conduit.ui.history_float").open({ scope = opts.scope })
end

---Pick or set a session option for inline requests, e.g. `M.option("model", "opus")`.
---It becomes the default for new requests (`inline.options`).
---@param key? string Option id or category (`model`, `effort`, `mode`, ...)
---@param value? string
function M.option(key, value)
    require("conduit.inline").set_default_option(key, value)
end

---What the sandbox allows, as lines (for `:Conduit sandbox`).
---@return string[]
function M.sandbox_info()
    return require("conduit.sandbox").describe()
end

---Cancel running inline requests.
function M.cancel()
    require("conduit.inline").cancel_all()
end

---Stop all agent processes.
function M.stop()
    require("conduit.agents").stop_all()
end

return M
