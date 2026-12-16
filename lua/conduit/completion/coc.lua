--- coc.nvim source: coc has its own LSP client and ignores Neovim's, so it
--- reads conduit's items through a vim source (autoload/coc/source/conduit.vim)
--- that calls these functions.
local input = require("conduit.input")

local M = {}

local KIND_NAMES = {}
for name, kind in pairs(input.COMPLETION_KINDS) do
    KIND_NAMES[kind] = KIND_NAMES[kind] or name
end
KIND_NAMES[input.COMPLETION_KINDS.file] = "file"

---The source's settings (`coc#source#conduit#init`).
---@return table
function M.init()
    return {
        priority = 99,
        shortcut = "conduit",
        filetypes = { "conduit_input" },
        triggerCharacters = input.TRIGGER_CHARACTERS,
    }
end

---0-based byte column coc replaces from: just after the `@` or `/`, so the
---whole path typed so far is matched, not only its last word.
---@param opt { line: string, linenr: integer, colnr: integer }
---@return integer
function M.startcol(opt)
    local target = input.completion_target(opt.line:sub(1, opt.colnr - 1), opt.linenr - 1)
    return target and target.start or -1
end

---@param opt { bufnr: integer, linenr: integer, colnr: integer }
---@return table[] complete-items
function M.complete(opt)
    local items = require("conduit.completion").items(opt.bufnr, opt.linenr - 1, opt.colnr - 1)
    return vim.tbl_map(function(item)
        local data = item.data or {}
        local doc = item.documentation and item.documentation.value
        return {
            word = item.textEdit.newText,
            -- What's typed, in the case typed: coc's filter cares about case.
            filterText = item.filterText,
            abbr = item.label,
            kind = KIND_NAMES[item.kind],
            menu = item.labelDetails and item.labelDetails.description,
            info = doc or item.detail,
            user_data = data.kind,
        }
    end, items)
end

---After a directory is accepted, open the menu again inside it.
---@param item { user_data?: string }
function M.on_complete(item)
    if type(item) == "table" and item.user_data == "dir" then
        vim.schedule(require("conduit.completion.engines").show)
    end
end

---Keep coc's other sources out of prompt buffer `buf` (unless the user set
---`b:coc_disabled_sources` already).
---@param buf integer
function M.exclusive(buf)
    if vim.b[buf].coc_disabled_sources ~= nil then
        return
    end
    local names = { "around", "buffer", "file" }
    local ok, stats = pcall(vim.fn.CocAction, "sourceStat")
    if ok and type(stats) == "table" then
        names = {}
        for _, stat in ipairs(stats) do
            if type(stat) == "table" and stat.name and stat.name ~= "conduit" then
                table.insert(names, stat.name)
            end
        end
    end
    vim.b[buf].coc_disabled_sources = names
end

return M
