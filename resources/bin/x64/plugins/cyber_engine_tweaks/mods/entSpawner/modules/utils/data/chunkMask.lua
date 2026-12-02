---Chunk masks (`Uint64`, one bit per mesh chunk) as decimal strings, the form instance data stores them in.
---LuaJIT has no 64-bit integers, so a mask is held as two exact 32-bit halves.
local chunkMask = {}

local TWO32 = 4294967296

chunkMask.bitCount = 64
---Every bit set, the engine default: all chunks visible.
chunkMask.all = "18446744073709551615"
chunkMask.none = "0"

---@param value any Decimal string or number, an optional `ULL` suffix is accepted
---@return { hi: number, lo: number }? mask Nil if not a valid unsigned 64-bit decimal
function chunkMask.parse(value)
    local text = tostring(value or ""):gsub("ULL$", ""):match("^%s*(%d+)%s*$")
    if not text then return nil end

    local hi, lo = 0, 0
    for i = 1, #text do
        lo = lo * 10 + (text:byte(i) - 48)
        local carry = math.floor(lo / TWO32)
        lo = lo - carry * TWO32
        hi = hi * 10 + carry
        if hi >= TWO32 then return nil end
    end

    return { hi = hi, lo = lo }
end

---@param mask { hi: number, lo: number }
---@return string
function chunkMask.format(mask)
    local hi, lo = mask.hi, mask.lo
    if hi == 0 and lo == 0 then return "0" end

    local digits = {}
    while hi > 0 or lo > 0 do
        local r = hi % 10
        hi = (hi - r) / 10
        local current = r * TWO32 + lo
        local digit = current % 10
        lo = (current - digit) / 10
        table.insert(digits, 1, string.char(48 + digit))
    end

    return table.concat(digits)
end

---@param mask { hi: number, lo: number }
---@param index integer 0-63
---@return boolean
function chunkMask.isSet(mask, index)
    local half = index < 32 and mask.lo or mask.hi
    return math.floor(half / 2 ^ (index % 32)) % 2 == 1
end

---@param mask { hi: number, lo: number }
---@param index integer 0-63
---@param state boolean
---@return { hi: number, lo: number }
function chunkMask.set(mask, index, state)
    local result = { hi = mask.hi, lo = mask.lo }
    if chunkMask.isSet(mask, index) == state then return result end

    local delta = (state and 1 or -1) * 2 ^ (index % 32)
    if index < 32 then
        result.lo = result.lo + delta
    else
        result.hi = result.hi + delta
    end

    return result
end

---@param mask { hi: number, lo: number }
---@return integer[] indices Set bits, ascending
function chunkMask.getIndices(mask)
    local indices = {}
    for i = 0, chunkMask.bitCount - 1 do
        if chunkMask.isSet(mask, i) then
            table.insert(indices, i)
        end
    end

    return indices
end

---Set bits below `count` as ranges, e.g. `0-3, 5`.
---@param mask { hi: number, lo: number }
---@param count integer? Chunks of the mesh, bits above are ignored. Defaults to 64
---@return string
function chunkMask.describe(mask, count)
    count = count or chunkMask.bitCount
    local indices = {}
    for _, index in ipairs(chunkMask.getIndices(mask)) do
        if index < count then table.insert(indices, index) end
    end

    if #indices == count then return "All" end
    if #indices == 0 then return "None (hidden)" end

    local parts = {}
    local first, last = indices[1], indices[1]
    local function flush()
        table.insert(parts, first == last and tostring(first) or (first .. "-" .. last))
    end

    for i = 2, #indices do
        if indices[i] == last + 1 then
            last = indices[i]
        else
            flush()
            first, last = indices[i], indices[i]
        end
    end
    flush()

    return table.concat(parts, ", ")
end

return chunkMask
