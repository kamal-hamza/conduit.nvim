--- An in-process language server for prompt buffers. It only offers completion
--- (`@` mentions, `/` commands), so any engine that reads Neovim's LSP client
--- (blink.cmp, nvim-cmp with cmp-nvim-lsp, mini.completion, vim.lsp.completion)
--- shows conduit's items with the user's own look and keys.
local fs = require("conduit.fs")
local input = require("conduit.input")

local M = {}

M.NAME = "conduit"

-- Re-open the menu after accepting a directory, to keep going inside it.
M.COMPLETE_COMMAND = "conduit.complete"

local to_buf = fs.uri_to_buf

---@type table<string, fun(params: table): any>
local handlers = {
    initialize = function()
        return {
            capabilities = {
                -- Byte columns, so ranges are plain string indices.
                positionEncoding = "utf-8",
                completionProvider = {
                    triggerCharacters = input.TRIGGER_CHARACTERS,
                    resolveProvider = true,
                },
                executeCommandProvider = { commands = { M.COMPLETE_COMMAND } },
            },
            serverInfo = { name = M.NAME },
        }
    end,
    shutdown = function()
        return nil
    end,
    ["textDocument/completion"] = function(params)
        local buf = to_buf(params.textDocument.uri)
        if not vim.api.nvim_buf_is_loaded(buf) then
            return { isIncomplete = false, items = {} }
        end
        local items, incomplete =
            require("conduit.completion").items(buf, params.position.line, params.position.character)
        return { isIncomplete = incomplete, items = items }
    end,
    ["completionItem/resolve"] = function(item)
        return require("conduit.completion").resolve(item)
    end,
    ["workspace/executeCommand"] = function(params)
        if params.command == M.COMPLETE_COMMAND then
            require("conduit.completion.engines").show()
        end
        return nil
    end,
}

local next_id = 0

---What `vim.lsp.start` needs from the client object its `cmd` returns (named
---`vim.lsp.rpc.PublicClient` in Neovim 0.11, `vim.lsp.rpc.Client` later).
---@class conduit.LspServer
---@field request fun(method: string, params: table?, callback: fun(err?: table, result: any), notify_reply_callback?: fun(id: integer)): boolean, integer?
---@field notify fun(method: string, params: any): boolean
---@field is_closing fun(): boolean
---@field terminate fun()

---The server, as the client object `vim.lsp.start` takes for `cmd`.
---@param dispatchers vim.lsp.rpc.Dispatchers
---@return conduit.LspServer
local function server(dispatchers)
    local closing = false
    return {
        request = function(method, params, callback, notify_reply_callback)
            next_id = next_id + 1
            local id = next_id
            if method == "initialize" then
                -- At once, so the client is ready (and attached) before the prompt
                -- enters insert mode: engines such as cmp-nvim-lsp only look for
                -- servers on InsertEnter. The client doesn't track this request.
                callback(nil, handlers.initialize(params))
                return true, id
            end
            -- Reply on a later tick, the way a real server would: the client
            -- records the request as pending after this returns.
            vim.schedule(function()
                local handler = handlers[method]
                if not handler then
                    callback({ code = -32601, message = "method not found: " .. method }, nil)
                else
                    local ok, result = pcall(handler, params or {})
                    if ok then
                        callback(nil, result)
                    else
                        callback({ code = -32603, message = tostring(result) }, nil)
                    end
                end
                if notify_reply_callback then
                    notify_reply_callback(id)
                end
            end)
            return true, id
        end,
        notify = function(method)
            if method == "exit" then
                closing = true
                dispatchers.on_exit(0, 0)
            end
            return true
        end,
        is_closing = function()
            return closing
        end,
        terminate = function()
            closing = true
        end,
    }
end

---Attach the server to prompt buffer `buf` (one client for every prompt).
---@param buf integer
---@return integer? client_id
function M.attach(buf)
    -- Each prompt needs its own URI; unnamed buffers all map to `file://`.
    if vim.api.nvim_buf_get_name(buf) == "" then
        vim.api.nvim_buf_set_name(buf, ("conduit://prompt/%d"):format(buf))
    end
    vim.lsp.commands[M.COMPLETE_COMMAND] = vim.lsp.commands[M.COMPLETE_COMMAND]
        or function()
            require("conduit.completion.engines").show()
        end
    return vim.lsp.start({ name = M.NAME, cmd = server, root_dir = vim.fn.getcwd() }, {
        bufnr = buf,
        reuse_client = function(client)
            return client.name == M.NAME
        end,
    })
end

return M
