-- conduit.model: headless UI state and spans.
local model = require("conduit.model")

test("model: spans as text, statusline and chunks", function()
    local spans = { { "100%", "Group" }, { "%=", raw = true }, { "x" } }
    assert(model.spans_text(spans) == "100%x")
    assert(model.statusline(spans) == "%#Group#100%%%*%=x")
    assert(vim.deep_equal(model.chunks(spans), { { "100%", "Group" }, { "x" } }))
    assert(model.render_key({ { "a", "G" } }) ~= model.render_key({ { "a" } }))
    local hints = model.key_hint_chunks({ { "q", "close" } })
    assert(hints[2][1] == "q" and hints[3][1] == " close")
end)

test("model: blending colours the way floats blend", function()
    assert(model.blend(0x000000, 0x14161b, 60) == 0x0c0d10)
    assert(model.blend(0xffffff, 0x000000, 0) == 0xffffff and model.blend(0xffffff, 0x000000, 100) == 0)
end)

test("model: window sizes", function()
    assert(
        model.sidebar_width(0.5, 100) == 50
            and model.sidebar_width(200, 100) == 80
            and model.sidebar_width(5, 100) == 20
    )
    assert(model.prompt_width({ min = 40, max = 80 }, 60, 200) == 60)
    assert(model.prompt_width({ min = 40, max = 80 }, 10, 30) == 26)
    -- The modal is centred, border included, and narrows on small editors.
    assert(
        vim.deep_equal(model.modal_placement({ min = 50, max = 100 }, 1, 200, 41), { row = 19, col = 49, width = 100 })
    )
    assert(model.modal_placement({ min = 50, max = 100 }, 3, 60, 20).width == 52)
    -- A split narrower than `min`: the modal fits inside it, border included.
    assert(vim.deep_equal(model.modal_placement({ min = 50, max = 100 }, 1, 40, 10), { row = 3, col = 1, width = 36 }))
end)

test("model: history list filters by scope and query", function()
    local entries = {
        { id = "1", time = 1, kind = "answer", file = "/a", line1 = 1, line2 = 1, prompt = "explain" },
        { id = "2", time = 2, kind = "edit", file = "/b", line1 = 1, line2 = 1, prompt = "fix" },
    }
    local list = model.history.new({ entries = entries, file = "/a" })
    assert(list.scope == "buffer" and #list.filtered == 1)
    list:toggle_scope()
    assert(list.scope == "project" and #list.filtered == 2)
    list:filter("fix")
    assert(#list.filtered == 1 and assert(list:selected()).id == "2")
end)
