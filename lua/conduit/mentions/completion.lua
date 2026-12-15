--- Candidates for `@` mentions: project files and directories, open buffers
--- and specials, ranked by `input`. `conduit.completion` delivers them to the
--- user's completion engine.
local input = require("conduit.input")
local specials = require("conduit.mentions.specials")

local M = {}

M.max_items = 100

---@type { root: string, time: integer, files: string[], dirs: string[] }?
local cache

---Relative file and directory paths under `root`: git-tracked plus untracked
---(respecting .gitignore) when in a repo, otherwise a bounded directory walk.
---@param root string
---@return string[] files, string[] dirs
function M.project_paths(root)
    if cache and cache.root == root and vim.uv.now() - cache.time < 10000 then
        return cache.files, cache.dirs
    end
    local files = {}
    local res = vim.system({ "git", "ls-files", "--cached", "--others", "--exclude-standard" }, { cwd = root })
        :wait(2000)
    if res.code == 0 and res.stdout then
        files = vim.split(res.stdout, "\n", { trimempty = true })
    else
        for name, type in
            vim.fs.dir(root, {
                depth = 6,
                skip = function(dir)
                    local base = vim.fs.basename(dir)
                    return not base:match("^%.") and base ~= "node_modules"
                end,
            })
        do
            if type == "file" then
                table.insert(files, name)
                if #files >= 5000 then
                    break
                end
            end
        end
    end

    local dirs = input.parent_dirs(files)
    cache = { root = root, time = vim.uv.now(), files = files, dirs = dirs }
    return files, dirs
end

---@return table<string, true> Relative paths of listed file buffers
local function open_buffers(root)
    local out = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local name = vim.api.nvim_buf_get_name(buf)
        if vim.bo[buf].buflisted and vim.bo[buf].buftype == "" and name ~= "" then
            local rel = vim.fs.relpath(root, name)
            if rel then
                out[rel] = true
            end
        end
    end
    return out
end

---Completion items for the text typed after `@`, best first.
---@param query string
---@param root? string
---@return conduit.MentionItem[]
function M.completion_items(query, root)
    root = root or vim.fn.getcwd()
    local files, dirs = M.project_paths(root)
    local descriptions = {} ---@type table<string, string>
    for name, special in pairs(specials.all) do
        descriptions[name] = special.description
    end
    return input.completion_items(query, {
        root = root,
        files = files,
        dirs = dirs,
        buffers = open_buffers(root),
        specials = descriptions,
        max = M.max_items,
        fuzzy = function(list, q, limit)
            return vim.fn.matchfuzzy(list, q, { limit = limit })
        end,
    })
end

M.typed_mention = input.typed_mention

---@param item conduit.MentionItem
---@return string icon, string? hl
function M.item_icon(item)
    if item.kind == "special" then
        return "", "Special"
    elseif item.kind == "dir" then
        return "", "Directory"
    end
    local ok, devicons = pcall(require, "nvim-web-devicons")
    if ok then
        local icon, hl = devicons.get_icon(vim.fs.basename(item.word), nil, { default = true })
        return icon, hl
    end
    local mini_ok, mini = pcall(require, "mini.icons")
    if mini_ok then
        local icon, hl = mini.get("file", item.word)
        return icon, hl
    end
    return "", nil
end

---Forget cached file lists (e.g. after creating files).
function M.clear_path_cache()
    cache = nil
end

return M
