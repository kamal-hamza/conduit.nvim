--- Diffs between versions of a file: hunks, unified diffs, accepting and
--- rejecting single hunks, and undoing an agent's reported edits. Pure.
local hunks = require("conduit.diff.hunks")
local undo = require("conduit.diff.undo")

return {
    hunks = hunks.hunks,
    unified = hunks.unified,
    hunk_at = hunks.hunk_at,
    splice = hunks.splice,
    accept_hunk = hunks.accept_hunk,
    reject_hunk = hunks.reject_hunk,
    undo_edits = undo.undo_edits,
}
