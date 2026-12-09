--- Reading fenced code blocks out of markdown.
local M = {}

---The last fenced code block in markdown `text`, if any.
---@param text string
---@return string[]?
function M.last_code_block(text)
    local code ---@type string?
    for body in text:gmatch("```[^\n]*\n(.-)\n```") do
        code = body
    end
    return code and vim.split(code, "\n", { plain = true })
end

---Completed lines inside the first code block of a reply still streaming.
---@param text string
---@return integer
function M.streamed_code_lines(text)
    local _, count = (text:match("```[^\n]*\n(.*)$") or ""):gsub("\n", "")
    return count
end

return M
