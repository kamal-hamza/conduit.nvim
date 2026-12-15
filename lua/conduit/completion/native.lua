--- conduit's own popup (`vim.fn.complete`), for when there's no completion
--- engine: it opens after `@` or a leading `/` and refreshes on every keystroke.
local input = require("conduit.input")
local mention_items = require("conduit.mentions.completion")

local M = {}

-- Kind names for the popup's kind column, by LSP CompletionItemKind.
local KIND_NAMES = {}
for name, kind in pairs(input.COMPLETION_KINDS) do
    KIND_NAMES[kind] = KIND_NAMES[kind] or name
end
KIND_NAMES[input.COMPLETION_KINDS.file] = "file"

---An LSP item as a `complete-items` entry.
---@param item table lsp.CompletionItem
---@return table
local function popup_item(item)
    local data = item.data or {}
    if data.kind == "command" then
        return {
            word = data.word,
            abbr = item.label,
            kind = "command",
            menu = item.labelDetails and item.labelDetails.description,
            info = item.detail,
            icase = 1,
            equal = 1,
        }
    end
    local icon = mention_items.item_icon({ word = data.word, kind = data.kind })
    return {
        word = data.word,
        abbr = icon .. " " .. data.word,
        kind = data.kind,
        menu = item.detail,
        icase = 1,
        equal = 1,
    }
end

---Show (or refresh) the popup for what's typed before the cursor.
---@param buf integer
function M.refresh(buf)
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    local items = require("conduit.completion").items(buf, row - 1, col)
    local first = items[1]
    if not first then
        -- An `@` with no matches still closes a stale popup; commands only open with matches.
        local target = input.completion_target(vim.api.nvim_get_current_line():sub(1, col), row - 1)
        if target and target.kind == "mention" then
            vim.fn.complete(target.start + 1, {})
        end
        return
    end
    vim.fn.complete(first.textEdit.range.start.character + 1, vim.tbl_map(popup_item, items))
end

---@param buf integer
function M.attach(buf)
    -- Engines that honour this stay out of the prompt; conduit drives the popup itself.
    vim.b[buf].completion = false
    vim.bo[buf].completeopt = "menu,menuone,noinsert,popup"
    vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
        buffer = buf,
        callback = function()
            M.refresh(buf)
        end,
    })
end

return M
