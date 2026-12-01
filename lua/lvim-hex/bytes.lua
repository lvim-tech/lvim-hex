--- lvim-hex.bytes: what the editor knows of bytes — the parsing of what is typed (hex text, strings, numbers), the formats a range of
--- bytes is yanked in, and the search for a pattern (with `??` wildcards) in a store.
---@module "lvim-hex.bytes"

local M = {}

local numeric = require("lvim-hex.numeric")

---@param s string
---@return string
function M.hex(s, upper, sep)
    local fmt = upper and "%02X" or "%02x"
    local out = {}
    for i = 1, #s do
        out[i] = fmt:format(s:byte(i))
    end
    return table.concat(out, sep or " ")
end

--- A number as bytes (`size` 1, 2, 4, 8; integers, or `f` for a float / double of 4 / 8 bytes).
---@param n number|string
---@param size integer
---@param big boolean
---@param float boolean?
---@return string?
function M.pack(n, size, big, float)
    if float then
        if size ~= 4 and size ~= 8 then
            return nil
        end
        return numeric.pack_float(tonumber(n), size, big)
    end
    return numeric.pack_int(tonumber(n), size, big)
end

--- The bytes a typed pattern stands for: tokens `{ byte | false }` (false: any byte). Forms: hex (`7f 45 ?? 46`, `7f454c46`), a string
--- in quotes (`"ELF"`), a number with its type (`u16:513`, `i32:-2`, `f32:1.5`, `0x` and decimal; `be:`/`le:` before it fixes the order).
---@param text string
---@param default "hex"|"text"
---@param big boolean the default order of the numbers
---@return (integer|false)[]? tokens, string? err
function M.parse(text, default, big)
    text = vim.trim(text)
    if text == "" then
        return nil, "empty pattern"
    end
    local tokens = {}
    local function push(str)
        for i = 1, #str do
            tokens[#tokens + 1] = str:byte(i)
        end
    end
    local quoted = text:match('^"(.*)"$') or text:match('^"(.+)$') -- (the closing quote may be left off)
    if quoted then
        push(quoted:gsub("\\x(%x%x)", function(h)
            return string.char(tonumber(h, 16))
        end):gsub("\\n", "\n"):gsub("\\t", "\t"):gsub("\\0", "\0"):gsub("\\\\", "\\"))
        return tokens
    end
    local order
    local rest = text
    local o, r = rest:match("^([bl]e):%s*(.*)$")
    if o then
        order, rest = o == "be", r
    end
    local ty, num = rest:match("^([uif]%d+):%s*(.+)$")
    if ty then
        local kind, bits = ty:sub(1, 1), tonumber(ty:sub(2))
        local size = bits and bits / 8
        local value = tonumber(num)
        if not value or not size or (kind == "f" and size ~= 4 and size ~= 8) or (kind ~= "f" and not ({ [1] = 1, [2] = 1, [4] = 1, [8] = 1 })[size]) then
            return nil, "bad number: " .. text
        end
        local packed = M.pack(value, size, order == nil and big or order, kind == "f")
        if not packed then
            return nil, "bad number: " .. text
        end
        push(packed)
        return tokens
    end
    local hexform = rest:gsub("%s+", "")
    if hexform:match("^[%x%?]+$") and #hexform % 2 == 0 and (default == "hex" or hexform:match("^%x+$") and rest:find("%s")) then
        for pair in hexform:gmatch("..") do
            tokens[#tokens + 1] = pair:find("?", 1, true) and false or tonumber(pair, 16)
        end
        return tokens
    end
    if default == "text" then
        push(rest)
        return tokens
    end
    return nil, "not hex: " .. text
end

--- The bytes in hex text (`7f 45 4c`, `0x7f,0x45`, `\x7f\x45`): what is pasted into the editor from a terminal or a source file.
---@param text string
---@return string? bytes
function M.from_hex_text(text)
    local cleaned = text:gsub("0[xX]", " "):gsub("\\x", " "):gsub("[,;:%s]+", " ")
    local out = {}
    for tok in cleaned:gmatch("%S+") do
        if not tok:match("^%x+$") then
            return nil
        end
        if #tok % 2 == 1 then
            tok = "0" .. tok
        end
        for pair in tok:gmatch("..") do
            out[#out + 1] = string.char(tonumber(pair, 16))
        end
    end
    return #out > 0 and table.concat(out) or nil
end

---@param bytes string
---@param how "hex"|"ascii"|"c"|"base64"|"bin"|"escaped"
---@param upper boolean?
---@return string
function M.format(bytes, how, upper)
    if how == "ascii" then
        return (bytes:gsub("[^\32-\126]", "."))
    elseif how == "c" then
        local out, line = {}, {}
        for i = 1, #bytes do
            line[#line + 1] = ("0x%02x"):format(bytes:byte(i))
            if #line == 12 or i == #bytes then
                out[#out + 1] = "    " .. table.concat(line, ", ") .. ","
                line = {}
            end
        end
        return ("unsigned char data[%d] = {\n%s\n};"):format(#bytes, table.concat(out, "\n"))
    elseif how == "base64" then
        return vim.base64 and vim.base64.encode(bytes) or ""
    elseif how == "bin" then
        local out = {}
        for i = 1, #bytes do
            local b, bits = bytes:byte(i), {}
            for k = 7, 0, -1 do
                bits[#bits + 1] = bit.band(bit.rshift(b, k), 1)
            end
            out[#out + 1] = table.concat(bits)
        end
        return table.concat(out, " ")
    elseif how == "escaped" then
        return (bytes:gsub(".", function(c)
            return ("\\x%02x"):format(c:byte())
        end))
    end
    return M.hex(bytes, upper)
end

---@param tokens (integer|false)[]
---@return string? literal  the longest run of fixed bytes (the anchor of the search)
---@return integer anchor_at  its 0-based position in the pattern
local function anchor(tokens)
    local best, best_at, run, run_at = "", 0, {}, 0
    local function flush()
        if #run > #best then
            best, best_at = string.char(unpack(run)), run_at
        end
        run = {}
    end
    for i, t in ipairs(tokens) do
        if t == false then
            flush()
        else
            if #run == 0 then
                run_at = i - 1
            end
            run[#run + 1] = t
        end
    end
    flush()
    return best ~= "" and best or nil, best_at
end

---@param chunk string
---@param at integer  1-based position in the chunk
---@param tokens (integer|false)[]
---@return boolean
local function matches(chunk, at, tokens)
    for i, t in ipairs(tokens) do
        if t ~= false and chunk:byte(at + i - 1) ~= t then
            return false
        end
    end
    return true
end

local CHUNK = 4 * 1024 * 1024

--- The first match at or after `from` (`dir` 1), or the last that starts before `from` (`dir` -1), as a 0-based offset; wraps round once.
---@param store LvimHexStore
---@param tokens (integer|false)[]
---@param from integer
---@param dir 1|-1
---@return integer? off, boolean? wrapped
function M.find(store, tokens, from, dir)
    local n, total = #tokens, store:len()
    if n == 0 or total < n then
        return nil
    end
    local lit, lit_at = anchor(tokens)
    local function scan(a, b, backward) -- matches that START in [a, b)
        local best
        local pos = a
        while pos < b do
            local want = math.min(CHUNK, b - pos)
            local chunk = store:read(pos, want + n - 1)
            local init = 1
            while true do
                local f
                if lit then
                    f = chunk:find(lit, init + lit_at, true)
                    f = f and f - lit_at
                else
                    f = init <= #chunk - n + 1 and init or nil
                end
                if not f or f > want or f + n - 1 > #chunk then
                    break
                end
                if f >= init and matches(chunk, f, tokens) then
                    local hit = pos + f - 1
                    if not backward then
                        return hit
                    end
                    best = hit
                end
                init = f + 1
            end
            pos = pos + want
        end
        return best
    end
    if dir == 1 then
        local hit = scan(math.min(from, total), total, false)
        if hit then
            return hit, false
        end
        hit = scan(0, math.min(from + n - 1, total), false)
        return hit, hit ~= nil or nil
    end
    local hit = scan(0, math.min(from, total), true)
    if hit then
        return hit, false
    end
    hit = scan(math.min(from, total), total, true)
    return hit, hit ~= nil or nil
end

--- Every match that starts in `[a, b)` (the search hits to colour in the window), as 0-based offsets.
---@param store LvimHexStore
---@param tokens (integer|false)[]
---@param a integer
---@param b integer
---@return integer[]
function M.within(store, tokens, a, b)
    local out, n = {}, #tokens
    local chunk = store:read(a, b - a + n - 1)
    for i = 1, #chunk - n + 1 do
        if matches(chunk, i, tokens) then
            out[#out + 1] = a + i - 1
        end
    end
    return out
end

return M
