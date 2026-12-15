--- Mention chips in prompts: each `@` mention that refers to something is drawn
--- as a chip (an icon and a short name) over its text. The text stays in the
--- buffer as typed, so sending, undo, yank and completion all see the full
--- path: a chip is an extmark that conceals the text and draws itself as
--- inline virtual text. Labels and colours come from `model`.
local component = require("conduit.ui.component")
local config = require("conduit.config")
local hl = require("conduit.ui.hl")
local icons = require("conduit.ui.icons")
local input = require("conduit.input")
local mentions = require("conduit.mentions")
local model = require("conduit.model")
local specials = require("conduit.mentions.specials")

local M = {}

M.ns = vim.api.nvim_create_namespace("conduit.chips")

---@class conduit.ChipTargetAt: conduit.ChipTarget
---@field abs? string Absolute path, for files and directories

---@class conduit.ChipState
---@field win integer
---@field root string Directory relative mentions resolve against (as when sending)
---@field paths table<string, conduit.ChipTargetAt|false> Resolved paths by name as written; false if missing
---@field spans table<integer, conduit.MentionSpan[]> Chips drawn, by 0-based row
---@field key? string What's drawn, to skip redrawing the same chips
---@field cursor? [integer, integer] Last cursor position, to tell which way it moved
---@field typing? [integer, integer] Where text was just typed (0-based row, byte column)
---@field drawn table<string, true> Chips drawn last time, by `row:start:name`

---@type table<integer, conduit.ChipState>
local states = {}

---What a mention refers to, if anything. Specials are looked up each time
---(their summary changes); paths are stat'ed once per prompt.
---@param state conduit.ChipState
---@param name string
---@return conduit.ChipTargetAt?
local function resolve(state, name)
    if specials.all[name] then
        return { kind = "special", name = name }
    end
    local hit = state.paths[name]
    if hit ~= nil then
        return hit or nil
    end
    local expanded = name:gsub("^~", vim.env.HOME or "~")
    local abs = vim.fs.normalize(vim.startswith(expanded, "/") and expanded or vim.fs.joinpath(state.root, expanded))
    local stat = vim.uv.fs_stat(abs)
    local target = false ---@type conduit.ChipTargetAt|false
    if stat then
        local kind = stat.type == "directory" and "dir" or input.is_image_name(abs) and "image" or "file"
        target = { kind = kind, name = vim.fs.relpath(state.root, abs) or abs, abs = abs }
    end
    state.paths[name] = target
    return target or nil
end

---A special's summary and whether it would send anything (see `Special.chip`).
---@param target conduit.ChipTargetAt
---@param ctx conduit.MentionCtx
local function describe_special(target, ctx)
    local special = specials.all[target.name]
    if not (special and special.chip) then
        return
    end
    local ok, chip = pcall(special.chip, ctx)
    if ok and type(chip) == "table" then
        target.summary, target.empty, target.icon_name = chip.summary, chip.empty, chip.icon_name
    end
end

---@param target conduit.ChipTarget
---@return string
local function accent_group(target)
    if target.empty then
        return "ConduitMentionChipEmpty"
    elseif target.kind == "dir" then
        return "ConduitMentionChipDir"
    elseif target.kind == "special" then
        return "ConduitMentionChipSpecial"
    end
    return "ConduitMentionChip"
end

---@param target conduit.ChipTargetAt
---@return string icon, string? hl
local function chip_icon(target)
    if target.icon_name then
        return icons.get(target.icon_name, "file")
    end
    return icons.get(target.abs or target.name, target.kind)
end

---@param row integer
---@param span conduit.MentionSpan
---@return string
local function chip_id(row, span)
    return ("%d:%d:%s"):format(row, span.start, span.name)
end

---Redraw the chips in `buf`. A new mention that's still being typed (text was
---just typed right after it) stays text, so the path shows while completing.
---One that's already a chip stays one, so backspacing up to it and then once
---more deletes it whole.
---@param buf integer
function M.refresh(buf)
    local state = states[buf]
    if not state or not vim.api.nvim_buf_is_valid(buf) then
        return
    end
    local typing_row, typing_col = unpack(state.typing or {})

    local found = {} ---@type { row: integer, span: conduit.MentionSpan, target: conduit.ChipTargetAt }[]
    for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        local row = i - 1
        local spans = input.mention_spans(line, function(name)
            return resolve(state, name)
        end)
        for _, span in ipairs(spans) do
            local typed = row == typing_row and span.finish == typing_col
            if not typed or state.drawn[chip_id(row, span)] then
                -- A copy: specials get this keystroke's summary, paths keep their cached target clean.
                table.insert(found, { row = row, span = span, target = vim.deepcopy(span.target) })
            end
        end
    end

    local ctx = { root = state.root, buf = mentions.last_file_buf() } ---@type conduit.MentionCtx
    local targets = {} ---@type conduit.ChipTargetAt[]
    for i, f in ipairs(found) do
        if f.target.kind == "special" then
            describe_special(f.target, ctx)
        end
        targets[i] = f.target
    end
    local labels = model.chip_labels(targets)

    local marks = {} ---@type { row: integer, span: conduit.MentionSpan, chunks: conduit.Chunks }[]
    local keys = {} ---@type string[]
    for i, f in ipairs(found) do
        local target = f.target
        local accent = accent_group(target)
        local icon, icon_hl = chip_icon(target)
        local spans = component.render("MentionChip", {
            label = labels[i],
            hl = hl.chip_group(accent),
            icon = icon,
            icon_hl = icon_hl and hl.chip_group(accent, icon_hl) or nil,
            kind = target.kind,
            name = target.name,
            empty = target.empty,
        })
        local chunks = model.chunks(spans)
        marks[i] = { row = f.row, span = f.span, chunks = chunks }
        keys[i] = ("%d:%d:%d:%s"):format(f.row, f.span.start, f.span.finish, model.render_key(spans))
    end

    local key = table.concat(keys, "\n")
    if key == state.key then
        return
    end
    state.key = key
    state.spans = {}
    state.drawn = {}
    vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
    for _, m in ipairs(marks) do
        vim.api.nvim_buf_set_extmark(buf, M.ns, m.row, m.span.start, {
            end_col = m.span.finish,
            conceal = "",
            virt_text = m.chunks,
            virt_text_pos = "inline",
            undo_restore = false,
        })
        state.spans[m.row] = state.spans[m.row] or {}
        table.insert(state.spans[m.row], m.span)
        state.drawn[chip_id(m.row, m.span)] = true
    end
