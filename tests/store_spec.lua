-- lvim-hex.store: the piece table against a plain string, under random edits, undo / redo and a save round trip.

local store = require("lvim-hex.store")

describe("lvim-hex.store")

it("reads, inserts, deletes and overwrites like a string", function()
    local s = store.from_string("0123456789")
    eq(10, s:len())
    s:insert(3, "AB")
    eq("012AB3456789", s:read(0, 100))
    s:delete(1, 3)
    eq("0B3456789", s:read(0, 100))
    s:replace(2, "xyz")
    eq("0Bxyz6789", s:read(0, 100))
    s:replace(8, "QRS") -- runs past the end
    eq("0Bxyz678QRS", s:read(0, 100))
    eq("yz6", s:read(3, 3))
    eq(nil, s:byte(99))
end)

it("undoes and redoes, a group as one step", function()
    local s = store.from_string("abcdef")
    s:group(function()
        s:delete(0, 2)
        s:insert(0, "XYZ")
    end)
    eq("XYZcdef", s:read(0, 99))
    s:insert(0, "-")
    assert(s:undo_step())
    eq("XYZcdef", s:read(0, 99))
    assert(s:undo_step())
    eq("abcdef", s:read(0, 99))
    assert(not s:undo_step())
    assert(s:redo_step())
    eq("XYZcdef", s:read(0, 99))
    eq(true, s:dirty())
end)

it("agrees with a string model under random edits and undo", function()
    math.randomseed(11)
    local model = {}
    local s = store.from_string(string.rep("0123456789abcdef", 8))
    local cur = string.rep("0123456789abcdef", 8)
    local hist = { cur }
    for _ = 1, 400 do
        local op = math.random(1, 5)
        local len = #cur
        local did = true
        if op == 1 then
            local off, b = math.random(0, len), string.rep(string.char(math.random(65, 90)), math.random(1, 5))
            s:insert(off, b)
            cur = cur:sub(1, off) .. b .. cur:sub(off + 1)
        elseif op == 2 and len > 0 then
            local off, n = math.random(0, len - 1), math.random(1, 6)
            s:delete(off, n)
            cur = cur:sub(1, off) .. cur:sub(off + n + 1)
        elseif op == 3 then
            local off, b = math.random(0, len), string.rep("#", math.random(1, 4))
            s:replace(off, b)
            cur = cur:sub(1, off) .. b .. cur:sub(off + #b + 1)
        elseif op == 4 and #hist > 1 then
            assert(s:undo_step())
            hist[#hist] = nil
            cur = hist[#hist]
            did = false
        else
            did = false
        end
        if did then
            hist[#hist + 1] = cur
        end
        eq(#cur, s:len())
        if math.random() < 0.2 then
            eq(cur, s:read(0, #cur))
        end
        local off, n = math.random(0, #cur), math.random(0, 20)
        eq(cur:sub(off + 1, off + n), s:read(off, n))
    end
    eq(cur, s:read(0, #cur))
end)

it("saves through a temp file and keeps working on the saved file", function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local path = dir .. "/f.bin"
    local fh = io.open(path, "wb")
    fh:write(string.rep("\0\1\2\3", 50000)) -- 200 KB: more than a cached block
    fh:close()
    local s = assert(store.open(path))
    eq(200000, s:len())
    s:replace(100000, "HELLO")
    s:delete(0, 4)
    s:insert(s:len(), "END")
    eq(true, s:dirty())
    assert(s:save())
    eq(false, s:dirty())
    local back = io.open(path, "rb"):read("*a")
    eq(s:len(), #back)
    eq("HELLO", back:sub(100000 - 4 + 1, 100000 - 4 + 5))
    eq("END", back:sub(-3))
    s:insert(0, "Z")
    eq("Z", s:read(0, 1))
    assert(s:save())
    eq("Z", io.open(path, "rb"):read(1))
    s:close()
    vim.fn.delete(dir, "rf")
end)

it("tells which bytes were typed", function()
    local s = store.from_string("0123456789")
    s:replace(2, "ab")
    s:insert(8, "Z")
    local c = s:changed(0, 20)
    eq(2, #c)
    eq(2, c[1][1])
    eq(4, c[1][2])
end)
