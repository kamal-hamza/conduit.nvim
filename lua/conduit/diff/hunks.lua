--- Hunks between a baseline and the current text, and moving single hunks
--- from one side to the other.
local M = {}

---A change between the baseline and the current text, as `vim.text.diff` indices.
---@class conduit.ReviewHunk
---@field old_start integer 1-based first baseline line; with `old_count` 0, the line the new lines follow
---@field old_count integer
---@field new_start integer 1-based first current line; with `new_count` 0, the line the removed lines followed
---@field new_count integer

local diff_fn = vim.text and vim.text.diff or rawget(vim, "diff")

---Hunks turning text `a` into text `b`.
---@param a string
---@param b string
---@return conduit.ReviewHunk[]
function M.hunks(a, b)
    if a == b then
        return {}
    end
    local indices = diff_fn(a, b, { result_type = "indices" }) --[[@as integer[][] ]]
    local out = {} ---@type conduit.ReviewHunk[]
    for _, h in ipairs(indices) do
        table.insert(out, { old_start = h[1], old_count = h[2], new_start = h[3], new_count = h[4] })
    end
    return out
end

---Text `a` to text `b` as a unified diff ("" when they're equal).
---@param a string
---@param b string
---@param ctxlen? integer Lines of context (default 3)
---@return string
function M.unified(a, b, ctxlen)
    if a == b then
        return ""
    end
    return diff_fn(a, b, { result_type = "unified", ctxlen = ctxlen or 3 }) --[[@as string]]
end

---The hunk covering current line `lnum`, if any.
---@param hunks conduit.ReviewHunk[]
---@param lnum integer 1-based
---@return conduit.ReviewHunk?
function M.hunk_at(hunks, lnum)
    for _, h in ipairs(hunks) do
        local first = math.max(h.new_start, 1)
        local last = h.new_count > 0 and h.new_start + h.new_count - 1 or first
        if lnum >= first and lnum <= last then
            return h
        end
    end
end

---A copy of `lines` with `count` lines after row `first` (0-based) replaced by
---`replacement`, like `nvim_buf_set_lines(buf, first, first + count, false, replacement)`.
---@param lines string[]
---@param first integer 0-based
---@param count integer
---@param replacement string[]
---@return string[]
function M.splice(lines, first, count, replacement)
    local out = {} ---@type string[]
    for i = 1, first do
        out[#out + 1] = lines[i]
    end
    vim.list_extend(out, replacement)
    for i = first + count + 1, #lines do
        out[#out + 1] = lines[i]
    end
    return out
end

---The baseline after accepting `hunk`: its current lines replace its baseline lines.
---@param baseline string[]
---@param current string[]
---@param hunk conduit.ReviewHunk
---@return string[]
function M.accept_hunk(baseline, current, hunk)
    local new = vim.list_slice(current, hunk.new_start, hunk.new_start + hunk.new_count - 1)
    -- With no old lines, `old_start` is the line the new ones follow.
    local first = hunk.old_count > 0 and hunk.old_start - 1 or hunk.old_start
    return M.splice(baseline, first, hunk.old_count, new)
end

---What rejecting `hunk` does to the current text: replace `count` lines after
---row `first` (0-based) with `old`.
---@param baseline string[]
---@param hunk conduit.ReviewHunk
---@return integer first, integer count, string[] old
function M.reject_hunk(baseline, hunk)
    local old = vim.list_slice(baseline, hunk.old_start, hunk.old_start + hunk.old_count - 1)
    -- With no new lines, `new_start` is the line the removed ones followed.
    local first = hunk.new_count > 0 and hunk.new_start - 1 or hunk.new_start
    return first, hunk.new_count, old
end

return M
