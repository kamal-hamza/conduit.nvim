--- What can be done with a history entry: show it in the sidebar, jump to it,
--- follow up, re-run, revert, delete. Shared by conduit's list and by
--- `history.picker` (`vim.ui.select` or the user's own picker).
local M = {}

---The actions, with jumps and re-runs landing in `origin`.
---@param origin integer A window
---@return conduit.HistoryActions
function M.new(origin)
    ---@return integer
    local function target()
        return vim.api.nvim_win_is_valid(origin) and origin or vim.api.nvim_get_current_win()
    end
    -- Required on use: conduit.inline and conduit.ui.sidebar require the
    -- modules that open the history list.
    return {
        show = function(entry)
            require("conduit.ui.sidebar").show({ entry = entry })
        end,
        jump = function(entry)
            require("conduit.history.view").jump_to_entry(entry, target())
        end,
        follow_up = function(entry)
            if entry.kind == "answer" then
                require("conduit.inline").follow_up_entry(entry)
            end
        end,
        rerun = function(entry)
            if entry.kind == "change" then
                return
            end
            local win = target()
            require("conduit.history.view").jump_to_entry(entry, win)
            local buf = vim.api.nvim_win_get_buf(win)
            local last = math.min(entry.line2, vim.api.nvim_buf_line_count(buf))
            require("conduit.inline").request(
                math.min(entry.line1, last),
                last,
                entry.prompt,
                entry.kind == "edit" and "edit" or "ask"
            )
        end,
        revert = function(entry)
            return require("conduit.history.revert").revert_entry(entry)
        end,
        delete = function(entry)
            require("conduit.history").delete_entry(entry.id)
        end,
    }
end

return M
