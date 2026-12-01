--- lvim-hex.numeric: bytes as numbers and back, in plain Lua arithmetic. No `ffi` on purpose: its cdata in the JIT'd hot paths of a
--- redraw that runs on every cursor move crashed LuaJIT (an assert in lj_api); doubles are exact up to 2^53, so wider integers are
--- made of two 32-bit halves and written as decimal text by hand.
---@module "lvim-hex.numeric"

local M = {}

local P32, P16 = 4294967296, 65536

--- The unsigned number of `n` (<= 4) bytes of `s` (little endian, or big).
---@param s string
---@param big boolean
---@return number
function M.uint(s, big)
    local v = 0
    if big then
        for i = 1, #s do
            v = v * 256 + s:byte(i)
        end
    else
        for i = #s, 1, -1 do
            v = v * 256 + s:byte(i)
        end
    end
    return v
end

--- The two 32-bit halves `hi, lo` of 8 bytes.
---@param s string
---@param big boolean
---@return number hi, number lo
function M.halves(s, big)
    if big then
        return M.uint(s:sub(1, 4), true), M.uint(s:sub(5, 8), true)
    end
    return M.uint(s:sub(5, 8), false), M.uint(s:sub(1, 4), false)
end

--- `hi * 2^32 + lo` as decimal text (exact).
---@param hi number
---@param lo number
---@return string
function M.u64_text(hi, lo)
    if hi < 2 ^ 21 then
        return ("%d"):format(hi * P32 + lo) -- below 2^53: a double holds it
    end
    -- limbs of 10^7, least first: start at hi, times 2^16 twice, plus lo
    local limbs = {}
    local rest = hi
    while rest > 0 do
        limbs[#limbs + 1] = rest % 1e7
        rest = math.floor(rest / 1e7)
    end
    local function mul(m)
        local carry = 0
        for i = 1, #limbs do
            local v = limbs[i] * m + carry
            limbs[i] = v % 1e7
            carry = math.floor(v / 1e7)
        end
        while carry > 0 do
            limbs[#limbs + 1] = carry % 1e7
            carry = math.floor(carry / 1e7)
        end
    end
    local function add(a)
        local i = 1
        while a > 0 do
            local v = (limbs[i] or 0) + a
            limbs[i] = v % 1e7
            a = math.floor(v / 1e7)
            i = i + 1
        end
    end
    mul(P16)
    mul(P16)
    add(lo)
    local out = { ("%d"):format(limbs[#limbs]) }
    for i = #limbs - 1, 1, -1 do
        out[#out + 1] = ("%07d"):format(limbs[i])
    end
    return table.concat(out)
end

--- The signed 64-bit value of the halves, as decimal text.
---@param hi number
---@param lo number
---@return string
function M.i64_text(hi, lo)
    if hi < 2 ^ 31 then
        return M.u64_text(hi, lo)
    end
    -- two's complement: the magnitude is 2^64 - value = (not value) + 1
    local nlo, nhi = P32 - 1 - lo + 1, P32 - 1 - hi
    if nlo >= P32 then
        nlo, nhi = 0, nhi + 1
    end
    return "-" .. M.u64_text(nhi, nlo)
end

--- The signed value of an unsigned one of `bits` bits.
---@param v number
---@param bits integer
---@return number
function M.signed(v, bits)
    local top = 2 ^ bits
    return v >= top / 2 and v - top or v
end

--- IEEE 754 single from 4 bytes.
---@param s string
---@param big boolean
---@return number
function M.float32(s, big)
    local bits = M.uint(s, big)
    local sign = bits >= 2 ^ 31 and -1 or 1
    local exp = math.floor(bits / 2 ^ 23) % 256
    local mant = bits % 2 ^ 23
    if exp == 255 then
        return mant == 0 and sign * math.huge or 0 / 0
    elseif exp == 0 then
        return sign * mant * 2 ^ -149
    end
    return sign * (1 + mant / 2 ^ 23) * 2 ^ (exp - 127)
end

--- IEEE 754 double from 8 bytes.
---@param s string
---@param big boolean
---@return number
function M.float64(s, big)
    local hi, lo = M.halves(s, big)
    local sign = hi >= 2 ^ 31 and -1 or 1
    local exp = math.floor(hi / 2 ^ 20) % 2048
    local mant = (hi % 2 ^ 20) * P32 + lo
    if exp == 2047 then
        return mant == 0 and sign * math.huge or 0 / 0
    elseif exp == 0 then
        return sign * mant * 2 ^ -1074
    end
    return sign * (1 + mant / 2 ^ 52) * 2 ^ (exp - 1023)
end

--- `n` as `size` bytes of an integer (negative: two's complement), little endian first, then reversed for big.
---@param n number
---@param size integer
---@param big boolean
---@return string
function M.pack_int(n, size, big)
    n = math.floor(n)
    local mod = 2 ^ (size * 8)
    n = n % mod -- Lua's % takes the sign of the divisor: -2 % 256 = 254
    local bytes = {}
    for i = 1, size do
        bytes[i] = string.char(n % 256)
        n = math.floor(n / 256)
    end
    local s = table.concat(bytes)
    return big and s:reverse() or s
end

--- `x` as an IEEE 754 single (size 4) or double (size 8).
---@param x number
---@param size integer
---@param big boolean
---@return string
function M.pack_float(x, size, big)
    local sign = (x < 0 or 1 / x < 0) and 1 or 0
    x = math.abs(x)
    local mbits, ebits, bias = size == 4 and 23 or 52, size == 4 and 8 or 11, size == 4 and 127 or 1023
    local exp, mant
    if x ~= x then
        exp, mant = 2 ^ ebits - 1, 2 ^ (mbits - 1)
    elseif x == math.huge then
        exp, mant = 2 ^ ebits - 1, 0
    elseif x == 0 then
        exp, mant = 0, 0
    else
        local m, e = math.frexp(x) -- x = m * 2^e, m in [0.5, 1)
        exp = e - 1 + bias
        if exp <= 0 then -- subnormal
            mant = math.floor(x / 2 ^ (1 - bias - mbits) + 0.5)
            exp = 0
        else
            mant = math.floor((m * 2 - 1) * 2 ^ mbits + 0.5)
            if mant >= 2 ^ mbits then
                mant, exp = 0, exp + 1
            end
        end
    end
    local hi_bits = sign * 2 ^ (ebits + mbits - (size == 8 and 32 or 0)) -- sign in the top word
    local s
    if size == 4 then
        s = M.pack_int(sign * 2 ^ 31 + exp * 2 ^ 23 + mant, 4, false)
    else
        local hi = sign * 2 ^ 31 + exp * 2 ^ 20 + math.floor(mant / P32)
        s = M.pack_int(mant % P32, 4, false) .. M.pack_int(hi, 4, false)
    end
    local _ = hi_bits
    return big and s:reverse() or s
end

return M
