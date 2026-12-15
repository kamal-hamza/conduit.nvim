--- Candidates for `@` mentions: project files and directories, open buffers
--- and specials, ranked by `input`. `conduit.completion` delivers them to the
--- user's completion engine.
local files_source = require("conduit.mentions.files")
local input = require("conduit.input")
local specials = require("conduit.mentions.specials")

local M = {}

M.max_items = 100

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
    local files, dirs = files_source.get(root)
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

---Forget cached file lists (e.g. after creating files).
function M.clear_path_cache()
    files_source.clear()
end

return M
