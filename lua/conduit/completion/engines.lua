--- The completion engine prompts use, and the few things conduit needs from it:
--- is its menu open, accept the item (for `<CR>`), open the menu again, and keep
--- other sources out of the prompt (`completion.exclusive`). The engine's look,
--- sorting and keys stay the user's.
local config = require("conduit.config")
local input = require("conduit.input")
local lsp = require("conduit.completion.lsp")

local M = {}

local FILETYPE = "conduit_input"

local function pum_visible()
    return vim.fn.pumvisible() == 1
end

local function pum_accept()
    -- With 'completeopt' noselect nothing is selected yet: take the first item.
    local none = vim.fn.complete_info({ "selected" }).selected == -1
    vim.api.nvim_feedkeys(vim.keycode(none and "<C-n><C-y>" or "<C-y>"), "n", false)
end

---@class conduit.CompletionConsumer
---@field label string
---@field visible fun(): boolean
---@field accept fun()
---@field show? fun()
---@field exclusive? fun(buf: integer) Keep the engine's other sources out of the prompt
---@field nothing? fun() conduit has nothing to complete at the cursor

-- Engines are only used once loaded, so `package.loaded` always has them here.
---@type table<string, conduit.CompletionConsumer>
M.consumers = {
    blink = {
        label = "blink.cmp",
        visible = function()
            return package.loaded["blink.cmp"].is_menu_visible()
        end,
        accept = function()
            package.loaded["blink.cmp"].accept()
        end,
        show = function()
            package.loaded["blink.cmp"].show()
        end,
        exclusive = function()
            local ok, cfg = pcall(require, "blink.cmp.config")
            if ok and type(cfg.sources) == "table" then
                cfg.sources.per_filetype = cfg.sources.per_filetype or {}
                if cfg.sources.per_filetype[FILETYPE] == nil then
                    cfg.sources.per_filetype[FILETYPE] = { "lsp" }
                end
            end
        end,
    },
    cmp = {
        label = "nvim-cmp",
        visible = function()
            return package.loaded["cmp"].visible()
        end,
        accept = function()
            -- Typed as any: the tests' stand-in for cmp would otherwise fix its type.
            local cmp = package.loaded["cmp"] ---@type any
            cmp.confirm({ select = true })
        end,
        show = function()
            package.loaded["cmp"].complete()
        end,
        -- cmp keeps a source's old items when it answers with none (e.g. after <C-u>).
        nothing = function()
            local cmp = package.loaded["cmp"]
            if cmp.visible() then
                cmp.close()
            end
        end,
    },
    mini = {
        label = "mini.completion",
        visible = pum_visible,
        accept = pum_accept,
        show = function()
            -- No fallback: only the language servers' items.
            _G.MiniCompletion.complete_twostage(false, true)
        end,
        exclusive = function(buf)
            -- Its fallback completes buffer words when the server has nothing.
            vim.b[buf].minicompletion_config = { fallback_action = function() end }
        end,
    },
    builtin = {
        label = "vim.lsp.completion",
        visible = pum_visible,
        accept = pum_accept,
        show = function()
            vim.lsp.completion.get()
        end,
    },
    coc = {
        label = "coc.nvim",
        visible = function()
            return vim.fn["coc#pum#visible"]() == 1
        end,
        accept = function()
            -- Keys to feed, like its mappings do; selects the first item if none is.
            vim.api.nvim_feedkeys(vim.fn["coc#pum#select_confirm"](), "n", false)
        end,
        show = function()
            vim.fn["coc#start"]()
        end,
        exclusive = function(buf)
            require("conduit.completion.coc").exclusive(buf)
        end,
    },
    native = {
        label = "conduit's popup",
        visible = pum_visible,
        accept = pum_accept,
        show = function()
            require("conduit.completion.native").refresh(vim.api.nvim_get_current_buf())
        end,
    },
}

---Which engines are loaded.
---@return table<string, boolean>
function M.loaded()
    return {
        coc = vim.g.did_coc_loaded ~= nil,
        blink = package.loaded["blink.cmp"] ~= nil,
        cmp = package.loaded["cmp"] ~= nil,
        mini = package.loaded["mini.completion"] ~= nil,
    }
end

---The configured engine, with the old `mentions.completion` still honoured.
---@return string|false
local function configured()
    local engine = config.options.completion.engine
    local legacy = type(config.options.mentions) == "table" and config.options.mentions.completion
    if engine == "auto" and legacy and legacy ~= "auto" then
        return legacy == "blink" and "lsp" or legacy
    end
    return engine
end

---The engine in use: "lsp" (with the plugin reading it), "coc", "native" or false.
---@return "lsp"|"coc"|"native"|false engine, string? via
function M.current()
    return input.pick_engine(configured(), M.loaded())
end

---@return conduit.CompletionConsumer?
function M.consumer()
    local engine, via = M.current()
    if not engine then
        return nil
    end
    return M.consumers[engine == "lsp" and via or engine]
end

---@return boolean
local function exclusive()
    return config.options.completion.exclusive ~= false
end

