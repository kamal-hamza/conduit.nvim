--- Reading the agent's reply to an inline request: is it an edit or an answer,
--- and what does it put in place of the selection.
local text = require("conduit.text")

local M = {}

-- Replies that start with this are edits.
M.REPLACE = "<replace>"
-- Replies that start with this made their edits with conduit's edit tool.
M.EDITED = "<edited>"

---Whether the reply so far is an edit or an answer, or nil while it could
---still be either (e.g. "<rep").
---@param reply string
---@param mode conduit.InlineMode
---@param marker? string What an edit starts with (default `<replace>`)
---@return "edit"|"answer"|nil
function M.classify(reply, mode, marker)
    marker = marker or M.REPLACE
    if mode == "edit" then
        return "edit"
    elseif mode == "ask" then
        return "answer"
    end
    local head = reply:gsub("^%s+", "")
    if vim.startswith(head, marker) then
        return "edit"
    elseif #head >= #marker or not vim.startswith(marker, head) then
        return "answer"
    end
end

---Pull the replacement out of a reply: the body of `<replace>…</replace>` if
---present, then everything between the first opening fence and the last
---closing fence, so code that itself contains fences survives.
---@param reply string
---@return string
function M.extract_replacement(reply)
    reply = reply:match("<replace>(.-)</replace>") or reply:match("<replace>(.*)$") or reply
    return reply:match("```+[^\n]*\n(.*)\n```+") or vim.trim(reply)
end

---The replacement as lines.
---@param reply string
---@return string[]
function M.replacement_lines(reply)
    return vim.split(M.extract_replacement(reply), "\n", { plain = true })
end

---The progress line while an edit streams in.
---@param reply string
---@return string
function M.edit_progress(reply)
    local lines = text.streamed_code_lines(reply)
    return ("writing · %d %s"):format(lines, lines == 1 and "line" or "lines")
end

---What's appended to an answer that ended early.
---@param err? string
---@param cancelled? boolean
---@return string? suffix
function M.answer_suffix(err, cancelled)
    if err then
        return ("\n\n> error: %s"):format(err)
    elseif cancelled then
        return "\n\n> cancelled"
    end
end

---The conversation as shown, with a follow-up question added.
---@param conversation string
---@param question string
---@return string
function M.with_follow_up(conversation, question)
    return conversation .. ("\n\n---\n\n**You:** %s\n\n"):format(question)
end

return M
