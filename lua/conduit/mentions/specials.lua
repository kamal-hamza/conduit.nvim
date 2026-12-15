--- Special `@` mentions that stand for context rather than a file:
--- `@buffer`, `@selection`, `@diagnostics`, `@quickfix` and `@diff`.
local text = require("conduit.text")

local M = {}

local clip_lines = text.clip_lines

-- Longer diffs are cut, like files too large to embed.
local MAX_DIFF_BYTES = 256 * 1024

-- Indexed by vim.diagnostic.severity values.
---@type table<integer, string>
local severity_names = { "error", "warning", "info", "hint" }

---@class conduit.Special
---@field description string
---@field resolve fun(ctx: conduit.MentionCtx): string? Context text, or nil if unavailable
---@field chip? fun(ctx: conduit.MentionCtx): conduit.SpecialChip What its chip in the prompt shows.
---Called on every keystroke, so it must be cheap: never `resolve`.

---@class conduit.SpecialChip
---@field summary? string A few words on what will be sent
---@field empty? boolean Nothing will be sent
---@field icon_name? string File whose icon the chip borrows

---@param ctx conduit.MentionCtx
---@return integer?
local function valid_buf(ctx)
    if ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
        return ctx.buf
    end
end

---@param buf integer
---@return string
local function buf_basename(buf)
    local name = vim.api.nvim_buf_get_name(buf)
    return name ~= "" and vim.fs.basename(name) or "[No Name]"
end

---@param buf integer
---@return string
local function buf_label(buf, root)
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then
        return "[No Name]"
    end
    return vim.fs.relpath(root, name) or vim.fn.fnamemodify(name, ":~")
end

---Special mentions by name.
---@type table<string, conduit.Special>
M.all = {
    buffer = {
        description = "Contents of the buffer you were last in",
        chip = function(ctx)
            local buf = valid_buf(ctx)
            if not buf then
                return { empty = true }
            end
            local name = vim.api.nvim_buf_get_name(buf)
            return { summary = buf_basename(buf), icon_name = name ~= "" and name or nil }
        end,
        resolve = function(ctx)
            if not ctx.buf or not vim.api.nvim_buf_is_valid(ctx.buf) then
                return nil
            end
            local lines = vim.api.nvim_buf_get_lines(ctx.buf, 0, -1, false)
            return ("Buffer %s (%s):\n```%s\n%s\n```"):format(
                buf_label(ctx.buf, ctx.root),
                vim.bo[ctx.buf].filetype,
                vim.bo[ctx.buf].filetype,
                table.concat(lines, "\n")
            )
        end,
    },
    selection = {
        description = "Your last visual selection",
        chip = function(ctx)
            local buf = valid_buf(ctx)
            local s = buf and vim.api.nvim_buf_get_mark(buf, "<")[1] or 0
            local e = buf and vim.api.nvim_buf_get_mark(buf, ">")[1] or 0
            if not buf or s == 0 or e == 0 then
                return { empty = true }
            end
            return { summary = ("%s:%d-%d"):format(buf_basename(buf), s, e) }
        end,
        resolve = function(ctx)
            if not ctx.buf or not vim.api.nvim_buf_is_valid(ctx.buf) then
                return nil
            end
            local s = vim.api.nvim_buf_get_mark(ctx.buf, "<")[1]
            local e = vim.api.nvim_buf_get_mark(ctx.buf, ">")[1]
            if s == 0 or e == 0 then
                return nil
            end
            local lines = vim.api.nvim_buf_get_lines(ctx.buf, s - 1, e, false)
            return ("Selection from %s, lines %d-%d:\n```%s\n%s\n```"):format(
                buf_label(ctx.buf, ctx.root),
                s,
                e,
                vim.bo[ctx.buf].filetype,
                table.concat(lines, "\n")
            )
        end,
    },
    diagnostics = {
        description = "Errors and warnings in open buffers",
        chip = function()
            local n = 0
            for _, count in pairs(vim.diagnostic.count()) do
                n = n + count
            end
            return { summary = tostring(n) }
        end,
        resolve = function(ctx)
            local out = {}
            for _, d in ipairs(vim.diagnostic.get()) do
                if vim.api.nvim_buf_is_valid(d.bufnr) then
                    table.insert(
                        out,
                        ("%s:%d:%d: %s: %s"):format(
                            buf_label(d.bufnr, ctx.root),
                            d.lnum + 1,
                            d.col + 1,
                            severity_names[d.severity] or "diagnostic",
                            (d.message:gsub("\n", " "))
                        )
                    )
                end
            end
            if #out == 0 then
                return "Diagnostics: none."
            end
            table.sort(out)
            return "Diagnostics:\n" .. clip_lines(out, 300)
        end,
    },
    quickfix = {
        description = "Entries in the quickfix list",
        chip = function()
            return { summary = tostring(vim.fn.getqflist({ size = 0 }).size) }
        end,
        resolve = function(ctx)
            local out = {}
            for _, item in ipairs(vim.fn.getqflist()) do
                local where = item.bufnr > 0 and ("%s:%d: "):format(buf_label(item.bufnr, ctx.root), item.lnum) or ""
                table.insert(out, where .. vim.trim(item.text))
            end
            if #out == 0 then
                return "Quickfix list: empty."
            end
            return "Quickfix list:\n" .. clip_lines(out, 300)
        end,
    },
    diff = {
        description = "Uncommitted changes (git diff HEAD)",
        -- No summary: it would take running git on every keystroke.
        resolve = function(ctx)
            local res = vim.system({ "git", "diff", "HEAD" }, { cwd = ctx.root }):wait(5000)
            if res.code ~= 0 then
                return nil
            end
            if vim.trim(res.stdout or "") == "" then
                return "Git diff: no uncommitted changes."
            end
            local diff = res.stdout or ""
            if #diff > MAX_DIFF_BYTES then
                diff = diff:sub(1, MAX_DIFF_BYTES) .. "\n… (truncated)"
            end
            return "Git diff (uncommitted changes):\n```diff\n" .. diff .. "\n```"
        end,
    },
}

return M
