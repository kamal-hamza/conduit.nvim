--- Spans: runs of text with an optional highlight group, the output of every
--- component. Turning them into statusline strings, chunks and plain text.
local M = {}

---A run of text with an optional highlight group.
---@class conduit.Span
---@field [1] string
---@field [2]? string
---@field raw? boolean Statusline code (e.g. `%=`), passed through by statusline surfaces and dropped elsewhere

---@alias conduit.Spans conduit.Span[]
---@alias conduit.Chunks [string, string?][]

---Plain text of spans (for tests and width calculations).
---@param spans conduit.Spans
---@return string
function M.spans_text(spans)
    local parts = {}
    for _, span in ipairs(spans) do
        if not span.raw then
            parts[#parts + 1] = span[1]
        end
    end
    return table.concat(parts)
end

---Cheap identity of a render result (spans or lines of spans), so mounts only
---redraw when it changes.
---@param out table
---@return string
function M.render_key(out)
    local parts = {}
    local function collect_parts(t)
        for _, v in ipairs(t) do
            if type(v) == "table" then
                if type(v[1]) == "string" then
                    parts[#parts + 1] = v[1] .. "\1" .. (v[2] or "")
                else
                    parts[#parts + 1] = "\3"
                    collect_parts(v)
                end
            end
        end
    end
    collect_parts(out)
    return table.concat(parts, "\0")
end

---@param s string
---@return string
local function escape(s)
    return (s:gsub("%%", "%%%%"))
end

---Spans as a statusline string (`%#Group#text`). `raw` spans pass through.
---@param spans conduit.Spans
---@return string
function M.statusline(spans)
    local out = {}
    for _, span in ipairs(spans) do
        local text = span[1]
        if not span.raw then
            text = escape(text)
            if span[2] then
                text = ("%%#%s#%s%%*"):format(span[2], text)
            end
        end
        out[#out + 1] = text
    end
    return table.concat(out)
end

---Spans as `{ text, hl }` chunks for extmarks and float titles.
---@param spans conduit.Spans
---@return conduit.Chunks
function M.chunks(spans)
    local out = {}
    for _, span in ipairs(spans) do
        if not span.raw then
            out[#out + 1] = { span[1], span[2] }
        end
    end
    return out
end

---Footer chunks for key hints, e.g. `{ { "<CR>", "send" }, { "q", "close" } }`.
---@param hints [string, string][] `{ key, description }` pairs
---@return conduit.Chunks
function M.key_hint_chunks(hints)
    local chunks = { { " " } } ---@type conduit.Chunks
    for i, hint in ipairs(hints) do
        if i > 1 then
            table.insert(chunks, { "  " })
        end
        table.insert(chunks, { hint[1], "ConduitHintKey" })
        table.insert(chunks, { " " .. hint[2], "ConduitHintDesc" })
    end
    table.insert(chunks, { " " })
    return chunks
end

return M
