--- Handlers for the ACP `fs/*` client methods. Loaded buffers take precedence
--- over the disk so agents see (and edit) what the user sees.
local M = {}

-- Neovim 0.12 moved `vim.uri_from_fname` & co. to `vim.uri.from_fname` and
-- deprecated the old names; 0.11's `vim.uri` only has the old ones.
-- Typed loosely: the fields depend on the version.
local uri = require("vim.uri") --[[@as any]]

---`file://` URI of a path.
---@type fun(path: string): string
M.uri_from_fname = uri.from_fname or uri.uri_from_fname

---URI of a buffer (by its name).
---@type fun(buf: integer): string
M.uri_from_buf = uri.from_buf or uri.uri_from_bufnr

---The buffer for a URI, created if needed.
---@type fun(uri: string): integer
M.uri_to_buf = uri.to_buf or uri.uri_to_bufnr

---Normalized path with symlinks resolved: Neovim names buffers by their real
---path, while agents may send one through a symlink (e.g. macOS's /var). A
---path that doesn't exist yet resolves through its nearest existing parent, so
---it keeps the same name once it's created, and a symlink above missing
---folders can't hide where it leads.
---@param path string
---@return string
function M.canonical_path(path)
    path = vim.fs.normalize(path)
    local dir, rest = path, {} ---@type string, string[]
    while true do
        local real = vim.uv.fs_realpath(dir)
        if real then
            return #rest == 0 and real or vim.fs.joinpath(real, unpack(rest))
        end
        local parent = vim.fs.dirname(dir)
        if parent == dir then
            return path
        end
        table.insert(rest, 1, vim.fs.basename(dir))
        dir = parent
    end
end
local canonical = M.canonical_path

---The loaded buffer for `path`, if any.
---@param path string
---@return integer?
function M.find_buf(path)
    path = canonical(path)
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local name = vim.api.nvim_buf_get_name(buf)
        if vim.api.nvim_buf_is_loaded(buf) and name ~= "" and canonical(name) == path then
            return buf
        end
    end
end

---The file's text as the user sees it: its loaded buffer, else the disk.
---@param path string
---@param max_bytes? integer Files on disk larger than this read as nil
---@return string? text Nil when the file is missing or too large
function M.current_text(path, max_bytes)
    local buf = M.find_buf(path)
    if buf then
        local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        return vim.bo[buf].eol and text .. "\n" or text
    end
    local stat = vim.uv.fs_stat(path)
    if not stat or (max_bytes and stat.size > max_bytes) then
        return nil
    end
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return text
end

---@param params { path: string, line?: integer, limit?: integer }
---@return table?, table?
function M.read_text_file(params)
    local content = M.current_text(params.path)
    if not content then
        return nil, { code = -32002, message = "Resource not found: " .. params.path }
    end

    if params.line or params.limit then
        local lines = vim.split(content, "\n", { plain = true })
        local first = params.line or 1
        local last = params.limit and (first + params.limit - 1) or #lines
        content = table.concat(vim.list_slice(lines, first, last), "\n")
    end
    return { content = content }
end

---@param params { path: string, content: string }
---@return table?, table?
function M.write_text_file(params)
    local buf = M.find_buf(params.path)
    if buf then
        local lines = vim.split(params.content, "\n", { plain = true })
        if lines[#lines] == "" then
            table.remove(lines)
        end
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        -- Lets inline edits notice the agent rewrote the file under them.
        vim.b[buf].conduit_writes = (vim.b[buf].conduit_writes or 0) + 1
        local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
            vim.cmd("silent write!")
        end)
        if not ok then
            return nil, { code = -32603, message = tostring(err) }
        end
        return nil
    end

    vim.fn.mkdir(vim.fs.dirname(params.path), "p")
    local f, err = io.open(params.path, "w")
    if not f then
        return nil, { code = -32603, message = tostring(err) }
    end
    f:write(params.content)
    f:close()
    return nil
end

return M
