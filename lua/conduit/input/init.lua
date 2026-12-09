--- What the user types in a prompt: `@` mentions, `/` commands, the `?`/`!`
--- mode prefix, and ranking completions for them. Pure: the mentions and
--- commands modules resolve and attach things, this only reads text.
local commands = require("conduit.input.commands")
local mentions = require("conduit.input.mentions")
local rank = require("conduit.input.rank")

return {
    PATH_CHARS = mentions.PATH_CHARS,
    mention_tokens = mentions.mention_tokens,
    typed_mention = mentions.typed_mention,
    is_image_name = mentions.is_image_name,
    image_mime = mentions.image_mime,
    parse_prefix = commands.parse_prefix,
    split_command = commands.split_command,
    typed_command = commands.typed_command,
    command_being_typed = commands.command_being_typed,
    input_hint = commands.input_hint,
    command_doc = commands.command_doc,
    find_command = commands.find_command,
    matching_commands = commands.matching_commands,
    parent_dirs = rank.parent_dirs,
    completion_items = rank.completion_items,
}
