--- A reviewed file's text as lines: from its buffer or the disk, and back.
local fs = require("conduit.fs")

local M = {}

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

---@param lines string[]
---@return string
function M.join_lines(lines)
    return #lines == 0 and "" or table.concat(lines, "\n") .. "\n"
end

---@param path string
---@return string[]? lines, boolean eol Nil when the file can't be read
function M.read_disk(path)
    local f = io.open(path, "rb")
    if not f then
        return nil, false
    end
    local text = f:read("*a") or ""
    f:close()
    -- An empty file reads as one empty line, like an empty buffer.
    if text == "" then
        return { "" }, false
    end
    return M.split_lines(text)
end

---@param path string
---@param lines string[]
---@param eol boolean
---@return boolean ok
function M.write_disk(path, lines, eol)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = io.open(path, "wb")
    if not f then
        return false
    end
    f:write(table.concat(lines, "\n") .. (eol and "\n" or ""))
    f:close()
    return true
end

---@param buf integer
---@return string[]
function M.buf_lines(buf)
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

---Write a buffer back to its file, as the agent's own writes do.
---@param buf integer
function M.write_buf_to_disk(buf)
    pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd("silent write!")
    end)
end

---The file's text now: its buffer when that's what it shows, else the disk.
---@param file conduit.ReviewFile
---@return string[] lines, boolean exists, integer? buf
function M.current_lines(file)
    local buf = fs.find_buf(file.path)
    if buf and not file.conflict and not file.gone then
        return M.buf_lines(buf), true, buf
    end
    local lines = M.read_disk(file.path)
    if lines then
        return lines, true, nil
    end
    return {}, false, nil
end

return M
