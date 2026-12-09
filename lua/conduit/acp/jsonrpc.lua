--- Newline-delimited JSON-RPC 2.0 framing and messages.
local M = {}

---Complete lines in `buf`, and what's left after the last newline.
---Carriage returns before the newline are dropped; empty lines are skipped.
---@param buf string
---@return string[] lines, string rest
function M.take_lines(buf)
    ---@type string[]
    local lines = {}
    local start = 1
    while true do
        local nl = buf:find("\n", start, true)
        if not nl then
            break
        end
        -- remove carrige return from end of lines
        -- (eg: Hello, World\r\n)
        local line = buf:sub(start, nl - 1):gsub("\r$", "")
        if line ~= "" then
            table.insert(lines, line)
        end
        start = nl + 1
    end
    return lines, buf:sub(start)
end

--- Decode one line. JSON null decodes to nil rather than vim.NIL, so missing and
--- null fields read the same.
---@param line string
---@return table? msg nil when the line isn't a JSON object
function M.decode(line)
    local ok, msg = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    return ok and type(msg) == "table" and msg or nil
end

---@param msg table
---@return "request"|"notification"|"response"|nil
function M.kind(msg)
    if msg.method and msg.id ~= nil then
        return "request"
    elseif msg.method then
        return "notification"
    elseif msg.id ~= nil then
        return "response"
    end
end

---An ACP error (or any error) as one line of text.
---@param err table|string
---@return string
function M.error_message(err)
    if type(err) == "table" then
        local msg = err.message or vim.inspect(err)
        local details = type(err.data) == "table" and err.data.details
        return details and ("%s: %s"):format(msg, details) or msg
    end
    -- else
    return tostring(err)
end

return M
