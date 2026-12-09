-- conduit.diff: hunks, moving single hunks, undoing reported edits.
local diff = require("conduit.diff")

test("diff: hunks and unified diffs", function()
    assert(#diff.hunks("a\n", "a\n") == 0)
    local hunks = diff.hunks("a\nb\nc\n", "a\nB\nc\nd\n")
    assert(#hunks == 2, vim.inspect(hunks))
    assert(hunks[1].old_start == 2 and hunks[1].new_count == 1)
    assert(diff.unified("a\n", "a\n") == "")
    assert(diff.unified("a\n", "b\n"):find("-a\n+b", 1, true))
end)

test("diff: hunk_at finds the hunk covering a line", function()
    local hunks = diff.hunks("a\nb\nc\n", "a\nB\nc\n")
    assert(diff.hunk_at(hunks, 2) == hunks[1])
    assert(diff.hunk_at(hunks, 3) == nil)
end)

test("diff: accepting and rejecting one hunk", function()
    local baseline, current = { "a", "b", "c", "d" }, { "a", "B", "c", "d", "e" }
    local hunks = diff.hunks(table.concat(baseline, "\n") .. "\n", table.concat(current, "\n") .. "\n")
    -- Accept the change to b only: the baseline moves forward for that hunk.
    assert(vim.deep_equal(diff.accept_hunk(baseline, current, hunks[1]), { "a", "B", "c", "d" }))
    -- Accept the added line (no old lines): it goes after the line it follows.
    assert(vim.deep_equal(diff.accept_hunk(baseline, current, hunks[2]), { "a", "b", "c", "d", "e" }))
    -- Reject the added line: remove it from the current text.
    local first, count, old = diff.reject_hunk(baseline, hunks[2])
    assert(vim.deep_equal(diff.splice(current, first, count, old), { "a", "B", "c", "d" }))
    first, count, old = diff.reject_hunk(baseline, hunks[1])
    assert(vim.deep_equal(diff.splice(current, first, count, old), { "a", "b", "c", "d", "e" }))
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
