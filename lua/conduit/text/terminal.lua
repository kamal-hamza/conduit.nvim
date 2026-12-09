--- Terminal output as plain lines.
local M = {}

---Text for showing output in a buffer: no ANSI escapes, carriage returns
---resolved (progress bars keep their last state), as lines.
---@param s string
---@return string[]
function M.display_lines(s)
    -- Strip CSI (colors, cursor moves) and OSC (titles, links) escape sequences.
    s = s:gsub("\27%[[%d;?]*[ -/]*[@-~]", ""):gsub("\27%][^\7\27]*\7", ""):gsub("\r\n", "\n")
    local lines = vim.split(s, "\n", { plain = true })
    if lines[#lines] == "" then
        lines[#lines] = nil
    end
    for i, line in ipairs(lines) do
        -- Keep what follows the last \r (a progress bar's final state) and drop control characters.
        lines[i] = (line:match("[^\r]*$") or line):gsub("[%z\1-\8\11-\31\127]", "")
    end
    return lines
end

return M
