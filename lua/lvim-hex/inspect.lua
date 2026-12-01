--- lvim-hex.inspect: the value under the cursor in every common type.
---@module "lvim-hex.inspect"

local M = {}

local numeric = require("lvim-hex.numeric")

--- The UTF-8 character the bytes start with (only a multi-byte one: a lone ASCII byte is the `char` row's business) and its code
--- point. Decoded by hand: a string with a NUL in it must never reach a Vim function (it would arrive as a Blob).
---@param s string
---@return string? ch, integer? code
local function utf8_char(s)
    local b = s:byte(1)
    if not b or b < 0xC2 or b > 0xF4 then
        return nil
    end
    local n = b >= 0xF0 and 4 or (b >= 0xE0 and 3 or 2)
    if #s < n then
        return nil
    end
    local code = b - (n == 2 and 0xC0 or (n == 3 and 0xE0 or 0xF0))
    for i = 2, n do
        local c = s:byte(i)
        if c < 0x80 or c > 0xBF then
            return nil
        end
        code = code * 64 + (c - 0x80)
    end
    if (n == 3 and code < 0x800) or (n == 4 and (code < 0x10000 or code > 0x10FFFF)) or (code >= 0xD800 and code <= 0xDFFF) then
        return nil
    end
    return s:sub(1, n), code
end

--- The lines of the inspector for the bytes at the cursor (`s`: up to 8 of them).
---@param s string
---@param big boolean
---@return string[][] rows  `{ label, value }`
function M.rows(s, big)
    local rows = {}
    local function add(label, value)
        rows[#rows + 1] = { label, value }
    end
    if s == "" then
        add("", "(no byte here)")
        return rows
    end
    local b = s:byte(1)
    add("hex", ("0x%02X"):format(b))
    add("bin", (function()
        local bits = {}
        for k = 7, 0, -1 do
            bits[#bits + 1] = bit.band(bit.rshift(b, k), 1)
        end
        return table.concat(bits)
    end)())
    add("oct", ("0%o"):format(b))
    add("u8", tostring(b))
    add("i8", tostring(b >= 128 and b - 256 or b))
    local ch = (b >= 32 and b < 127) and string.char(b) or nil
    add("char", ch and ("'%s'"):format(ch) or ("<%s>"):format(b < 32 and ({ [0] = "NUL", [9] = "TAB", [10] = "LF", [13] = "CR", [27] = "ESC" })[b] or "—"))
    local u, code = utf8_char(s)
    if u then
        add("utf-8", ("%s  U+%04X"):format(u, code))
    end
    local order = big and "big" or "little"
    local function ints(size, name)
        if #s >= size then
            local part = s:sub(1, size)
            if size <= 4 then
                local v = numeric.uint(part, big)
                add("u" .. name, ("%d"):format(v))
                add("i" .. name, ("%d"):format(numeric.signed(v, size * 8)))
            else
                local hi, lo = numeric.halves(part, big)
                add("u" .. name, numeric.u64_text(hi, lo))
                add("i" .. name, numeric.i64_text(hi, lo))
            end
        end
    end
    ints(2, "16")
    ints(4, "32")
    ints(8, "64")
    if #s >= 4 then
        add("f32", ("%.9g"):format(numeric.float32(s:sub(1, 4), big)))
    end
    if #s >= 8 then
        add("f64", ("%.17g"):format(numeric.float64(s:sub(1, 8), big)))
    end
    if #s >= 4 then
        local t = numeric.uint(s:sub(1, 4), big)
        if t > 315532800 and t < 4102444800 then
            add("time32", os.date("!%Y-%m-%d %H:%M:%S", t) .. " UTC")
        end
    end
    if #s >= 8 then
        local hi, lo = numeric.halves(s:sub(1, 8), big)
        local t = hi < 2 ^ 21 and hi * 4294967296 + lo or nil
        if t and t > 315532800 and t < 4102444800 then
            add("time64", os.date("!%Y-%m-%d %H:%M:%S", t) .. " UTC")
        end
    end
    add("order", order .. " endian")
    if #s >= 3 then
        add("rgb", ("#%02x%02x%02x"):format(s:byte(1), s:byte(2), s:byte(3)))
    end
    return rows
end

return M
