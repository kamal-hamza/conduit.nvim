--- Text replacements as the `edit` tool makes them: find `old_string` in a
--- file's text, build the new text, and work out which lines changed.
local M = {}

---Byte offsets (1-based, inclusive) of every occurrence of `old` in `text`.
---@param text string
---@param old string Not empty
---@return { [1]: integer, [2]: integer }[]
function M.occurrences(text, old)
    local out = {}
    local from = 1
    while true do
        local s, e = text:find(old, from, true)
        if not s then
            return out
        end
        table.insert(out, { s, e })
        from = e + 1
    end
end

---What an edit would make of `text`, or why it can't be made. The messages
---are for the agent: they say what to do next.
---@param text string
---@param old string
---@param new string
---@param replace_all? boolean
---@return string? new_text, string? err
function M.replace(text, old, new, replace_all)
    if old == new then
        return nil, "old_string and new_string are the same; there's nothing to change."
    elseif old == "" then
        if text ~= "" then
            return nil, "old_string is empty, but the file isn't. Name the text to replace, or use write."
        end
        return new
    end
    local found = M.occurrences(text, old)
    if #found == 0 then
        return nil,
            "old_string was not found in the file. It must match exactly, including whitespace; read the file again, it may have changed."
    elseif #found > 1 and not replace_all then
        return nil,
            ("old_string matches %d places. Add surrounding lines to make it unique, or set replace_all to replace every one."):format(
                #found
            )
    end
    local parts, last = {}, 1
    for _, range in ipairs(found) do
        table.insert(parts, text:sub(last, range[1] - 1))
        table.insert(parts, new)
        last = range[2] + 1
    end
    table.insert(parts, text:sub(last))
    return table.concat(parts)
end

---0-based rows `old_string` covers in `text`: from the first occurrence's
---first row to the last occurrence's last row. Nil when it isn't there.
---@param text string
---@param old string
---@return integer? first, integer? last
function M.rows_of(text, old)
    if old == "" then
        return nil, nil
    end
    local found = M.occurrences(text, old)
    if #found == 0 then
        return nil, nil
    end
    local function row(offset)
        local _, n = text:sub(1, offset - 1):gsub("\n", "")
        return n
    end
    local first = row(found[1][1])
    -- A match that ends with its line's newline doesn't reach into the next line.
    local stop = found[#found][2]
    if text:sub(stop, stop) == "\n" and stop > found[#found][1] then
        stop = stop - 1
    end
    return first, row(stop)
end

---A file's lines as one text, ending with a newline when the file does.
---@param lines string[]
---@param eol boolean
---@return string
function M.join(lines, eol)
    local text = table.concat(lines, "\n")
    return (eol and #lines > 0) and (text .. "\n") or text
end

---A text as a buffer's lines, and whether it ends with a newline.
---@param text string
---@return string[] lines, boolean eol
function M.split(text)
    local eol = text:sub(-1) == "\n"
    if eol then
        text = text:sub(1, -2)
    end
    return vim.split(text, "\n", { plain = true }), eol
end

---The smallest run of lines that turns `old` into `new`: rows
---`first`..`old_stop` (0-based, end exclusive) of `old` become rows
---`first`..`new_stop` of `new`. Nil when they're the same.
---@param old string[]
---@param new string[]
---@return integer? first, integer? old_stop, integer? new_stop
function M.changed_rows(old, new)
    local head = 0
    while head < #old and head < #new and old[head + 1] == new[head + 1] do
        head = head + 1
    end
    if head == #old and head == #new then
        return nil, nil, nil
    end
    local tail = 0
    while tail < #old - head and tail < #new - head and old[#old - tail] == new[#new - tail] do
        tail = tail + 1
    end
    return head, #old - tail, #new - tail
end

---Lines numbered the way Claude's Read shows them (`     7\tcode`), from 1-based `lnum`.
---@param lines string[]
---@param lnum integer
---@return string
function M.numbered(lines, lnum)
    local out = {}
    for i, line in ipairs(lines) do
        out[i] = ("%6d\t%s"):format(lnum + i - 1, line)
    end
    return table.concat(out, "\n")
end

return M
