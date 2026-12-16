-- conduit.edits: the agent's file tools, text replacements and locks.
local edits = require("conduit.edits")

local replace, tools, locks = edits.replace, edits.tools, edits.locks

test("edits: replace finds exact, unique text and explains what's wrong", function()
    assert(replace.replace("a\nb\nc\n", "b", "B") == "a\nB\nc\n")
    local _, missing = replace.replace("a\n", "x", "y")
    assert(missing and missing:find("not found", 1, true))
    local _, many = replace.replace("x x", "x", "y")
    assert(many and many:find("2 places", 1, true))
    assert(replace.replace("x x", "x", "y", true) == "y y")
    local _, same = replace.replace("x", "x", "x")
    assert(same and same:find("same", 1, true))
    -- An empty old_string only creates: it can't replace a whole file by accident.
    assert(replace.replace("", "", "new\n") == "new\n")
    assert(select(2, replace.replace("old", "", "new")))
    -- Magic characters are plain text.
    assert(replace.replace("a.b%c", ".b%", "-") == "a-c")
end)

test("edits: rows_of covers every occurrence, not the line after a trailing newline", function()
    local text = "one\ntwo\nthree\nfour\n"
    assert(select(1, replace.rows_of(text, "two")) == 1 and select(2, replace.rows_of(text, "two")) == 1)
    local first, last = replace.rows_of(text, "two\nthree\n")
    assert(first == 1 and last == 2, ("%s %s"):format(first, last))
    first, last = replace.rows_of("x\ny\nx\n", "x")
    assert(first == 0 and last == 2)
    assert(replace.rows_of(text, "nope") == nil and replace.rows_of(text, "") == nil)
end)

test("edits: changed_rows is the smallest run of lines that differs", function()
    local first, old_stop, new_stop = replace.changed_rows({ "a", "b", "c" }, { "a", "B", "B2", "c" })
    assert(first == 1 and old_stop == 2 and new_stop == 3)
    assert(replace.changed_rows({ "a" }, { "a" }) == nil)
    first, old_stop, new_stop = replace.changed_rows({}, { "x" })
    assert(first == 0 and old_stop == 0 and new_stop == 1)
    first, old_stop, new_stop = replace.changed_rows({ "a", "b" }, { "a" })
    assert(first == 1 and old_stop == 2 and new_stop == 1)
end)

test("edits: join, split and numbered lines", function()
    assert(replace.join({ "a", "b" }, true) == "a\nb\n" and replace.join({ "a" }, false) == "a")
    assert(replace.join({}, true) == "")
    local lines, eol = replace.split("a\nb\n")
    assert(vim.deep_equal(lines, { "a", "b" }) and eol)
    assert(replace.numbered({ "x", "y" }, 9) == "     9\tx\n    10\ty")
end)

test("edits: tools are recognised by the names the agent gives them", function()
    assert(tools.short_name("mcp__conduit__edit") == "edit" and tools.short_name("edit") == "edit")
    assert(tools.short_name("mcp__other__edit") == nil and tools.short_name("mcp__conduit__nope") == nil)
    assert(tools.tool_of_call({ _meta = { claudeCode = { toolName = "mcp__conduit__write" } } }) == "write")
    assert(tools.tool_of_call({ name = "mcp__conduit__read" }) == "read")
    -- Claude's own Edit isn't conduit's.
    assert(tools.tool_of_call({ name = "Edit" }) == nil)
    local disallowed = tools.session_meta().claudeCode.options.disallowedTools
    assert(vim.tbl_contains(disallowed, "Edit") and vim.tbl_contains(disallowed, "Write"))
end)

test("edits: tool arguments are checked against the schema", function()
    assert(tools.check_arguments("edit", { file_path = "a", old_string = "x", new_string = "y" }))
    assert(select(2, tools.check_arguments("edit", { file_path = "a", old_string = "x" })) == "missing new_string")
    assert(select(2, tools.check_arguments("read", { file_path = 1 })) == "file_path must be a string")
    assert(select(2, tools.check_arguments("read", { file_path = "a", extra = true })))
    assert(select(2, tools.check_arguments("nope", {})))
end)

test("edits: locks know which changes touch them and where they move", function()
    local lock = { first = 2, last = 3 }
    assert(locks.contains(lock, 2) and locks.contains(lock, 3) and not locks.contains(lock, 4))
    -- Changes to a locked row, or lines inserted between locked rows, touch it.
    assert(locks.is_touched(lock, 3, 4) and locks.is_touched(lock, 0, 3) and locks.is_touched(lock, 3, 3))
    -- Lines inserted right before (`O`) or after (`o`) don't, nor changes elsewhere.
    assert(not locks.is_touched(lock, 2, 2) and not locks.is_touched(lock, 4, 4) and not locks.is_touched(lock, 0, 2))
    -- Changes above move it.
    assert(select(1, locks.shifted(lock, 0, 1, 3)) == 4 and select(2, locks.shifted(lock, 0, 1, 3)) == 5)
    assert(select(1, locks.shifted(lock, 5, 6, 9)) == 2)
    -- conduit replacing lines under it: it covers what replaced them.
    local first, last = locks.covering(lock, 3, 5, 6)
    assert(first == 2 and last == 5, ("%d %d"):format(first, last))
end)

test("edits: splice keeps a copy of the buffer's lines and returns what a change replaced", function()
    local shadow = { "a", "b", "c" }
    local old = locks.splice(shadow, 1, 2, { "B", "B2" })
    assert(vim.deep_equal(old, { "b" }) and vim.deep_equal(shadow, { "a", "B", "B2", "c" }))
    old = locks.splice(shadow, 0, 0, { "top" })
    assert(#old == 0 and shadow[1] == "top" and #shadow == 5)
    old = locks.splice(shadow, 3, 5, {})
    assert(vim.deep_equal(old, { "B2", "c" }) and #shadow == 3)
end)
