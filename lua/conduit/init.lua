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

---List the agent's changes waiting for review in the quickfix list, or turn
---review on or off (`action = "toggle"`).
---@param action? "toggle"
function M.review(action)
    local review = require("conduit.review")
    if action == "toggle" then
        review.toggle()
    else
        review.open_qf()
    end
end

---Accept the agent's changes to the current file, or to every file.
---@param all? boolean
function M.accept(all)
    local review = require("conduit.review")
    if all then
        review.accept_all()
    else
        review.accept_buf(0)
    end
end

---Reject the agent's changes to the current file, or to every file.
---@param all? boolean
function M.reject(all)
    local review = require("conduit.review")
    if all then
        review.reject_all()
    else
        review.reject_buf(0)
    end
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
