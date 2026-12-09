--- Lines of text and short labels.
local M = {}

---Split text into lines, noting whether it ended with a newline.
---@param text string
---@return string[] lines, boolean eol
function M.split_lines(text)
    local lines = vim.split(text, "\n", { plain = true })
    local eol = #lines > 1 and lines[#lines] == ""
    if eol then
        table.remove(lines)
    end
    return lines, eol
end

---Lines as text, each ending with a newline ("" for no lines).
---@param lines string[]
---@return string
function M.join_lines(lines)
    return #lines == 0 and "" or table.concat(lines, "\n") .. "\n"
end

---@param text string
---@return string
function M.strip_trailing_newline(text)
    return (text:gsub("\n$", ""))
end

---The first line of `text`, leading whitespace dropped (titles can span lines).
---@param text string
---@return string
function M.first_line(text)
    return text:match("^%s*([^\n]*)") or ""
end

---At most `max` lines joined, with a note of how many were left out.
---@param lines string[]
---@param max integer
---@return string
function M.clip_lines(lines, max)
    if #lines > max then
        local rest = #lines - max
        lines = vim.list_slice(lines, 1, max)
        table.insert(lines, ("… (%d more)"):format(rest))
    end
    return table.concat(lines, "\n")
end

---A short age: "now", "5m", "3h", "2d".
---@param seconds integer
---@return string
function M.age(seconds)
    if seconds < 60 then
        return "now"
    elseif seconds < 3600 then
        return ("%dm"):format(seconds / 60)
    elseif seconds < 86400 then
        return ("%dh"):format(seconds / 3600)
    end
    return ("%dd"):format(seconds / 86400)
end

return M
