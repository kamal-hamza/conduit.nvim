--- What the user types in a prompt: `@` mentions, `/` commands, the `?`/`!`
--- mode prefix, and ranking completions for them. Pure: the mentions and
--- commands modules resolve and attach things, this only reads text.
local commands = require("conduit.input.commands")
local complete = require("conduit.input.complete")
local files = require("conduit.input.files")
local mentions = require("conduit.input.mentions")
local rank = require("conduit.input.rank")

return {
    PATH_CHARS = mentions.PATH_CHARS,
    mention_tokens = mentions.mention_tokens,
    typed_mention = mentions.typed_mention,
    mention_spans = mentions.mention_spans,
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
    COMPLETION_KINDS = complete.KINDS,
    TRIGGER_CHARACTERS = complete.TRIGGER_CHARACTERS,
    completion_target = complete.target,
    completion_range = complete.range,
    mention_completion = complete.mention_item,
    command_completion = complete.command_item,
    completion_filter_text = complete.filter_text,
    file_preview = complete.file_preview,
    pick_engine = complete.pick_engine,
    file_source = files.file_source,
    file_list = files.file_list,
    describe_file_source = files.describe,
}