local cmp_source ---@type string?

---Point nvim-cmp at conduit for the prompt filetype (once). Without
---cmp-nvim-lsp, conduit registers its own cmp source instead of the server.
---@return string source The cmp source name conduit's items come from
local function setup_cmp()
    if cmp_source then
        return cmp_source
    end
    local cmp = package.loaded["cmp"]
    cmp_source = "nvim_lsp"
    if not pcall(require, "cmp_nvim_lsp") then
        cmp_source = "conduit"
        cmp.register_source("conduit", require("conduit.completion.cmp").new())
    end
    local ok, cfg = pcall(require, "cmp.config")
    -- The user's own settings for the prompt win.
    if ok and type(cfg.filetypes) == "table" and cfg.filetypes[FILETYPE] ~= nil then
        return cmp_source
    end
    if exclusive() then
        cmp.setup.filetype(FILETYPE, { sources = { { name = cmp_source } } })
    elseif cmp_source == "conduit" then
        local global = ok and type(cfg.global) == "table" and cfg.global.sources or {}
        cmp.setup.filetype(FILETYPE, { sources = vim.list_extend({ { name = "conduit" } }, vim.deepcopy(global)) })
    end
    return cmp_source
end

---Detach every other language server from `buf`, now and when they attach.
---@param buf integer
local function keep_only_conduit(buf)
    local function detach(client)
        if client and client.name ~= lsp.NAME then
            vim.schedule(function()
                if vim.api.nvim_buf_is_valid(buf) and vim.lsp.buf_is_attached(buf, client.id) then
                    vim.lsp.buf_detach_client(buf, client.id)
                end
            end)
        end
    end
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
        detach(client)
    end
    vim.api.nvim_create_autocmd("LspAttach", {
        buffer = buf,
        callback = function(ev)
            detach(vim.lsp.get_client_by_id(ev.data.client_id))
        end,
    })
end

---Set up completion in prompt buffer `buf` for the current engine.
---@param buf integer
function M.attach(buf)
    local engine, via = M.current()
    if not engine then
        vim.b[buf].completion = false
        return
    elseif engine == "native" then
        require("conduit.completion.native").attach(buf)
        return
    elseif engine == "coc" then
        -- coc leaves `nofile` buffers alone unless asked, and only loads a vim
        -- source once a buffer of its filetype is attached.
        vim.b[buf].coc_force_attach = 1
        local coc = M.consumers.coc
        if exclusive() and coc.exclusive then
            coc.exclusive(buf)
        end
        return
    end
    if via == "cmp" and setup_cmp() == "conduit" then
        if exclusive() then
            keep_only_conduit(buf)
        end
        return
    end
    if via == "builtin" then
        vim.api.nvim_create_autocmd("LspAttach", {
            buffer = buf,
            callback = function(ev)
                local client = vim.lsp.get_client_by_id(ev.data.client_id)
                if client and client.name == lsp.NAME then
                    vim.lsp.completion.enable(true, client.id, buf, { autotrigger = true })
                end
            end,
        })
    end
    lsp.attach(buf)
    if exclusive() then
        local consumer = M.consumers[via]
        if consumer and consumer.exclusive then
            consumer.exclusive(buf)
        end
        keep_only_conduit(buf)
    end
end

---Accept the open completion item, if a menu is open.
---@return boolean accepted
function M.accept()
    local custom = config.options.completion.accept
    if custom then
        return custom() == true
    end
    local consumer = M.consumer()
    if consumer then
        local ok, visible = pcall(consumer.visible)
        if ok and visible then
            consumer.accept()
            return true
        end
    end
    -- A popup the user opened another way (<C-x><C-o>, ...).
    if pum_visible() then
        pum_accept()
        return true
    end
    return false
end

---Tell the engine there's nothing to complete at the cursor (exclusive mode only:
---otherwise its menu holds the user's other sources too).
function M.nothing()
    local consumer = M.consumer()
    if consumer and consumer.nothing and exclusive() then
        vim.schedule(function()
            pcall(consumer.nothing)
        end)
    end
end

---Open the menu again (after accepting a directory), unless it's open.
function M.show()
    local consumer = M.consumer()
    if not consumer or not consumer.show or vim.fn.mode() ~= "i" then
        return
    end
    local ok, visible = pcall(consumer.visible)
    if not (ok and visible) then
        pcall(consumer.show)
    end
end

---@return string
function M.describe()
    local engine, via = M.current()
    if not engine then
        return "off (completion.engine = false)"
    end
    local consumer = M.consumer()
    local label = consumer and consumer.label or tostring(engine)
    local how = ({
        lsp = "through conduit's in-process language server",
        coc = "through conduit's coc source",
        native = "no completion engine found",
    })[engine]
    if engine == "lsp" and via == "cmp" and cmp_source == "conduit" then
        how = "through conduit's cmp source (cmp-nvim-lsp isn't installed)"
    end
    local only = engine ~= "native" and exclusive() and "; only conduit's items in the prompt" or ""
    return ("%s, %s%s"):format(label, how, only)
end

return M
