--- Inline requests as text: the prompt sent to the agent, and reading its
--- reply (edit or answer, the replacement lines). Pure.
local build = require("conduit.prompt.build")
local reply = require("conduit.prompt.reply")

return {
    REPLACE = reply.REPLACE,
    build = build.build,
    classify = reply.classify,
    extract_replacement = reply.extract_replacement,
    replacement_lines = reply.replacement_lines,
    edit_progress = reply.edit_progress,
    answer_suffix = reply.answer_suffix,
    with_follow_up = reply.with_follow_up,
}
