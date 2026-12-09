-- conduit.diff: unified diffs and undoing reported edits.
local diff = require("conduit.diff")

test("diff: unified diffs", function()
    assert(diff.unified("a\n", "a\n") == "")
    assert(diff.unified("a\n", "b\n"):find("-a\n+b", 1, true))
end)

test("diff: undoing reported edits", function()
    local before, created = diff.undo_edits("x = 2\ny = 3", {
        { old_text = "x = 1\n", new_text = "x = 2\n" },
        { old_text = "y = 1", new_text = "y = 3" },
    })
    assert(before == "x = 1\ny = 1" and not created, before)
    -- New text that appears twice is left alone: undoing the wrong copy would corrupt the file.
    before = diff.undo_edits("a\na", { { old_text = "b", new_text = "a" } })
    assert(before == nil)
    local _, made = diff.undo_edits("new file", { { new_text = "new file\n" } })
    assert(made)
end)
