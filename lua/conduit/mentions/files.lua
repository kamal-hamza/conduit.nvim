--- The project's files for `@` completion, from `completion.files.source`
--- (git, fd, rg, a command or a function; `input.file_source` picks). Lists
--- are cached per root. A stale list is served while a fresh one is made in
--- the background, and prompts start listing as they open, so `@` rarely
--- waits. A source that fails or runs past `timeout` falls back to a walk.
local config = require("conduit.config")
local input = require("conduit.input")
local log = require("conduit.log")

local M = {}

M.WALK_DEPTH = 6

---@class conduit.FileListing
---@field files string[]
---@field dirs string[]
---@field time integer When it was made (vim.uv.now())

---@type table<string, conduit.FileListing>
local listings = {}
---@type table<string, { done: boolean }>
local running = {}
---@type table<string, true>
local warned = {}

---@return conduit.FilesConfig
local function options()
    return config.options.completion.files
end

---@param msg string
local function warn_once(msg)
    if not warned[msg] then
        warned[msg] = true
        log.warn("@ files: " .. msg)
    end
end

---@param root? string
---@return string
local function normalize(root)
    return (vim.fs.normalize(root or vim.fn.getcwd()):gsub("(.)/+$", "%1"))
end

---@param root string
---@return conduit.FileSourceEnv
local function env(root)
    local executable = {} ---@type table<string, boolean>
    for _, name in ipairs({ "git", "fd", "fdfind", "rg" }) do
        executable[name] = vim.fn.executable(name) == 1
    end
    return { git = vim.fs.root(root, ".git") ~= nil, executable = executable }
end

---How files under `root` are listed, and why the setting couldn't be followed.
---@param root? string
---@return conduit.FilePlan plan, string? problem
function M.plan(root)
    return input.file_source(options().source, env(normalize(root)))
end

---Files under `root`, at most `max`: depth 6, skipping dot-dirs and node_modules.
---@param root string
---@param max integer
---@return string[]
local function walk(root, max)
    local files = {} ---@type string[]
    for name, type in
        vim.fs.dir(root, {
            depth = M.WALK_DEPTH,
            skip = function(dir)
                local base = vim.fs.basename(dir)
                return not base:match("^%.") and base ~= "node_modules"
            end,
        })
    do
        if type == "file" then
            files[#files + 1] = name
            if #files >= max then
                break
            end
        end
    end
    return files
end

---@param value any
---@return boolean
local function is_string_list(value)
    if type(value) ~= "table" then
        return false
    end
    for _, v in ipairs(value) do
        if type(v) ~= "string" then
            return false
        end
    end
    return true
end

---Start listing `root` unless that's already running.
---@param root string
local function start(root)
    if running[root] then
        return
    end
    local job = { done = false }
    running[root] = job
    local opts = options()
    local max = opts.max

    ---@param files string[]
    local function done(files)
        if job.done then
            return
        end
        job.done = true
        if running[root] == job then
            running[root] = nil
        end
        listings[root] = { files = files, dirs = input.parent_dirs(files), time = vim.uv.now() }
    end
    ---@param reason string
    local function fall_back(reason)
        warn_once(reason .. "; walking the directory instead")
        done(walk(root, max))
    end

    local plan, problem = input.file_source(opts.source, env(root))
    if problem then
        warn_once(problem)
    end
    if plan.kind == "walk" then
        return done(walk(root, max))
    elseif plan.kind == "function" then
        local ok, res = pcall(assert(plan.fn), root)
        if not ok then
            return fall_back("completion.files.source failed: " .. tostring(res))
        elseif not is_string_list(res) then
            return fall_back("completion.files.source didn't return a list of paths")
        end
        return done((input.file_list(res, root, max)))
    end

    local argv = assert(plan.argv)
    if vim.fn.executable(argv[1]) ~= 1 then
        return fall_back(("`%s` isn't on PATH"):format(argv[1]))
    end
    local chunks, lines, full = {}, 0, false ---@type string[], integer, boolean
    local proc ---@type vim.SystemObj?
    local ok, res = pcall(vim.system, argv, {
        cwd = root,
        text = true,
        stdout = function(_, data)
            if data and not full then
                chunks[#chunks + 1] = data
                lines = lines + select(2, data:gsub("\n", ""))
                -- Enough paths: no need to list the rest (say, of a home directory).
                if lines > max and proc then
                    full = true
                    proc:kill("sigterm")
                end
            end
        end,
    }, function(out)
        vim.schedule(function()
            if job.done then
                return
            elseif out.code == 0 or full then
                done((input.file_list(table.concat(chunks), root, max)))
            else
                fall_back(("`%s` exited with %d"):format(argv[1], out.code))
            end
        end)
    end)
    if not ok then
        return fall_back(("`%s` couldn't start: %s"):format(argv[1], tostring(res)))
    end
    proc = res
    vim.defer_fn(function()
        if not job.done then
            pcall(res.kill, res, "sigterm")
            fall_back(("`%s` took longer than %d ms"):format(argv[1], opts.timeout))
        end
    end, opts.timeout)
end

---Relative files and directories under `root` (the working directory by
---default). Serves the cached list while it's fresh, a stale one while a
---fresh one is made, and otherwise waits for the source (up to `timeout`).
---@param root? string
---@return string[] files, string[] dirs
function M.get(root)
    root = normalize(root)
    local ttl = options().cache
    local listing = listings[root]
    if listing and ttl > 0 and vim.uv.now() - listing.time < ttl then
        return listing.files, listing.dirs
    end
    start(root)
    -- Walks and functions finish at once; commands serve the stale list meanwhile.
    listing = listings[root] ~= listing and listings[root] or listing
    if listing and ttl > 0 then
        return listing.files, listing.dirs
    end
    local job = running[root]
    if job then
        vim.wait(options().timeout + 200, function()
            return job.done
        end, 5)
    end
    listing = listings[root]
    if listing then
        return listing.files, listing.dirs
    end
    return {}, {}
end

---Start listing `root` in the background if there's no fresh list (prompts
---call this as they open).
---@param root? string
function M.prefetch(root)
    root = normalize(root)
    local listing = listings[root]
    local ttl = options().cache
    if listing and ttl > 0 and vim.uv.now() - listing.time < ttl then
        return
    end
    start(root)
end

---Forget every list (e.g. after creating files). Listings already running
---still finish.
function M.clear()
    listings = {}
    warned = {}
end

---Where the list comes from (for `:checkhealth`).
---@param root? string
---@return string description, string? problem
function M.describe(root)
    local plan, problem = M.plan(root)
    return input.describe_file_source(plan, options().source), problem
end

return M
