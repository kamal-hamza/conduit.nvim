--- The text sent to the agent for an inline request.
local input = require("conduit.input")

local M = {}

local CONTEXT = [[

Don't use tools to edit the selected lines: the editor applies your replacement itself. If the request needs changes to other files, make them with your tools. Files and context mentioned with @ in the request are attached.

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

-- When the agent has conduit's edit tool (`edits.tools`): it changes the lines
-- itself, into the user's buffer, and says so.
local TOOL_CONTEXT = [[

Make changes with the edit tool (it puts them in the user's buffer); never change files any other way. The selected lines are in `%s`. If the request needs changes to other places or files, make those too. Files and context mentioned with @ in the request are attached.

Request: %s

Lines %d-%d of `%s`:
````%s
%s
````]]

local TOOL_PROMPTS = {
    auto = [[You are helping with a selection in Neovim. Decide what the request below needs:
- If it asks you to change, fix, add to or rewrite the code, make the changes with the edit tool, then reply with ONLY <edited> and one short line saying what you changed.
- Otherwise (a question, an explanation, a review), answer concisely in Markdown, without <edited>, and change nothing.]],
    edit = [[You are making an inline edit in Neovim. Change the selected lines according to the request below with the edit tool, then reply with ONLY <edited> and one short line saying what you changed.]],
}

local CONTINUE = [[

This continues an earlier conversation about the same lines:
<conversation>
%s
</conversation>]]

---The prompt for a request: its text, extra content blocks, and the mode it really runs in.
---@param opts { instruction: string, continues?: { text?: string } }
---@param mode conduit.InlineMode
---@param where { line1: integer, line2: integer, path: string, file?: string, ft: string, code: string }
---`file`: the absolute path, when the agent has conduit's edit tool
---@return string text, table[]? extra, conduit.InlineMode mode
function M.build(opts, mode, where)
    local context = CONTEXT:format(opts.instruction, where.line1, where.line2, where.path, where.ft, where.code)
    if where.file and TOOL_PROMPTS[mode] and not opts.continues and not input.split_command(opts.instruction) then
        context = TOOL_CONTEXT:format(
            where.file,
            opts.instruction,
            where.line1,
            where.line2,
            where.path,
            where.ft,
            where.code
        )
        return TOOL_PROMPTS[mode] .. context, nil, mode
    end
    if opts.continues then
        return PROMPTS.ask .. CONTINUE:format(opts.continues.text or "") .. context, nil, "ask"
    elseif input.split_command(opts.instruction) then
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

local PROJECT_PROMPTS = {
    auto = [[You are working in the user's project from Neovim, with the whole project available to your tools. Do what the request below asks: if it asks for changes, make them in the files with your tools, then summarize what you changed in a few lines; otherwise answer concisely in Markdown.]],
    edit = [[You are working in the user's project from Neovim, with the whole project available to your tools. Make the changes the request below asks for in the files, with your tools, then summarize what you changed in a few lines.]],
    ask = [[You are answering a question about the user's project from Neovim, with the whole project available to your tools. Answer the request below concisely in Markdown. Don't change any files.]],
}

local PROJECT_CONTEXT = [[

Files and context mentioned with @ in the request are attached%s.

Request: %s]]

---The current file, as a context block.
---@param where { path: string, ft: string, code: string }
---@return table
local function file_block(where)
    return {
        type = "text",
        text = ("<context name=%q>\nThe user is looking at `%s`:\n````%s\n%s\n````\n</context>"):format(
            "current_file",
            where.path,
            where.ft,
            where.code
        ),
    }
end

---The prompt for a request about the whole project (`:Conduit`): the agent
---works with its own tools, the current file attached. Its reply is always an
---answer; changes land in the files through the agent's tools.
---@param opts { instruction: string, continues?: { text?: string } }
---@param mode conduit.InlineMode
---@param where? { path: string, ft: string, code: string } The current file, if there is one
---@return string text, table[]? extra, conduit.InlineMode mode
function M.build_project(opts, mode, where)
    local extra = where and { file_block(where) } or nil
    if input.split_command(opts.instruction) then
        return opts.instruction, extra, mode
    end
    local note = where and (", and so is the file the user is looking at (`%s`)"):format(where.path) or ""
    local text = PROJECT_PROMPTS[mode] .. PROJECT_CONTEXT:format(note, opts.instruction)
    if opts.continues then
        text = PROJECT_PROMPTS[mode]
            .. CONTINUE:format(opts.continues.text or "")
            .. PROJECT_CONTEXT:format(note, opts.instruction)
    end
    return text, extra, mode
end

return M
