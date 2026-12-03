--- The text sent to the agent for an inline request, and how to read its reply.
local commands = require("conduit.commands")

local M = {}

local CONTEXT = [[

Don't use tools to edit the selected lines: the editor applies your replacement itself. If the request needs changes to other files, make them with your tools; the user reviews them. Files and context mentioned with @ in the request are attached.

Request: %s

Lines %d-%d of `%s`:
````%s
%s
````]]

local PROMPTS = {
    auto = [[You are helping with a selection in Neovim. Decide what the request below needs:
- If it asks you to change, fix, add to or rewrite the code, reply with ONLY <replace>, then the full replacement for the selected lines in one fenced code block, then </replace>. No other text.
- Otherwise (a question, an explanation, a review), answer concisely in Markdown, without <replace>.]],
    edit = [[You are making an inline edit in Neovim. Rewrite the selected lines according to the request below.
Reply with ONLY <replace>, then the full replacement for the selected lines in one fenced code block, then </replace>. No other text.]],
    ask = [[You are answering a question about a selection in Neovim. Answer the request below concisely in Markdown. Do not rewrite the code unless asked to show an example.]],
}

local CONTINUE = [[

This continues an earlier conversation about the same lines:
<conversation>
%s
</conversation>]]

-- Replies that start with this are edits (see `Job:_detect_reply_kind`).
M.REPLACE = "<replace>"

---Pull the replacement out of a reply: the body of `<replace>…</replace>` if
---present, then everything between the first opening fence and the last
---closing fence, so code that itself contains fences survives.
---@param text string
---@return string
function M.extract_replacement(text)
    text = text:match("<replace>(.-)</replace>") or text:match("<replace>(.*)$") or text
    return text:match("```+[^\n]*\n(.*)\n```+") or vim.trim(text)
end

---The prompt for a request: its text, extra content blocks, and the mode it really runs in.
---@param opts conduit.InlineOpts
---@param mode conduit.InlineMode
---@param where { line1: integer, line2: integer, path: string, ft: string, code: string }
---@return string text, table[]? extra, conduit.InlineMode mode
function M.build(opts, mode, where)
    local context = CONTEXT:format(opts.instruction, where.line1, where.line2, where.path, where.ft, where.code)
    if opts.continues then
        return PROMPTS.ask .. CONTINUE:format(opts.continues.text or "") .. context, nil, "ask"
    elseif commands.split_command(opts.instruction) then
        -- An agent command only runs when the prompt starts with it: send it unwrapped, the selection attached.
        local selection = ("<context name=%q>\nLines %d-%d of `%s`:\n````%s\n%s\n````\n</context>"):format(
            "selection",
            where.line1,
            where.line2,
            where.path,
            where.ft,
            where.code
        )
        return opts.instruction, { { type = "text", text = selection } }, "ask"
    end
    return PROMPTS[mode] .. context, nil, mode
end

return M
