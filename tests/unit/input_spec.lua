-- conduit.input: reading what's typed in a prompt.
local input = require("conduit.input")

test("input: mention tokens, typed mentions and images", function()
    local tokens = input.mention_tokens("see @a.lua. and @b")
    assert(vim.deep_equal(tokens, { { "a.lua.", "a.lua" }, { "b", "b" } }), vim.inspect(tokens))
    assert(select(2, input.typed_mention("look at @sub/fi")) == "sub/fi")
    assert(input.typed_mention("mail@host") == nil)
    assert(input.is_image_name("x.PNG") and not input.is_image_name("x.lua"))
    assert(input.image_mime("\137PNG\r\n\26\n....") == "image/png")
    assert(input.image_mime("RIFF....WEBP") == "image/webp" and input.image_mime("text") == nil)
end)

test("input: prefixes and commands", function()
    assert(select(2, input.parse_prefix("? why", "auto")) == "ask")
    assert(input.parse_prefix("! fix", "auto") == "fix")
    assert(select(2, input.parse_prefix("? why", nil)) == nil)
    local name, args = input.split_command("/review the diff")
    assert(name == "review" and args == "the diff")
    assert(input.typed_command("/rev", 0) == 1 and input.typed_command("/rev", 1) == nil)
    local typed, spaced = input.command_being_typed("/review ")
    assert(typed == "review" and spaced)
    local cmd = { name = "review", description = "Review", input = { hint = "what" } }
    assert(input.command_doc(cmd) == "**/review** `what`\n\nReview")
    local list = { { name = "compact" }, cmd, { name = "preview" } }
    local fuzzy = function(rest, q)
        return vim.tbl_filter(function(c)
            return c.name:find(q, 1, true) ~= nil
        end, rest)
    end
    local matched = input.matching_commands(list, "rev", fuzzy)
    assert(#matched == 2 and matched[1].name == "review" and matched[2].name == "preview")
    assert(input.find_command(list, "compact") == list[1])
end)

test("input: completion items rank prefixes, then names, dirs and buffers first", function()
    assert(vim.deep_equal(input.parent_dirs({ "a/b/c.lua", "a/d.lua", "e" }), { "a/", "a/b/" }))
    local src = {
        root = "/r",
        files = { "lua/main.lua", "main.lua", "img.png" },
        dirs = { "lua/" },
        buffers = { ["main.lua"] = true },
        specials = { buffer = "the buffer" },
        max = 10,
        fuzzy = function(list, q)
            return vim.tbl_filter(function(s)
                return s:find(q, 1, true) ~= nil
            end, list)
        end,
    }
    local empty = input.completion_items("", src)
    assert(empty[1].kind == "special" and empty[2].word == "main.lua" and empty[3].word == "lua/")
    local items = input.completion_items("ma", src)
    assert(items[1].word == "main.lua" and items[1].kind == "buffer" and items[2].word == "lua/main.lua")
    assert(input.completion_items("im", src)[1].detail == "image")
end)
