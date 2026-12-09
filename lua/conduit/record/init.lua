--- History entries and reviewed files as data: merging the stored records,
--- building entries from what a request did, scopes and filters, labels,
--- markdown and quickfix items. Pure: `history` stores, the UI shows.
local entries = require("conduit.record.entries")
local format = require("conduit.record.format")
local review = require("conduit.record.review")
local scope = require("conduit.record.scope")

return {
    merge_records = entries.merge_records,
    project_file_name = entries.project_file_name,
    change_line = entries.change_line,
    activity = entries.activity,
    edit_range = entries.edit_range,
    location_label = format.location_label,
    entry_markdown = format.entry_markdown,
    qf_items = format.qf_items,
    in_scope = scope.in_scope,
    default_scope = scope.default_scope,
    entries_in_scope = scope.entries_in_scope,
    matches_query = scope.matches_query,
    step_entry = scope.step_entry,
    file_outcome = review.file_outcome,
    review_qf_items = review.review_qf_items,
}
