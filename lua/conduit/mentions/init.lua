--- `@` mentions in prompts: files, directories and special context such as
--- `@diagnostics`. Turns them into ACP content blocks when sending; completion
--- lives in `mentions.completion`.
local fs = require("conduit.fs")
local specials = require("conduit.mentions.specials")

local M = {}

-- Files larger than this are sent as links for the agent to read itself.
M.max_embed_bytes = 256 * 1024
-- Images larger than this are sent as links (the Anthropic per-image limit).
M.max_image_bytes = 5 * 1024 * 1024
M.max_dir_entries = 300

-- Characters allowed in a mention; mentions end at whitespace.
M.PATH_CHARS = "[^%s`'\"<>()%[%]{}]"

---@class conduit.MentionCtx
---@field root string Directory relative paths resolve against
---@field buf? integer The buffer `@buffer` / `@selection` refer to

---@class conduit.Mention
---@field name string As written after `@`
---@field special? string Special mention name
---@field rel? string
---@field abs? string
---@field dir? boolean

---Mentions in `text` that refer to something real, in order and deduplicated.
---@param text string
---@param root? string
---@return conduit.Mention[]
function M.parse_mentions(text, root)
    root = root or vim.fn.getcwd()
    local out, seen = {}, {}
    for token in (" " .. text):gmatch("%s@(" .. M.PATH_CHARS .. "+)") do
        -- Allow trailing sentence punctuation: "look at @foo.lua."
        for _, name in ipairs({ token, (token:gsub("[%.,;:!?]+$", "")) }) do
            local special = specials.all[name] ---@type conduit.Special?
            if special then
                if not seen[name] then
                    seen[name] = true
                    table.insert(out, { name = name, special = name })
                end
                break
            end
            local expanded = name:gsub("^~", vim.env.HOME)
            local abs = vim.startswith(expanded, "/") and expanded or vim.fs.joinpath(root, expanded)
            abs = vim.fs.normalize(abs)
            local stat = vim.uv.fs_stat(abs)
            if stat then
                if not seen[abs] then
                    seen[abs] = true
                    table.insert(out, {
                        name = name,
                        rel = vim.fs.relpath(root, abs) or abs,
                        abs = abs,
                        dir = stat.type == "directory",
                    })
                end
                break
            end
        end
    end
    return out
end

---@param abs string
---@param rel string
---@return string
function M.dir_listing(abs, rel)
    local entries = {}
    for name, type in vim.fs.dir(abs, { depth = 2 }) do
        if not name:match("^%.") and not name:match("/%.") then
            table.insert(entries, type == "directory" and name .. "/" or name)
            if #entries >= M.max_dir_entries then
                table.insert(entries, "…")
                break
            end
        end
    end
    table.sort(entries)
    return ("Directory %s/ contains:\n%s"):format(rel, table.concat(entries, "\n"))
end

-- File extensions that usually hold an image, for completion details.
local IMAGE_EXTS = { png = true, jpg = true, jpeg = true, gif = true, webp = true }

---Whether `path` looks like an image from its extension (cheap, for completion).
---@param path string
---@return boolean
function M.is_image_name(path)
    return IMAGE_EXTS[(path:match("%.(%w+)$") or ""):lower()] == true
end

---The MIME type of an image file, from its signature, or nil if it isn't a
---PNG, JPEG, GIF or WebP image. Extensions are ignored so a mislabeled text
---file isn't sent as an image.
---@param abs string
---@return string?
function M.image_mime(abs)
    local f = io.open(abs, "rb")
    if not f then
        return nil
    end
    local head = f:read(12) or ""
    f:close()
    if head:sub(1, 8) == "\137PNG\r\n\26\n" then
        return "image/png"
    elseif head:sub(1, 3) == "\255\216\255" then
        return "image/jpeg"
    elseif head:sub(1, 6) == "GIF87a" or head:sub(1, 6) == "GIF89a" then
        return "image/gif"
    elseif head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then
        return "image/webp"
    end
end

---@param abs string
---@param uri string
---@param mime string
---@return table? ImageContent
local function image_block(abs, uri, mime)
    local f = io.open(abs, "rb")
    if not f then
        return nil
    end
    local bytes = f:read("*a")
    f:close()
    return { type = "image", mimeType = mime, data = vim.base64.encode(bytes), uri = uri }
end

---@param mention conduit.Mention
---@param caps table ACP PromptCapabilities
---@param ctx conduit.MentionCtx
---@param warnings string[] Collects reasons images were sent as links
---@return table? ContentBlock
local function mention_block(mention, caps, ctx, warnings)
    if mention.special then
        local text = specials.all[mention.special].resolve(ctx)
        return text and { type = "text", text = ("<context name=%q>\n%s\n</context>"):format(mention.special, text) }
    end
    local abs, rel = mention.abs, mention.rel
    if not abs or not rel then
        return nil
    end
    local uri = vim.uri_from_fname(abs)
    local link = { type = "resource_link", uri = uri, name = rel }
    local mime = not mention.dir and M.image_mime(abs)
    if mime then
        local stat = vim.uv.fs_stat(abs)
        if caps.image ~= true then
            table.insert(warnings, ("the agent doesn't accept images, sent @%s as a link"):format(rel))
        elseif stat and stat.size > M.max_image_bytes then
            table.insert(
                warnings,
                ("@%s is larger than %g MB, sent as a link"):format(rel, M.max_image_bytes / (1024 * 1024))
            )
        else
            local img = image_block(abs, uri, mime)
            if img then
                return img
            end
        end
        link.mimeType = mime
        return link
    end
    if caps.embeddedContext ~= true then
        return link
    end
    if mention.dir then
        local text = M.dir_listing(abs, rel)
        return { type = "resource", resource = { uri = uri, mimeType = "text/plain", text = text } }
    end
    local stat = vim.uv.fs_stat(abs)
    if stat and stat.size > M.max_embed_bytes then
        return link
    end
    local read = fs.read_text_file({ path = abs })
    if not read or read.content:find("\0", 1, true) then
        -- Missing or binary.
        return link
    end
    return { type = "resource", resource = { uri = uri, text = read.content } }
end

---Turn prompt text into ACP content blocks: the text itself, then one block per mention.
---Images become `image` blocks when the agent accepts them; otherwise they're
---sent as links with a warning.
---@param text string
---@param agent? { info?: table } Only its prompt capabilities are used
---@param ctx? { root?: string, buf?: integer }
---@return table[]
function M.prompt_blocks(text, agent, ctx)
    ctx = ctx or {}
    ---@type conduit.MentionCtx
    local full = { root = ctx.root or vim.fn.getcwd(), buf = ctx.buf or M.last_file_buf() }
    local agent_caps = agent and agent.info and agent.info.agentCapabilities or {}
    local caps = agent_caps.promptCapabilities or {}
    local blocks = { { type = "text", text = text } }
    local warnings = {} ---@type string[]
    for _, mention in ipairs(M.parse_mentions(text, full.root)) do
        local b = mention_block(mention, caps, full, warnings)
        if b then
            table.insert(blocks, b)
        end
    end
    if #warnings > 0 then
        vim.notify("[conduit] " .. table.concat(warnings, "\n"), vim.log.levels.WARN)
    end
    return blocks
end

---The last regular buffer the user was in (tracked by plugin/conduit.lua).
---@return integer?
function M.last_file_buf()
    local buf = vim.g.conduit_last_buf
    if buf and vim.api.nvim_buf_is_valid(buf) then
        return buf
    end
end

return M
