--- Ranking `@` completion candidates.
local mentions = require("conduit.input.mentions")

local M = {}

---@class conduit.MentionItem
---@field word string Text inserted after `@`
---@field kind "file"|"dir"|"buffer"|"special"
---@field detail? string
---@field path? string Absolute path, for files and directories

---Every parent directory of the relative `files`, sorted, each ending in `/`.
---@param files string[]
---@return string[]
function M.parent_dirs(files)
    local seen, dirs = {}, {} ---@type table<string, true>, string[]
    for _, file in ipairs(files) do
        local dir = file:match("^(.*)/[^/]*$")
        while dir and dir ~= "" and not seen[dir] do
            seen[dir] = true
            table.insert(dirs, dir .. "/")
            dir = dir:match("^(.*)/[^/]*$")
        end
    end
    table.sort(dirs)
    return dirs
end

---@class conduit.CompletionSources
---@field root string Directory the relative paths are in
---@field files string[] Relative file paths
---@field dirs string[] Relative directories, ending in `/`
---@field buffers table<string, true> Relative paths of open buffers
---@field specials table<string, string> Special mention names and descriptions
---@field max integer Most items to return
---@field fuzzy fun(list: string[], query: string, limit: integer): string[] Fuzzy matches, best first

---Completion items for an `@` mention being typed: specials that start with
---`query`, then paths. With nothing typed, open buffers then top-level
---directories; otherwise fuzzy matches ranked by path prefix, then file name
---prefix, then the rest, with directories and buffers first in each. Case is
---ignored throughout.
---@param query string
---@param src conduit.CompletionSources
---@return conduit.MentionItem[]
function M.completion_items(query, src)
    local q = query:lower()
    local out = {} ---@type conduit.MentionItem[]

    local names = vim.tbl_keys(src.specials)
    table.sort(names)
    for _, name in ipairs(names) do
        if vim.startswith(name:lower(), q) then
            table.insert(out, { word = name, kind = "special", detail = src.specials[name] })
        end
    end

    ---@param rel string
    ---@return conduit.MentionItem
    local function item(rel)
        local dir = rel:sub(-1) == "/"
        local buffer = src.buffers[rel]
        return {
            word = rel,
            kind = dir and "dir" or (buffer and "buffer" or "file"),
            path = vim.fs.joinpath(src.root, rel),
            detail = buffer and "open buffer" or (not dir and mentions.is_image_name(rel) and "image" or nil),
        }
    end

    if query == "" then
        local rels = vim.tbl_keys(src.buffers)
        table.sort(rels)
        for _, rel in ipairs(rels) do
            table.insert(out, item(rel))
        end
        for _, dir in ipairs(src.dirs) do
            if not dir:sub(1, -2):find("/", 1, true) then
                table.insert(out, item(dir))
            end
        end
        return vim.list_slice(out, 1, src.max)
    end

    local all = vim.list_extend(vim.list_extend({}, src.dirs), src.files)
    -- Lowercase: matchfuzzy is case-sensitive once the query has a capital.
    local matched = src.fuzzy(all, q, src.max * 3)
    local ranked = {}
    for i, rel in ipairs(matched) do
        local lower = rel:lower()
        local base = vim.fs.basename(rel:gsub("/$", "")):lower()
        local tier = vim.startswith(lower, q) and 0 or (vim.startswith(base, q) and 1 or 2)
        local boost = rel:sub(-1) == "/" and 0 or (src.buffers[rel] and 1 or 2)
        table.insert(ranked, { rel = rel, key = tier * 10 + boost, i = i })
    end
    table.sort(ranked, function(a, b)
        if a.key ~= b.key then
            return a.key < b.key
        end
        return a.i < b.i
    end)
    for _, r in ipairs(ranked) do
        table.insert(out, item(r.rel))
        if #out >= src.max then
            break
        end
    end
    return out
end

return M
