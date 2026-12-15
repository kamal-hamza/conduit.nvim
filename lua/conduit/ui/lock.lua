--- Read-only line ranges in a buffer, for lines an agent's pending edit is
--- about to replace. Neovim has no such thing, so typing in one is stopped
--- (`InsertCharPre`), and any other change that touches one (`dd`, `p`, `:s`,
--- a formatter, another plugin) is undone right after: the buffer's lines are
--- shadowed while it has locks, so the lines a change replaced are known and
--- put back exactly, joined to the change's undo step. `edits.locks` decides
--- what a change did to a lock.
local hl = require("conduit.ui.hl")
local locks = require("conduit.edits.locks")

local M = {}

local ns = vim.api.nvim_create_namespace("conduit.lock")

---@class conduit.Lock: conduit.LockRows
---@field buf integer
---@field mark? integer Extmark that shows the locked rows

---What's known about a buffer with locks.
---@class conduit.LockedBuf
---@field locks table<integer, conduit.Lock> By id
---@field shadow string[] The buffer's lines, kept up to date from its changes
---@field undo { first: integer, new_last: integer, old: string[] }[] Changes to put back, oldest first

---@type table<integer, conduit.LockedBuf>
local bufs = {}
---Buffers whose changes are being watched (`nvim_buf_attach` can't be undone, only ignored).
---@type table<integer, true>
local attached = {}
-- conduit's own changes (an edit landing, an undo) aren't the user's.
local writing = 0
-- Putting back what a change replaced: the locks are already where it puts their lines.
local undoing = false
local last_warning = 0

local function warn()
    local now = vim.uv.now()
    if now - last_warning > 2000 then
        last_warning = now
        vim.notify("[conduit] those lines are locked: the agent is about to change them", vim.log.levels.WARN)
    end
end

---Show the lock's rows.
---@param lock conduit.Lock
local function place(lock)
    if not vim.api.nvim_buf_is_valid(lock.buf) then
        return
    end
    local last_line = vim.api.nvim_buf_get_lines(lock.buf, lock.last, lock.last + 1, false)[1] or ""
    lock.mark = vim.api.nvim_buf_set_extmark(lock.buf, ns, lock.first, 0, {
        id = lock.mark,
        end_row = lock.last,
        end_col = #last_line,
        line_hl_group = "ConduitEditLocked",
        sign_text = "▎",
        sign_hl_group = "ConduitEditSign",
        priority = 200,
    })
end

---Run `fn` as conduit's own change, which the guard lets through.
---@param fn fun()
function M.as_conduit(fn)
    writing = writing + 1
    local ok, err = pcall(fn)
    writing = writing - 1
    if not ok then
        error(err, 0)
    end
end

---Put back what the changes that touched locks replaced, newest first.
---@param buf integer
local function undo_violations(buf)
    local state = bufs[buf]
    if not state or #state.undo == 0 or not vim.api.nvim_buf_is_valid(buf) then
        return
    end
    local undo = state.undo
    state.undo = {}
    undoing = true
    local ok, err = pcall(M.as_conduit, function()
        vim.api.nvim_buf_call(buf, function()
            -- Part of the change it undoes: one `u` takes both back.
            pcall(vim.cmd.undojoin)
        end)
        for i = #undo, 1, -1 do
            local u = undo[i]
            vim.api.nvim_buf_set_lines(buf, u.first, u.new_last, false, u.old)
        end
    end)
    undoing = false
    if not ok then
        error(err, 0)
    end
    if not next(state.locks) then
        bufs[buf] = nil
    end
    for _, lock in pairs(state.locks) do
        place(lock)
    end
    warn()
end

---@param buf integer
---@param first integer
---@param last integer
---@param new_last integer
local function on_lines(buf, first, last, new_last)
    local state = bufs[buf]
    if not state then
        return
    end
    local new = vim.api.nvim_buf_get_lines(buf, first, new_last, false)
    local old = locks.splice(state.shadow, first, last, new)
    if undoing then
        return
    elseif writing > 0 then
        if #state.undo == 0 then
            for _, lock in pairs(state.locks) do
                lock.first, lock.last = locks.covering(lock, first, last, new_last)
            end
        end
        return
    end
    local touched = #state.undo > 0
    for _, lock in pairs(state.locks) do
        touched = touched or locks.is_touched(lock, first, last)
    end
    if touched then
        -- Undone after the change, since buffers can't change inside on_lines.
        -- The locks stay where they were: that's where the undo puts their lines.
        -- Changes between a violation and its undo are undone with it.
        table.insert(state.undo, { first = first, new_last = new_last, old = old })
        if #state.undo == 1 then
            vim.schedule(function()
                undo_violations(buf)
            end)
        end
        return
    end
    for _, lock in pairs(state.locks) do
        lock.first, lock.last = locks.shifted(lock, first, last, new_last)
    end
end

---@param buf integer
local function watch(buf)
    if attached[buf] then
        return
    end
    attached[buf] = true
    vim.api.nvim_buf_attach(buf, false, {
        on_lines = function(_, b, _, first, last, new_last)
            if not bufs[b] then
                attached[b] = nil
                return true -- detach: no locks left
            end
            on_lines(b, first, last, new_last)
        end,
        on_reload = function(_, b)
            local state = bufs[b]
            if state then
                state.shadow = vim.api.nvim_buf_get_lines(b, 0, -1, false)
            end
        end,
        on_detach = function(_, b)
            attached[b] = nil
            bufs[b] = nil
        end,
    })
    vim.api.nvim_create_autocmd("InsertCharPre", {
        buffer = buf,
        group = vim.api.nvim_create_augroup("conduit.lock." .. buf, { clear = true }),
        callback = function()
            local row = vim.api.nvim_win_get_cursor(0)[1] - 1
            if M.is_locked(buf, row) then
                vim.v.char = ""
                warn()
            end
        end,
    })
end

local next_id = 0

---Lock rows `first`..`last` (0-based, inclusive) of `buf`.
---@param buf integer
---@param first integer
---@param last integer
---@return integer id
function M.lock(buf, first, last)
    hl.setup()
    next_id = next_id + 1
    local state = bufs[buf]
    if not state then
        state = { locks = {}, shadow = vim.api.nvim_buf_get_lines(buf, 0, -1, false), undo = {} }
        bufs[buf] = state
    end
    local lock = { buf = buf, first = first, last = last } ---@type conduit.Lock
    state.locks[next_id] = lock
    place(lock)
    watch(buf)
    return next_id
end

---@param buf integer
---@param id integer
function M.unlock(buf, id)
    local state = bufs[buf]
    local lock = state and state.locks[id]
    if not state or not lock then
        return
    end
    state.locks[id] = nil
    if vim.api.nvim_buf_is_valid(buf) and lock.mark then
        pcall(vim.api.nvim_buf_del_extmark, buf, ns, lock.mark)
    end
    if not next(state.locks) and #state.undo == 0 then
        bufs[buf] = nil
    end
end

---0-based rows of a lock now, or nil when it's gone.
---@param buf integer
---@param id integer
---@return integer? first, integer? last
function M.rows(buf, id)
    local lock = bufs[buf] and bufs[buf].locks[id]
    if lock then
        return lock.first, lock.last
    end
end

---Whether 0-based `row` of `buf` is locked.
---@param buf integer
---@param row integer
---@return boolean
function M.is_locked(buf, row)
    for _, lock in pairs(bufs[buf] and bufs[buf].locks or {}) do
        if locks.contains(lock, row) then
            return true
        end
    end
    return false
end

---Redraw the locks of `buf` after conduit changed lines under them.
---@param buf integer
function M.refresh(buf)
    for _, lock in pairs(bufs[buf] and bufs[buf].locks or {}) do
        place(lock)
    end
end

---Undo changes that touched `buf`'s locks now, instead of after the change's
---event (tests).
---@param buf integer
function M.check(buf)
    undo_violations(buf)
end

return M
