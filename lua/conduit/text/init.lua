--- Text helpers: lines, UTF-8, terminal output, markdown and short labels.
--- Pure: strings in, strings out.
local lines = require("conduit.text.lines")
local markdown = require("conduit.text.markdown")
local terminal = require("conduit.text.terminal")
local utf8 = require("conduit.text.utf8")

return {
    split_lines = lines.split_lines,
    join_lines = lines.join_lines,
    strip_trailing_newline = lines.strip_trailing_newline,
    first_line = lines.first_line,
    clip_lines = lines.clip_lines,
    age = lines.age,
    first_difference = lines.first_difference,
    sanitize_utf8 = utf8.sanitize,
    drop_partial_utf8_prefix = utf8.drop_partial_prefix,
    tail_bytes = utf8.tail_bytes,
    display_lines = terminal.display_lines,
    last_code_block = markdown.last_code_block,
    streamed_code_lines = markdown.streamed_code_lines,
}