end

---The chip on 0-based `row` that `pred` picks, if any.
---@param buf integer
---@param row integer
---@param pred fun(span: conduit.MentionSpan): boolean
---@return conduit.MentionSpan?
local function find_chip(buf, row, pred)
    local state = states[buf]
    for _, span in ipairs(state and state.spans[row] or {}) do
        if pred(span) then
            return span
        end
    end
end

---Keep the cursor off a chip's hidden text: it would look stuck there while
---moving through bytes nobody sees. It jumps to the edge it was heading for.
---@param buf integer
local function guard_cursor(buf)
    local state = states[buf]
    if not state or vim.api.nvim_get_current_win() ~= state.win then
        return
    end
    local row, col = unpack(vim.api.nvim_win_get_cursor(state.win))
    local prev = state.cursor
    local span = find_chip(buf, row - 1, function(s)
        return col > s.start and col < s.finish
    end)
    if span then
        local target ---@type integer
        if prev and prev[1] == row and prev[2] ~= col then
            target = prev[2] < col and span.finish or span.start
        else
            target = (col - span.start <= span.finish - col) and span.start or span.finish
        end
        -- Normal mode can't sit past the last character.
        local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
        if vim.fn.mode():sub(1, 1) ~= "i" and target >= #line then
            target = span.start
        end
        col = target
        vim.api.nvim_win_set_cursor(state.win, { row, col })
    end
    state.cursor = { row, col }
end

---Delete the chip that `pred` picks at the cursor, as a whole, or press `key`.
---@param buf integer
---@param key string
---@param pred fun(span: conduit.MentionSpan, col: integer): boolean
local function delete_chip_or(buf, key, pred)
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    local span = find_chip(buf, row - 1, function(s)
        return pred(s, col)
    end)
    if not span then
        vim.api.nvim_feedkeys(vim.keycode(key), "n", false)
        return
    end
    vim.api.nvim_buf_set_text(buf, row - 1, span.start, row - 1, span.finish, {})
    vim.api.nvim_win_set_cursor(0, { row, span.start })
end

---Draw chips for the mentions in prompt `buf`, shown in `win`, as they're typed.
---@param buf integer
---@param win integer
function M.attach(buf, win)
    if not config.options.ui.chips then
        return
    end
    hl.setup()
    states[buf] = { win = win, root = vim.fn.getcwd(), paths = {}, spans = {}, drawn = {} }
    -- Level 2: at level 1 a chip's hidden text still takes one blank cell. The
    -- cost is that markdown's own conceals (backticks of `code`) hide too.
    vim.wo[win].conceallevel = 2
    -- Chips stay drawn on the cursor's line, which is every line of a short prompt.
    vim.wo[win].concealcursor = "nvic"

    local group = vim.api.nvim_create_augroup("conduit.chips." .. buf, { clear = true })
    local state = states[buf]
    ---@return [integer, integer]
    local function cursor()
        local pos = vim.api.nvim_win_get_cursor(0)
        return { pos[1] - 1, pos[2] }
    end
    vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
        group = group,
        buffer = buf,
        callback = function()
            state.typing = cursor()
            M.refresh(buf)
        end,
    })
    vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
        group = group,
        buffer = buf,
        callback = function()
            state.typing = nil
            M.refresh(buf)
        end,
    })
    vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
        group = group,
        buffer = buf,
        callback = function()
            -- Moving off a mention that was being typed turns it into a chip. Typing
            -- moves the cursor too, before or after TextChangedI: that keeps `typing`.
            local pos = cursor()
            if state.typing and (state.typing[1] ~= pos[1] or state.typing[2] ~= pos[2]) then
                state.typing = nil
            end
            guard_cursor(buf)
            M.refresh(buf)
        end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", {
        group = group,
        buffer = buf,
        once = true,
        callback = function()
            states[buf] = nil
            pcall(vim.api.nvim_del_augroup_by_id, group)
        end,
    })
    vim.keymap.set("i", "<BS>", function()
        delete_chip_or(buf, "<BS>", function(s, col)
            return s.finish == col
        end)
    end, { buffer = buf, desc = "conduit: delete (a mention chip whole)" })
    vim.keymap.set("i", "<Del>", function()
        delete_chip_or(buf, "<Del>", function(s, col)
            return s.start == col
        end)
    end, { buffer = buf, desc = "conduit: delete forward (a mention chip whole)" })
    M.refresh(buf)
end

---The chips drawn in `buf`, for tests: `{ row, start, finish, text }`.
---@param buf integer
---@return { row: integer, start: integer, finish: integer, text: string }[]
function M.chips(buf)
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, M.ns, 0, -1, { details = true })) do
        local details = m[4] or {}
        local text = {}
        for _, chunk in ipairs(details.virt_text or {}) do
            text[#text + 1] = chunk[1]
        end
        table.insert(out, { row = m[2], start = m[3], finish = details.end_col, text = table.concat(text) })
    end
    return out
end

return M
