--- Completion of `@` mentions (files, directories, specials) and `/` agent
--- commands in prompt buffers, through blink.cmp or the native popup.
local commands = require("conduit.commands")
local config = require("conduit.config")
local mentions = require("conduit.mentions")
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

    local seen, dirs = {}, {}
    for _, file in ipairs(files) do
        local dir = vim.fn.fnamemodify(file, ":h")
        while dir ~= "." and dir ~= "" and not seen[dir] do
            seen[dir] = true
            table.insert(dirs, dir .. "/")
            dir = vim.fn.fnamemodify(dir, ":h")
        end
    end
    table.sort(dirs)
    cache = { root = root, time = vim.uv.now(), files = files, dirs = dirs }
    return files, dirs
end

---@class conduit.MentionItem
---@field word string Text inserted after `@`
---@field kind "file"|"dir"|"buffer"|"special"
---@field detail? string
---@field path? string Absolute path, for files and directories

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
    local buffers = open_buffers(root)
    local q = query:lower()
    local out = {}

    local names = vim.tbl_keys(specials.all)
    table.sort(names)
    for _, name in ipairs(names) do
        if vim.startswith(name, q) then
            table.insert(out, { word = name, kind = "special", detail = specials.all[name].description })
        end
    end

    local function item(rel)
        local dir = rel:sub(-1) == "/"
        return {
            word = rel,
            kind = dir and "dir" or (buffers[rel] and "buffer" or "file"),
            path = vim.fs.joinpath(root, rel),
            detail = buffers[rel] and "open buffer" or (not dir and mentions.is_image_name(rel) and "image" or nil),
        }
    end

    if query == "" then
        -- Nothing typed yet: open buffers, then top-level directories.
        local rels = vim.tbl_keys(buffers)
        table.sort(rels)
        for _, rel in ipairs(rels) do
            table.insert(out, item(rel))
        end
        for _, dir in ipairs(dirs) do
            if not dir:sub(1, -2):find("/", 1, true) then
                table.insert(out, item(dir))
            end
        end
        return vim.list_slice(out, 1, M.max_items)
    end

    -- Rank fuzzy matches: path prefix, then file name prefix, then the rest; directories and buffers first in each.
    local all = vim.list_extend(vim.list_extend({}, dirs), files)
    local matched = vim.fn.matchfuzzy(all, query, { limit = M.max_items * 3 })
    local ranked = {}
    for i, rel in ipairs(matched) do
        local lower = rel:lower()
        local base = vim.fs.basename(rel:gsub("/$", "")):lower()
        local tier = vim.startswith(lower, q) and 0 or (vim.startswith(base, q) and 1 or 2)
        local boost = rel:sub(-1) == "/" and 0 or (buffers[rel] and 1 or 2)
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
        if #out >= M.max_items then
            break
        end
    end
    return out
end

---If the text before the cursor ends in a mention being typed, return the
---1-based byte index of its `@` and the text typed after it.
---@param before string
---@return integer?, string?
function M.typed_mention(before)
    local start, _, query = before:find("@(" .. mentions.PATH_CHARS .. "*)$")
    if not start or (start > 1 and not before:sub(start - 1, start - 1):match("%s")) then
        return nil
    end
    return start, query
end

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

---@return boolean
local function use_blink()
    local mode = config.options.mentions.completion
    if mode == "native" then
        return false
    elseif mode == "blink" then
        return true
    end
    return package.loaded["blink.cmp"] ~= nil
end

local blink_registered = false

---Register the blink.cmp source for prompt buffers (once).
local function register_blink()
    if blink_registered then
        return
    end
    blink_registered = true
    -- Optional dependency, only required once it's loaded.
    ---@diagnostic disable-next-line: unresolved-require
    local cmp = require("blink.cmp")
    ---@diagnostic disable-next-line: unresolved-require
    local providers = require("blink.cmp.config").sources.providers
    if not providers.conduit then
        cmp.add_source_provider("conduit", { module = "conduit.blink", name = "Conduit", score_offset = 100 })
    end
    cmp.add_filetype_source("conduit_input", "conduit")
end

---Whether the text before the cursor is a `/command` or `@mention` being typed.
---@param buf integer
---@return boolean
local function is_completing(buf)
    local cursor = vim.api.nvim_win_get_cursor(0)
    local row, col = cursor[1], cursor[2]
    local before = vim.api.nvim_get_current_line():sub(1, col)
    if commands.typed_command(before, row - 1) then
        return #commands.available_commands(buf) > 0
    end
    return M.typed_mention(before) ~= nil
end

---Native popup for `/` at the start of the prompt.
---@param buf integer
---@return boolean handled
local function open_native_command_menu(buf)
    local cursor = vim.api.nvim_win_get_cursor(0)
    local row, col = cursor[1], cursor[2]
    local start, query = commands.typed_command(vim.api.nvim_get_current_line():sub(1, col), row - 1)
    if not start or not query then
        return false
    end
    local items = vim.tbl_map(function(cmd)
        return {
            word = cmd.name,
            abbr = "/" .. cmd.name,
            kind = "command",
            menu = commands.input_hint(cmd),
            info = cmd.description,
            icase = 1,
            equal = 1,
        }
    end, commands.matching_commands(buf, query))
    if #items > 0 then
        vim.fn.complete(start + 1, items)
    end
    return true
end

---Native-popup fallback: refresh the menu on every keystroke after `@` or `/`.
---@param buf integer
local function attach_native_completion(buf)
    if open_native_command_menu(buf) then
        return
    end
    local col = vim.fn.col(".") - 1
    local start, query = M.typed_mention(vim.api.nvim_get_current_line():sub(1, col))
    if not start or not query then
        return
    end
    local items = vim.tbl_map(function(i)
        local icon = M.item_icon(i)
        return {
            word = i.word,
            abbr = icon .. " " .. i.word,
            kind = i.kind,
            menu = i.detail,
            icase = 1,
            equal = 1,
        }
    end, M.completion_items(query))
    vim.fn.complete(start + 1, items)
end

---Set up `@` completion in insert mode in `buf`, plus `/` completion of the
---agent's commands when `opts.commands` lists them.
---@param buf integer
---@param opts? { commands?: fun(): conduit.Command[] }
function M.attach_completion(buf, opts)
    if opts and opts.commands then
        commands.attach_source(buf, opts.commands)
    end
    if use_blink() then
        register_blink()
        -- blink starts a new context (and hides its menu) at `/`, `.` and `:`: reopen it while a mention is typed.
        vim.api.nvim_create_autocmd("TextChangedI", {
            buffer = buf,
            callback = function()
                if not is_completing(buf) then
                    return
                end
                -- Deferred: blink hides the menu for the new context after this event.
                vim.defer_fn(function()
                    ---@diagnostic disable-next-line: unresolved-require
                    local cmp = require("blink.cmp")
                    if vim.fn.mode() == "i" and not cmp.is_menu_visible() then
                        cmp.show({ providers = { "conduit" } })
                    end
                end, 20)
            end,
        })
        return
    end
    -- blink.cmp and friends honour this; we drive the native popup ourselves.
    vim.b[buf].completion = false
    vim.bo[buf].completeopt = "menu,menuone,noinsert,popup"
    vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
        buffer = buf,
        callback = function()
            attach_native_completion(buf)
        end,
    })
end

---Forget cached file lists (e.g. after creating files).
function M.clear_path_cache()
    cache = nil
end

return M
