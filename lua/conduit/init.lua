--- conduit.nvim: an ACP agent in Neovim, used inline. Select lines, say what you
--- want: edits land in the file (as hunks to review), explanations open in the
--- sidebar. Everything is kept in the history, and the sandbox decides what the
--- agent may touch and run.
---
--- This is the public API, and only that: each function hands off to the module
--- that owns the work. Modules are required on use, so loading this is cheap.

---@class conduit.Api
local M = {}

M.version = "0.2.0"

---@param opts? table
function M.setup(opts)
    require("conduit.config").setup(opts)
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
        return history.open_qf(history.entries_in_scope(history.load(), vim.api.nvim_buf_get_name(0), opts.scope))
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
