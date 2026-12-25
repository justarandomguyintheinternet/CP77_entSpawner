local byte, char, find, match, sub = string.byte, string.char, string.find, string.match, string.sub
local clock = os.clock
local floor = math.floor

---JSON decoder that can stop in the middle of a document and carry on in a later frame.
---
---`json.decode` runs to the end of the text in one call, which freezes the game for as long as a
---multi-megabyte project takes. This one keeps its nesting in tables instead of on the call stack, so
---it can return at any token. It accepts and produces exactly what `json.decode` does.
---@class jsonReader
---@field text string
---@field position integer Next byte to read.
---@field mode integer
---@field depth integer Number of open containers.
---@field containers table[] Open containers, outermost first.
---@field keys (string|integer)[] Per open container, where its next value goes.
---@field isArray boolean[] Per open container, whether it is an array.
---@field result any Decoded document, only complete once `step` returned `"done"`.
local jsonReader = {}
jsonReader.__index = jsonReader

---Tokens read between clock checks.
local TOKENS_PER_CHECK = 256

---A value is required.
local MODE_VALUE = 1
---First thing after `[` or after a comma in an array: a value, or the end of the array.
local MODE_ELEMENT = 2
---First thing after `{` or after a comma in an object: a key, or the end of the object.
local MODE_KEY = 3
---Right after a value: a comma, the end of the container, or the end of the text.
local MODE_NEXT = 4

local QUOTE, BACKSLASH, COMMA, COLON, MINUS = 34, 92, 44, 58, 45
local ZERO, NINE = 48, 57
local OPEN_ARRAY, CLOSE_ARRAY, OPEN_OBJECT, CLOSE_OBJECT = 91, 93, 123, 125

local ESCAPES = {
    ["\\"] = "\\", ["/"] = "/", ['"'] = '"',
    b = "\b", f = "\f", n = "\n", r = "\r", t = "\t"
}

---@param text string
---@param position integer
---@return integer position First non-blank byte at or after `position`, past the end when there is none.
---@return integer? code That byte.
local function skipBlanks(text, position)
    local code = byte(text, position)
    if code == 32 or code == 10 or code == 13 or code == 9 then
        position = find(text, "[^ \t\r\n]", position) or #text + 1
        code = byte(text, position)
    end

    return position, code
end

---@param code integer Unicode codepoint.
---@return string? encoded `nil` when the codepoint does not exist.
local function encodeUtf8(code)
    if code <= 0x7f then
        return char(code)
    elseif code <= 0x7ff then
        return char(floor(code / 64) + 192, code % 64 + 128)
    elseif code <= 0xffff then
        return char(floor(code / 4096) + 224, floor(code % 4096 / 64) + 128, code % 64 + 128)
    elseif code <= 0x10ffff then
        return char(floor(code / 262144) + 240, floor(code % 262144 / 4096) + 128,
            floor(code % 4096 / 64) + 128, code % 64 + 128)
    end
end

