--- Locked line ranges: lines an agent's pending edit is about to replace,
--- which the user mustn't change meanwhile. Changes arrive the way
--- `nvim_buf_attach`'s `on_lines` reports them: old rows `first`..`last`
--- (0-based, end exclusive) became rows `first`..`new_last`.
local M = {}

---@class conduit.LockRows
---@field first integer 0-based first locked row
---@field last integer 0-based last locked row

---Whether 0-based `row` is inside a lock.
---@param lock conduit.LockRows
---@param row integer
---@return boolean
function M.contains(lock, row)
    return row >= lock.first and row <= lock.last
end

---Whether a change touches a lock. Lines inserted right before its first row
---or right after its last aren't inside it; lines inserted between its rows are.
---@param lock conduit.LockRows
---@param first integer
---@param last integer Old end, exclusive
---@return boolean
function M.is_touched(lock, first, last)
    if first == last then
        return first > lock.first and first <= lock.last
    end
    return first <= lock.last and last - 1 >= lock.first
end

---Where a lock is after a change that didn't touch it.
---@param lock conduit.LockRows
---@param first integer
---@param last integer Old end, exclusive
---@param new_last integer New end, exclusive
---@return integer first, integer last
function M.shifted(lock, first, last, new_last)
    if last <= lock.first then
        local delta = new_last - last
        return lock.first + delta, lock.last + delta
    end
    return lock.first, lock.last
end

---Where a lock is after conduit itself changed lines under it (another
---pending edit landed): it covers whatever replaced them.
---@param lock conduit.LockRows
---@param first integer
---@param last integer Old end, exclusive
---@param new_last integer New end, exclusive
---@return integer first, integer last
function M.covering(lock, first, last, new_last)
    if not M.is_touched(lock, first, last) then
        return M.shifted(lock, first, last, new_last)
    end
    local delta = new_last - last
    local lock_first = math.min(lock.first, first)
    local lock_last = math.max(lock.last + delta, new_last - 1)
    return lock_first, math.max(lock_first, lock_last)
end

---Apply a change to a copy of the buffer's lines, returning the lines it replaced.
---@param shadow string[] Mutated
---@param first integer
---@param last integer Old end, exclusive
---@param new string[] The new rows
---@return string[] old
function M.splice(shadow, first, last, new)
    local old = {}
    for i = first + 1, last do
        table.insert(old, shadow[i])
    end
    for _ = first + 1, last do
        table.remove(shadow, first + 1)
    end
    for i, line in ipairs(new) do
        table.insert(shadow, first + i, line)
    end
    return old
end

return M
