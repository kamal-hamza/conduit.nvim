--- `@` mentions in prompt text.
local M = {}

-- Characters allowed in a mention; mentions end at whitespace.
M.PATH_CHARS = "[^%s`'\"<>()%[%]{}]"

---The names a mention may stand for, for each `@` in `text`: as written, then
---without trailing sentence punctuation ("look at @foo.lua.").
---@param text string
---@return string[][]
function M.mention_tokens(text)
    local out = {} ---@type string[][]
    for token in (" " .. text):gmatch("%s@(" .. M.PATH_CHARS .. "+)") do
        local stripped = token:gsub("[%.,;:!?]+$", "")
        table.insert(out, { token, stripped })
    end
    return out
end

---If the text before the cursor ends in a mention being typed, return the
---1-based byte index of its `@` and the text typed after it.
---@param before string
---@return integer?, string?
function M.typed_mention(before)
    local start, _, query = before:find("@(" .. M.PATH_CHARS .. "*)$")
    if not start or (start > 1 and not before:sub(start - 1, start - 1):match("%s")) then
        return nil
    end
    return start, query
end

-- File extensions that usually hold an image, for completion details.
local IMAGE_EXTS = { png = true, jpg = true, jpeg = true, gif = true, webp = true }

---Whether `path` looks like an image from its extension (cheap, for completion).
---@param path string
---@return boolean
function M.is_image_name(path)
    return IMAGE_EXTS[(path:match("%.(%w+)$") or ""):lower()] == true
end

---The MIME type of an image from its first 12 bytes, or nil if it isn't a PNG,
---JPEG, GIF or WebP image. Extensions are ignored so a mislabeled text file
---isn't sent as an image.
---@param head string
---@return string?
function M.image_mime(head)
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

return M
