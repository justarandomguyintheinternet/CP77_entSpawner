---Reads a Lua data file (`return <literal>`) without executing it: tables, strings, numbers, booleans, nil and comments.
local luaLiteral = {}

local ESCAPES = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v", ["\\"] = "\\", ['"'] = '"', ["'"] = "'", ["\n"] = "\n" }
local KEYWORDS = { ["true"] = true, ["false"] = false }

---@param text string
---@return any? value
---@return string? error
function luaLiteral.parse(text)
    local pos = 1
    local length = #text

    local function fail(message)
        local line = select(2, text:sub(1, pos):gsub("\n", "")) + 1
        error(string.format("line %d: %s", line, message), 0)
    end

    local function skip()
        while true do
            pos = pos + #text:match("^%s*", pos)
            if text:sub(pos, pos + 1) ~= "--" then return end

            local level = text:match("^%-%-%[(=*)%[", pos)
            if level then
                local close = "]" .. level .. "]"
                local stop = text:find(close, pos, true)
                if not stop then fail("unfinished comment") end
                pos = stop + #close
            else
                local stop = text:find("\n", pos, true)
                pos = stop and stop + 1 or length + 1
            end
        end
    end

    local function readQuoted(quote)
        local parts = {}
        pos = pos + 1
        while true do
            local char = text:sub(pos, pos)
            if char == "" or char == "\n" then fail("unfinished string") end
            if char == quote then
                pos = pos + 1
                return table.concat(parts)
            end
            if char == "\\" then
                local nextChar = text:sub(pos + 1, pos + 1)
                local digits = text:match("^%d%d?%d?", pos + 1)
                if digits then
                    parts[#parts + 1] = string.char(tonumber(digits) % 256)
                    pos = pos + 1 + #digits
                elseif ESCAPES[nextChar] then
                    parts[#parts + 1] = ESCAPES[nextChar]
                    pos = pos + 2
                else
                    fail("invalid escape \\" .. nextChar)
                end
            else
                parts[#parts + 1] = char
                pos = pos + 1
            end
        end
    end

    local function readLongString()
        local level = text:match("^%[(=*)%[", pos)
        local close = "]" .. level .. "]"
        local start = pos + #level + 2
        local stop = text:find(close, start, true)
        if not stop then fail("unfinished long string") end
        pos = stop + #close
        return (text:sub(start, stop - 1):gsub("^\r?\n", ""))
    end

    local readValue

    local function readTable()
        local result = {}
        local index = 0
        pos = pos + 1

        while true do
            skip()
            local char = text:sub(pos, pos)
            if char == "}" then
                pos = pos + 1
                return result
            end

            local key
            if char == "[" and not text:match("^%[=*%[", pos) then
                pos = pos + 1
                skip()
                key = readValue()
                skip()
                if text:sub(pos, pos) ~= "]" then fail("expected ']'") end
                pos = pos + 1
                skip()
                if text:sub(pos, pos) ~= "=" then fail("expected '='") end
                pos = pos + 1
            else
                local name = text:match("^[%a_][%w_]*", pos)
                if name and KEYWORDS[name] == nil and name ~= "nil" then
                    local after = pos + #name
                    after = after + #text:match("^%s*", after)
                    if text:sub(after, after) == "=" and text:sub(after + 1, after + 1) ~= "=" then
                        key = name
                        pos = after + 1
                    end
                end
            end

            skip()
            local value = readValue()
            if key == nil then
                index = index + 1
                key = index
            end
            if key ~= nil then result[key] = value end

            skip()
            char = text:sub(pos, pos)
            if char == "," or char == ";" then
                pos = pos + 1
            elseif char ~= "}" then
                fail("expected ',' or '}'")
            end
        end
    end

    readValue = function()
        skip()
        local char = text:sub(pos, pos)

        if char == "{" then return readTable() end
        if char == '"' or char == "'" then return readQuoted(char) end
        if text:match("^%[=*%[", pos) then return readLongString() end

        local number = text:match("^%-?0[xX]%x+", pos) or text:match("^%-?%d+%.?%d*[eE][%+%-]?%d+", pos) or text:match("^%-?%d*%.?%d+", pos)
        if number then
            pos = pos + #number
            return tonumber(number)
        end

        local word = text:match("^[%a_][%w_]*", pos)
        if word == "nil" then
            pos = pos + 3
            return nil
        end
        if word and KEYWORDS[word] ~= nil then
            pos = pos + #word
            return KEYWORDS[word]
        end

        fail("unexpected " .. (char == "" and "end of file" or "'" .. char .. "'"))
    end

    local ok, result = pcall(function ()
        skip()
        if text:sub(pos, pos + 5) ~= "return" or text:sub(pos + 6, pos + 6):match("[%w_]") then
            fail("expected 'return'")
        end
        pos = pos + 6
        local value = readValue()
        skip()
        if text:sub(pos, pos) == ";" then
            pos = pos + 1
            skip()
        end
        if pos <= length then fail("unexpected trailing content") end
        return value
    end)

    if not ok then return nil, tostring(result) end
    return result, nil
end

return luaLiteral
