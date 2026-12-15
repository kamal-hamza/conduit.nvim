--- conduit's built-in components. Each is a pure function of its props; see
--- `conduit.ui.component` for how they are rendered and mounted.
local component = require("conduit.ui.component")
local hl = require("conduit.ui.hl")
local text = require("conduit.text")

local define = component.define
local M = {}

---Key list for `g?`. Props: `title`, `entries` (`{ key, description }` pairs), `query?`.
define({
    name = "HelpFloat",
    render = function(p)
        local width = 0
        for _, e in ipairs(p.entries) do
            width = math.max(width, vim.fn.strdisplaywidth(e[1]))
        end
        local lines = {} ---@type conduit.Spans[]
        lines[#lines + 1] = { { " " .. p.title, "ConduitTitleText" } }
        if p.query and p.query ~= "" then
            lines[#lines][2] = { "  /" .. p.query, "ConduitMuted" }
        end
        for _, e in ipairs(p.entries) do
            local pad = (" "):rep(width - vim.fn.strdisplaywidth(e[1]))
            lines[#lines + 1] = { { " " .. e[1] .. pad, "ConduitHintKey" }, { "  " .. e[2], "ConduitHintDesc" } }
        end
        if #p.entries == 0 then
            lines[#lines + 1] = { { " no matching keys", "ConduitMuted" } }
        end
        return lines
    end,
})

---Rows of the keyboard picker. Props: `model` (`conduit.PickerModel`).
define({
    name = "Picker",
    render = function(p)
        local model = p.model ---@type conduit.PickerModel
        local lines = {} ---@type conduit.Spans[]
        if model.query ~= "" then
            lines[#lines + 1] = { { " /" .. model.query, "ConduitMuted" } }
        end
        for i, item in ipairs(model.filtered) do
            local current = model.current ~= nil and item.value == model.current
            local row = {
                { i <= 9 and (" %d "):format(i) or "   ", "ConduitPickerIndex" },
                { current and (hl.glyph("current") .. " ") or "  ", "ConduitPickerCurrent" },
                { item.label, i == model.cursor and "ConduitPickerCursor" or nil },
            } ---@type conduit.Spans
            if item.description and item.description ~= "" then
                row[#row + 1] = { "  " .. item.description, "ConduitMuted" }
            end
            lines[#lines + 1] = row
        end
        if #model.filtered == 0 then
            lines[#lines + 1] = { { "   no matches", "ConduitMuted" } }
        end
        return lines
    end,
})

---Inline prompt title, one plain line: `model/effort · mode`. Empty when
---there's nothing to show. Props: `model?`, `effort?`, `mode?`.
define({
    name = "PromptTitle",
    render = function(p)
        local opts = vim.tbl_filter(function(v)
            return v ~= ""
        end, { p.model or "", p.effort or "" })
        local parts = vim.tbl_filter(function(v)
            return v ~= ""
        end, { table.concat(opts, "/"), p.mode or "" })
        if #parts == 0 then
            return {}
        end
        return { { table.concat(parts, " · "), "ConduitPromptInfo" } }
    end,
})

---An `@` mention in a prompt, drawn over its text. Props: `label`, `hl` (the
---chip's group), `icon` ("" for none), `icon_hl?`, `kind` (`file`, `dir`,
---`image`, `special`), `name` (path or special name), `empty?`.
define({
    name = "MentionChip",
    render = function(p)
        if p.icon == "" then
            return { { " " .. p.label .. " ", p.hl } }
        end
        return { { " " .. p.icon .. " ", p.icon_hl or p.hl }, { p.label .. " ", p.hl } }
    end,
})

local format_age = text.age
M.age = format_age

local KIND_HL = { answer = "ConduitHistoryAnswer", edit = "ConduitHistoryEdit", change = "ConduitHistoryChange" }

---One history entry. Props: `entry` (`conduit.HistoryEntry`), `now`, `cursor?`.
define({
    name = "HistoryLine",
    render = function(p)
        local e = p.entry ---@type conduit.HistoryEntry
        local glyph = hl.glyph(e.kind)
        local name = e.file ~= "" and vim.fn.fnamemodify(e.file, ":~:.") or "[No Name]"
        local where = (e.kind == "change" or e.project) and name or ("%s:%d"):format(name, e.line1 or 1)
        local prompt = (e.prompt:gsub("\n.*", ""))
        if e.kind == "change" then
            local what = e.created and "created" or e.deleted_file and "deleted" or "changed"
            prompt = prompt ~= "" and ("%s · %s"):format(what, prompt) or what
        end
        local outcome = e.outcome and e.outcome ~= "pending" and (" " .. e.outcome) or ""
        return {
            { " " .. glyph .. " ", KIND_HL[e.kind] or "ConduitHistoryAnswer" },
            { where .. "  ", "ConduitContext" },
            { prompt, p.cursor and "ConduitPickerCursor" or nil },
            { outcome, "ConduitMuted" },
            { "  " .. format_age(math.floor(math.max(0, p.now - e.time))), "ConduitMuted" },
        }
    end,
})

return M
