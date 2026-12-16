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

test("input: mention spans cover what resolves, without trailing punctuation", function()
    local known = { ["a.lua"] = "A", ["lua/"] = "L", diagnostics = "D" }
    local function resolve(name)
        return known[name]
    end
    local line = "@a.lua, see @lua/ and @nope mail@a.lua @diagnostics."
    local spans = input.mention_spans(line, resolve)
    assert(#spans == 3, vim.inspect(spans))
    assert(spans[1].start == 0 and spans[1].finish == 6 and spans[1].name == "a.lua" and spans[1].target == "A")
    assert(line:sub(spans[2].start + 1, spans[2].finish) == "@lua/", vim.inspect(spans[2]))
    assert(line:sub(spans[3].start + 1, spans[3].finish) == "@diagnostics", vim.inspect(spans[3]))
    -- A name that resolves as written keeps its punctuation (files can end in a dot).
    known["a.lua,"] = "comma"
    assert(input.mention_spans("@a.lua,", resolve)[1].target == "comma")
    assert(#input.mention_spans("@... and @", resolve) == 0)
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
    -- Case is ignored: the fuzzy matcher gets the query lowercased.
    matched = input.matching_commands(list, "REV", fuzzy)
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
    -- Case is ignored for files, buffers and specials alike.
    items = input.completion_items("MA", src)
    assert(items[1].word == "main.lua" and items[2].word == "lua/main.lua", vim.inspect(items))
    assert(input.completion_items("BUF", src)[1].word == "buffer")
end)

test("input: completion targets, LSP items and engines", function()
    local t = assert(input.completion_target("hi @lua/co", 0))
    assert(t.kind == "mention" and t.start == 4 and t.query == "lua/co", vim.inspect(t))
    local c = assert(input.completion_target("/rev", 0))
    assert(c.kind == "command" and c.start == 1 and c.query == "rev")
    assert(input.completion_target("/rev", 1) == nil and input.completion_target("a@b", 0) == nil)

    local range = input.completion_range(0, t, 10)
    local dir = input.mention_completion({ word = "lua/", kind = "dir", path = "/p/lua/" }, 1, range)
    assert(dir.kind == 19 and dir.textEdit.newText == "lua/" and dir.command, vim.inspect(dir))
    local file = input.mention_completion({ word = "a.lua", kind = "buffer", detail = "open buffer" }, 2, range)
    assert(file.kind == 17 and file.sortText == "0002" and not file.command, vim.inspect(file))
    -- Files and specials end with a space, so they become chips once accepted; directories don't.
    assert(file.textEdit.newText == "a.lua ", vim.inspect(file.textEdit))
    local special = input.mention_completion({ word = "diff", kind = "special" }, 3, range)
    assert(special.textEdit.newText == "diff ", vim.inspect(special.textEdit))
    local cmd = input.command_completion({ name = "review", input = { hint = "what" } }, 1, range)
    assert(cmd.label == "/review" and cmd.textEdit.newText == "review ", vim.inspect(cmd))
    -- filterText carries the case typed, so case-sensitive engines keep the item.
    assert(input.mention_completion({ word = "README.md", kind = "file" }, 1, range, "read").filterText == "readME.md")
    assert(input.command_completion({ name = "review" }, 1, range, "Rev").filterText == "Review")
    assert(input.completion_filter_text("lua/Foo.lua", "lfo") == "lua/foo.lua")
    assert(input.completion_filter_text("main.lua", "xyz") == "main.lua")

    assert(input.file_preview("a\nb\nc", "lua", 2) == "```lua\na\nb\n```")
    assert(input.file_preview("bin\0ary", "", 2) == nil)

    local none = {}
    assert(input.pick_engine("auto", none) == "native")
    assert(input.pick_engine("auto", { coc = true, blink = true }) == "coc")
    assert(select(2, input.pick_engine("auto", { cmp = true })) == "cmp")
    assert(select(2, input.pick_engine("lsp", none)) == "builtin")
    assert(input.pick_engine(false, { blink = true }) == false)
    assert(input.pick_engine("native", { blink = true }) == "native")
end)

test("input: where the @ file list comes from", function()
    local function env(git, ...)
        local executable = { git = true }
        for _, name in ipairs({ ... }) do
            executable[name] = true
        end
        return { git = git, executable = executable }
    end
    local function kind(setting, e)
        local plan, problem = input.file_source(setting, e)
        return plan.kind, problem
    end
    assert(kind("auto", env(true, "fd", "rg")) == "git")
    assert(kind("auto", env(false, "fd", "rg")) == "fd")
    assert(input.file_source("auto", env(false, "fdfind")).argv[1] == "fdfind")
    assert(kind("auto", env(false, "rg")) == "rg")
    assert(kind("auto", env(false)) == "walk")
    assert(kind(nil, env(false)) == "walk")
    assert(kind("rg", env(true, "fd", "rg")) == "rg", "a named tool wins over git")
    assert(kind("walk", env(true)) == "walk")
    local k, problem = kind("fd", env(true))
    assert(k == "walk" and problem == "fd isn't on PATH")
    k, problem = kind("git", env(false))
    assert(k == "walk" and problem == "not a git repository")
    k, problem = kind("nope", env(true))
    assert(k == "walk" and problem:find("unknown", 1, true))
    local plan = input.file_source({ "fd", "-t", "f" }, env(false))
    assert(plan.kind == "command" and plan.argv[1] == "fd")
    assert(kind({}, env(false)) == "walk")
    local fn = function()
        return {}
    end
    assert(input.file_source(fn, env(false)).fn == fn)
    assert(input.describe_file_source(input.file_source("auto", env(false, "rg")), "auto") == "rg (auto)")
    assert(input.describe_file_source(plan, plan.argv) == "`fd -t f`")
end)

test("input: a file source's output as relative paths", function()
    local files, truncated =
        input.file_list("./a.lua\r\n/root/b/c.lua\n\n/elsewhere/d.lua\n../e.lua\na.lua\nsub/\nf.lua\n", "/root/", 10)
    assert(vim.deep_equal(files, { "a.lua", "b/c.lua", "f.lua" }), vim.inspect(files))
    assert(not truncated)
    files, truncated = input.file_list({ "a", "b", "c" }, "/root", 2)
    assert(vim.deep_equal(files, { "a", "b" }) and truncated)
end)
