--- UTF-8 repair for process output, which can be cut anywhere or be binary.
local M = {}

---Drop leading UTF-8 continuation bytes, so a cut never starts mid-character.
---@param s string
---@return string
function M.drop_partial_prefix(s)
    local i = 1
    while i <= #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xC0 then
            break
        end
        i = i + 1
    end
    return i == 1 and s or s:sub(i)
end

---The last `limit` bytes of `s`, starting on a whole character.
---@param s string
---@param limit integer
---@return string tail, boolean truncated
function M.tail_bytes(s, limit)
    if #s <= limit then
        return s, false
    end
    return M.drop_partial_prefix(s:sub(#s - limit + 1)), true
end

---Replace bytes that aren't valid UTF-8 with U+FFFD, so binary output can't
---produce invalid JSON.
---@param s string
---@return string
function M.sanitize(s)
    if not s:find("[\128-\255]") then
        return s
    end
    local out, i, n = {}, 1, #s
    while i <= n do
        local b = s:byte(i)
        -- Sequence length from the lead byte; 0 for bytes that can't start one (continuations, 0xC0-0xC1, 0xF5+).
        local len = b < 0x80 and 1 or b >= 0xF0 and b < 0xF5 and 4 or b >= 0xE0 and 3 or b >= 0xC2 and 2 or 0
        local ok = len > 0 and i + len - 1 <= n
        for j = i + 1, ok and i + len - 1 or 0 do
            local c = s:byte(j)
            if c < 0x80 or c >= 0xC0 then
                ok = false
                break
            end
        end
        if ok then
            out[#out + 1] = s:sub(i, i + len - 1)
            i = i + len
        else
            out[#out + 1] = "\239\191\189"
            i = i + 1
        end
    end
    return table.concat(out)
end

return M
