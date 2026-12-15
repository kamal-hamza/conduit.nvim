--- UI state without the editor: headless models (state, transitions and the
--- actions keys call) and spans, what components render. Views in `ui`
--- subscribe to models and draw spans. Pure.
local chips = require("conduit.model.chips")
local layout = require("conduit.model.layout")
local spans = require("conduit.model.spans")

return {
    store = require("conduit.model.store"),
    picker = require("conduit.model.picker"),
    help = require("conduit.model.help"),
    history = require("conduit.model.history"),
    spans_text = spans.spans_text,
    render_key = spans.render_key,
    statusline = spans.statusline,
    chunks = spans.chunks,
    key_hint_chunks = spans.key_hint_chunks,
    sidebar_width = layout.sidebar_width,
    prompt_width = layout.prompt_width,
    modal_placement = layout.modal_placement,
    blend = require("conduit.model.color").blend,
    chip_labels = chips.chip_labels,
    chip_colors = chips.chip_colors,
    chip_icon_colors = chips.chip_icon_colors,
    pick_icon_provider = chips.pick_icon_provider,
}
