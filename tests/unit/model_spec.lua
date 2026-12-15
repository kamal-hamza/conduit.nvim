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

test("model: chip labels are short and tell paths apart", function()
    local labels = model.chip_labels({
        { kind = "file", name = "lua/conduit/rpc.lua" },
        { kind = "file", name = "lua/conduit/mentions/init.lua" },
        { kind = "file", name = "lua/conduit/input/init.lua" },
        { kind = "dir", name = "lua/conduit/" },
        { kind = "special", name = "diagnostics", summary = "3" },
        { kind = "special", name = "diff" },
        -- The same file twice isn't a clash.
        { kind = "file", name = "lua/conduit/rpc.lua" },
    })
    assert(
        vim.deep_equal(labels, {
            "rpc.lua",
            "mentions/init.lua",
            "input/init.lua",
            "conduit/",
            "diagnostics · 3",
            "diff",
            "rpc.lua",
        }),
        vim.inspect(labels)
    )
    -- Paths that only differ higher up use as many parents as it takes.
    local deep =
        model.chip_labels({ { kind = "file", name = "a/x/init.lua" }, { kind = "file", name = "b/x/init.lua" } })
    assert(vim.deep_equal(deep, { "a/x/init.lua", "b/x/init.lua" }), vim.inspect(deep))
end)

test("model: chip colours tint the theme's accent", function()
    local chip = model.chip_colors({ fg = 0x4080ff, ctermfg = 12 }, 0x101010)
    assert(chip.fg == 0x4080ff and chip.bg == model.blend(0x4080ff, 0x101010, 80), vim.inspect(chip))
    local cterm = assert(chip.cterm)
    assert(chip.ctermfg == 12 and cterm.underline and not chip.underline, "underlined without truecolor only")
    -- A background the user gave the accent is kept.
    local own = model.chip_colors({ fg = 1, bg = 2, ctermbg = 3 }, 0x101010)
    assert(own.bg == 2 and own.ctermbg == 3 and own.cterm == nil, vim.inspect(own))
    -- A background that's only the editor's (themes set it on every group) still gets the tint.
    local plain = model.chip_colors({ fg = 0x4080ff, bg = 0x1f1f1f }, 0x101010, { 0x1f1f1f })
    assert(plain.bg == chip.bg, vim.inspect(plain))
    -- Nothing to tint over (transparent floats): underlined instead.
    local bare = model.chip_colors({ fg = 0x4080ff }, nil)
    assert(bare.bg == nil and bare.underline, vim.inspect(bare))
    -- Icons keep their plugin's colour on the chip's background.
    local icon = model.chip_icon_colors({ fg = 0x51a0cf }, chip)
    assert(icon.fg == 0x51a0cf and icon.bg == chip.bg and icon.ctermfg == 12, vim.inspect(icon))
end)

test("model: picking the icon plugin", function()
    local none = {}
    assert(model.pick_icon_provider("auto", none) == false)
    assert(model.pick_icon_provider("auto", { mini = true }) == "mini")
    assert(model.pick_icon_provider("auto", { devicons = true, mini = true }) == "devicons")
    -- Named ones are used even when not loaded yet (lazy-loaded plugins).
    assert(model.pick_icon_provider("mini", none) == "mini")
    assert(model.pick_icon_provider(false, { devicons = true }) == false)
    assert(model.pick_icon_provider(function() end, none) == "custom")
end)