---@param text string
---@param position integer Position of the opening quote.
---@return string? value `nil` when the string is malformed.
---@return integer position Just past the closing quote, or where the problem is.
local function readString(text, position)
    local from = position + 1
    local parts = nil

    while true do
        local stop = find(text, '["\\%z\1-\31]', from)
        if not stop then return nil, position end

        local code = byte(text, stop)
        if code == QUOTE then
            local tail = sub(text, from, stop - 1)
            if not parts then return tail, stop + 1 end

            parts[#parts + 1] = tail
            return table.concat(parts), stop + 1
        end
        if code ~= BACKSLASH then return nil, stop end

        parts = parts or {}
        parts[#parts + 1] = sub(text, from, stop - 1)

        local escape = sub(text, stop + 1, stop + 1)
        local decoded = ESCAPES[escape]
        from = stop + 2

        if escape == "u" then
            local high, low = match(text, "^([dD][89aAbB]%x%x)\\u(%x%x%x%x)", from)
            if high then
                decoded = encodeUtf8((tonumber(high, 16) - 0xd800) * 0x400 + (tonumber(low, 16) - 0xdc00) + 0x10000)
                from = from + 10
            else
                local hex = match(text, "^%x%x%x%x", from)
                decoded = hex and encodeUtf8(tonumber(hex, 16))
                from = from + 4
            end
        end

        if not decoded then return nil, stop end
        parts[#parts + 1] = decoded
    end
end

---@param text string Whole JSON document.
---@return jsonReader
function jsonReader.new(text)
    return setmetatable({
        text = text,
        position = 1,
        mode = MODE_VALUE,
        depth = 0,
        containers = {},
        keys = {},
        isArray = {},
        result = nil
    }, jsonReader)
end

---@return number progress Share of the text read so far, in `[0, 1]`.
function jsonReader:getProgress()
    return math.min(1, (self.position - 1) / math.max(1, #self.text))
end

---Reads on until the document ends or the deadline passes.
---@param deadline number `os.clock` value at which to pause.
---@return "done"|"running"|"failed" status
---@return string? err What is wrong with the text when the status is `"failed"`.
function jsonReader:step(deadline)
    local text, position, mode, depth = self.text, self.position, self.mode, self.depth
    local containers, keys, isArray = self.containers, self.keys, self.isArray
    local sinceCheck = 0
    local code

    while true do
        sinceCheck = sinceCheck + 1
        if sinceCheck >= TOKENS_PER_CHECK then
            sinceCheck = 0
            if clock() >= deadline then
                self.position, self.mode, self.depth = position, mode, depth
                return "running"
            end
        end

        position, code = skipBlanks(text, position)

        if mode == MODE_NEXT then
            if depth == 0 then
                if code then return "failed", "trailing garbage at byte " .. position end

                self.position = position
                return "done"
            elseif code == COMMA then
                mode = isArray[depth] and MODE_ELEMENT or MODE_KEY
            elseif code == (isArray[depth] and CLOSE_ARRAY or CLOSE_OBJECT) then
                depth = depth - 1
            else
                return "failed", "expected ',' or a closing bracket at byte " .. position
            end
            position = position + 1
        elseif mode == MODE_KEY then
            if code == CLOSE_OBJECT then
                depth = depth - 1
                mode = MODE_NEXT
            else
                local key
                if code == QUOTE then
                    key, position = readString(text, position)
                end
                if not key then return "failed", "invalid key at byte " .. position end

                position, code = skipBlanks(text, position)
                if code ~= COLON then return "failed", "expected ':' at byte " .. position end

                keys[depth] = key
                mode = MODE_VALUE
            end
            position = position + 1
        elseif mode == MODE_ELEMENT and code == CLOSE_ARRAY then
            depth = depth - 1
            mode = MODE_NEXT
            position = position + 1
        else
            local value = nil
            local opened = code == OPEN_OBJECT or code == OPEN_ARRAY

            if opened then
                value = {}
                position = position + 1
            elseif code == QUOTE then
                value, position = readString(text, position)
                if not value then return "failed", "invalid string at byte " .. position end
            elseif code then
                local stop = find(text, "[ \t\r\n%]},]", position) or #text + 1
                local word = sub(text, position, stop - 1)

                if code == MINUS or (code >= ZERO and code <= NINE) then
                    value = tonumber(word)
                elseif word == "true" then
                    value = true
                elseif word == "false" then
                    value = false
                end

                if value == nil and word ~= "null" then
                    return "failed", "invalid value at byte " .. position
                end
                position = stop
            else
                return "failed", "unexpected end of text"
            end

            if depth == 0 then
                self.result = value
            else
                local key = keys[depth]
                containers[depth][key] = value
                if isArray[depth] then
                    keys[depth] = key + 1
                end
            end

            if opened then
                depth = depth + 1
                containers[depth] = value
                isArray[depth] = code == OPEN_ARRAY
                keys[depth] = 1
                mode = isArray[depth] and MODE_ELEMENT or MODE_KEY
            else
                mode = MODE_NEXT
            end
        end
    end
end

return jsonReader
