-- conduit.prompt: what's sent for an inline request and reading the reply.
local prompt = require("conduit.prompt")

test("prompt: classifying a streaming reply", function()
    assert(prompt.classify("<rep", "auto") == nil)
    assert(prompt.classify("  <replace>\n", "auto") == "edit")
    assert(prompt.classify("The function", "auto") == "answer")
    assert(prompt.classify("anything", "edit") == "edit" and prompt.classify("<replace>", "ask") == "answer")
end)

test("prompt: replacements, progress and answer endings", function()
    assert(prompt.extract_replacement("<replace>\n```lua\nx = 1\n```\n</replace>") == "x = 1")
    assert(vim.deep_equal(prompt.replacement_lines("```\na\nb\n```"), { "a", "b" }))
    assert(prompt.edit_progress("<replace>\n```lua\none\n") == "writing · 1 line")
    assert(prompt.answer_suffix("boom") == "\n\n> error: boom" and prompt.answer_suffix(nil, true) == "\n\n> cancelled")
    assert(prompt.answer_suffix() == nil)
    assert(prompt.with_follow_up("A", "why?") == "A\n\n---\n\n**You:** why?\n\n")
end)

test("prompt: building requests", function()
    local where = { line1 = 1, line2 = 2, path = "a.lua", ft = "lua", code = "x" }
    local text, extra, mode = prompt.build({ instruction = "fix it" }, "edit", where)
    assert(mode == "edit" and extra == nil and text:find("Request: fix it", 1, true) and text:find("<replace>"))
    text, extra, mode = prompt.build({ instruction = "/review" }, "auto", where)
    assert(text == "/review" and mode == "ask" and extra and extra[1].text:find('<context name="selection">'))
    text, _, mode = prompt.build({ instruction = "and?", continues = { text = "before" } }, "edit", where)
    assert(mode == "ask" and text:find("<conversation>\nbefore", 1, true))
end)
