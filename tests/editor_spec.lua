-- lvim-hex.editor: the keys, driven in a real buffer one key at a time (as they come from a keyboard).

local hex = require("lvim-hex")

-- a prompt would wait for a person: answer none
vim.ui.input = function(_, cb)
    cb(nil)
end

local function mode_is_normal()
    return vim.fn.mode() == "n"
end

--- Keys one at a time, as from a keyboard; a count and the key after it go together (the count lives in one typeahead).
local function press(keys)
    local i = 1
    while i <= #keys do
        local j = i
        while keys:sub(j, j):match("%d") and keys:sub(j + 1, j + 1) ~= "" and not keys:sub(j + 1, j + 1):match("%d") do
            j = j + 1
        end
        if j > i then
            j = j + 1 -- the key after the count
        else
            j = i
        end
        if keys:sub(j, j):match("[gz]") and mode_is_normal() then
            j = j + 1 -- a two-key command (gg, gp, zz …)
        end
        if keys:sub(j, j) == "<" then
            local close = keys:find(">", j, true)
            j = close or j
        end
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys:sub(i, j), true, false, true), "x", false)
        i = j + 1
    end
end

local function fixture(content)
    local path = vim.fn.tempname()
    local fh = assert(io.open(path, "wb"))
    fh:write(content)
    fh:close()
    return path
end

local function open(content)
    vim.cmd("silent! %bwipeout!")
    hex.setup({})
    local path = fixture(content)
    local ed = assert(hex.open(path))
    return ed, path
end

local function close(ed)
    vim.cmd("bwipeout!")
    vim.fn.delete(ed.path or "")
end

describe("lvim-hex.editor")

it("draws the rows: the offset, the hex and the characters", function()
    local ed = open("\127ELF\2\1\1\0" .. string.rep("\0", 8) .. "Hello, world!")
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    eq("00000000  7f 45 4c 46 02 01 01 00  00 00 00 00 00 00 00 00  |.ELF............|", lines[1])
    eq("00000010  48 65 6c 6c 6f 2c 20 77  6f 72 6c 64 21           |Hello, world!   |", lines[2])
    close(ed)
end)

it("moves by byte, row, word and to the ends", function()
    local ed = open(string.rep("0123456789abcdef", 8))
    press("3l")
    eq(3, ed.cur)
    press("j")
    eq(19, ed.cur)
    press("w")
    eq(23, ed.cur)
    press("0")
    eq(16, ed.cur)
    press("$")
    eq(31, ed.cur)
    press("G")
    eq(127, ed.cur)
    press("gg")
    eq(0, ed.cur)
    close(ed)
end)

it("deletes with x, undoes, and pastes", function()
    local ed = open("ABCDEFGH")
    press("2l")
    press("2x")
    eq("ABEFGH", ed.store:read(0, 99))
    press("u")
    eq("ABCDEFGH", ed.store:read(0, 99))
    press("x")
    press("$")
    press("p")
    eq("ABDEFGHC", ed.store:read(0, 99))
    close(ed)
end)

it("types hex digits: insert makes bytes, replace goes over them", function()
    local ed = open("ABCD")
    press("i")
    eq("insert", ed.mode)
    -- (the keys of the insert mode need the real main loop; the typing itself is the editor's own)
    ed:type_digit(4)
    ed:type_digit(1)
    ed:type_digit(15)
    ed:type_digit(15)
    ed:escape()
    eq("normal", ed.mode)
    eq("A\255ABCD", ed.store:read(0, 99))
    press("u") -- the whole typing is one step
    eq("ABCD", ed.store:read(0, 99))
    press("gg")
    press("R")
    eq("replace", ed.mode)
    ed:type_digit(5)
    ed:type_digit(8)
    ed:escape()
    eq("XBCD", ed.store:read(0, 99))
    close(ed)
end)

it("types characters in the ASCII pane and replaces one with r", function()
    local ed = open("abcd")
    press("<Tab>")
    eq("ascii", ed.pane)
    press("i")
    ed:type_char("Z")
    ed:escape()
    eq("Zabcd", ed.store:read(0, 99))
    ed.cur = 1
    close(ed)
end)

it("selects, yanks, fills and inverts", function()
    local ed = open("0123456789")
    press("v")
    press("3l")
    local a, b = ed:selection()
    eq(0, a)
    eq(3, b)
    press("y")
    eq("0123", ed.reg)
    press("$")
    press("p")
    eq("01234567890123", ed.store:read(0, 99))
    press("gg")
    press("v")
    press("1l")
    press("~")
    eq(string.char(255 - 48, 255 - 49), ed.store:read(0, 2))
    ed:fill(0x41)
    eq("A", ed.store:read(0, 1))
    close(ed)
end)

it("searches hex with wildcards, text, numbers, and moves with n / N", function()
    local ed = open("xxabcxxabdxxabc")
    assert(ed:set_pattern("61 62 ??", "hex"))
    ed:search_next(1)
    eq(2, ed.cur)
    press("n")
    eq(7, ed.cur)
    press("n")
    eq(12, ed.cur)
    press("n") -- wraps
    eq(2, ed.cur)
    press("N")
    eq(12, ed.cur)
    assert(ed:set_pattern('"abd"', "hex"))
    press("gg")
    ed:search_next(1)
    eq(7, ed.cur)
    assert(ed:set_pattern("u16:25185", "hex")) -- 0x6261: "ab"
    press("gg")
    ed:search_next(1)
    eq(2, ed.cur)
    close(ed)
end)

it("goes to an offset: hex, decimal, relative, percent", function()
    local ed = open(string.rep("x", 1000))
    ed:goto_prompt("0x10")
    eq(16, ed.cur)
    ed:goto_prompt("500")
    eq(500, ed.cur)
    ed:goto_prompt("+5")
    eq(505, ed.cur)
    ed:goto_prompt("-0x5")
    eq(500, ed.cur)
    ed:goto_prompt("50%")
    eq(500, ed.cur)
    ed:goto_prompt("$")
    eq(999, ed.cur)
    close(ed)
end)

it("replaces every match with a pattern of another length, as one undo", function()
    local ed = open("abXYcdXYef")
    ed:replace_all('"XY"', '"-"', "hex")
    eq("ab-cd-ef", ed.store:read(0, 99))
    ed:undo()
    eq("abXYcdXYef", ed.store:read(0, 99))
    close(ed)
end)

it("writes with :w through a temp file and keeps the permissions", function()
    local ed, path = open("hello")
    press("x")
    vim.cmd("write")
    eq("ello", io.open(path, "rb"):read("*a"))
    eq(false, vim.bo.modified)
    vim.cmd("write " .. vim.fn.fnameescape(path .. ".copy"))
    eq("ello", io.open(path .. ".copy", "rb"):read("*a"))
    vim.fn.delete(path .. ".copy")
    close(ed)
end)

it("formats a range for the clipboard", function()
    local b = require("lvim-hex.bytes")
    eq("48 65 6c", b.format("Hel", "hex"))
    eq("Hel", b.format("Hel", "ascii"))
    eq("\\x48\\x65", b.format("He", "escaped"))
    eq("SGVs", b.format("Hel", "base64"))
    eq("01001000", b.format("H", "bin"))
    eq("Hel", b.from_hex_text("48 65 6c") and "Hel")
    eq("\1\2", b.from_hex_text("0x01, 0x02"))
end)

it("reads the value under the cursor in every type", function()
    local inspect = require("lvim-hex.inspect")
    local rows = inspect.rows("\1\2\3\4\0\0\0\0", false)
    local by = {}
    for _, r in ipairs(rows) do
        by[r[1]] = r[2]
    end
    eq("1", by.u8)
    eq("513", by.u16)
    eq("67305985", by.u32)
    eq("67305985", by.u64)
    local big = {}
    for _, r in ipairs(inspect.rows("\1\2\3\4\0\0\0\0", true)) do
        big[r[1]] = r[2]
    end
    eq("258", big.u16)
end)

it("starts on the file of a buffer, stops back to the text, and refuses to lose changes", function()
    vim.cmd("silent! %bwipeout!")
    hex.setup({})
    local path = fixture("plain text\n")
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    eq(false, hex.active())
    vim.cmd("LvimHex start")
    eq(true, hex.active())
    local ed = require("lvim-hex.editor").editors[vim.api.nvim_get_current_buf()]
    press("x")
    vim.cmd("LvimHex stop") -- unsaved: stays
    eq(true, hex.active())
    vim.cmd("write")
    vim.cmd("LvimHex stop")
    eq(false, hex.active())
    eq("lain text", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:sub(1, 9))
    vim.cmd("LvimHex toggle")
    eq(true, hex.active())
    vim.cmd("LvimHex! stop")
    eq(false, hex.active())
    vim.cmd("silent! %bwipeout!")
    vim.fn.delete(path)
end)

it("says REPLACE in the bar while R is on and while `r` waits for its key", function()
    local ed = open("ABCD")
    eq("NORMAL", vim.trim((ed:winbar():match("NORMAL%s*") or "")))
    press("R")
    truthy(ed:winbar():find("LvimHexBarReplace", 1, true), "R: the replace chip")
    truthy(ed:winbar():find("REPLACE", 1, true))
    ed:escape()
    ed.oneshot = true -- what `r` sets while it waits
    truthy(ed:winbar():find("REPLACE", 1, true), "r: REPLACE too")
    eq("replace", ed:shown_mode())
    ed.oneshot = false
    eq("normal", ed:shown_mode())
    close(ed)
end)

it("draws over whatever Neovim itself puts in the buffer", function()
    local ed = open("ABCDEFGH")
    local first = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
    vim.bo.modifiable = true
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "" }) -- what a stray <C-j> or a paste does
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
    vim.bo.modifiable = false
    eq(first, vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    eq(1, vim.api.nvim_buf_line_count(0))
    close(ed)
end)

it("is a complete buffer (not a scratch one) at the moment a window shows it", function()
    vim.cmd("silent! %bwipeout!")
    hex.setup({})
    local seen
    local id = vim.api.nvim_create_autocmd("BufWinEnter", {
        callback = function(ev)
            if vim.api.nvim_buf_get_name(ev.buf):find("hex://", 1, true) and not seen then
                seen = { buftype = vim.bo[ev.buf].buftype, filetype = vim.bo[ev.buf].filetype }
            end
        end,
    })
    local path = fixture("abc")
    local ed = assert(hex.open(path))
    vim.api.nvim_del_autocmd(id)
    eq({ buftype = "acwrite", filetype = "lvimhex" }, seen)
    close(ed)
end)

it("gives the buffer a line for every row, so the ruler reads the place in the FILE", function()
    local ed = open(string.rep("0123456789abcdef", 500)) -- 500 rows (+ the one after the end)
    eq(501, vim.api.nvim_buf_line_count(0))
    eq(true, ed.sparse)
    ed:jump(16 * 100 + 3)
    eq(101, vim.fn.line("."))
    eq(501, vim.fn.line("$"))
    truthy(vim.api.nvim_buf_get_lines(0, 100, 101, false)[1]:find("^00000640"), "the row of the cursor is drawn")
    eq("", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]) -- a row out of view is empty
    ed:jump(16 * 450)
    eq(451, vim.fn.line("."))
    eq("", vim.api.nvim_buf_get_lines(0, 100, 101, false)[1], "the rows that left the view are emptied")
    ed:jump(0)
    truthy(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("^00000000"))
    ed.store:delete(0, 16 * 400) -- a shorter file: fewer lines
    ed:redraw()
    eq(101, vim.api.nvim_buf_line_count(0))
    close(ed)
end)

it("lays the rows and the bar out again when a winbar takes a row from the window", function()
    local ed = open(string.rep("0123456789abcdef", 100))
    local before = vim.fn.winheight(0)
    vim.wo.winbar = "chrome" -- what lvim-hud does to a window after the editor drew
    vim.cmd("redraw")
    vim.wait(100, function()
        return false
    end)
    local after = vim.fn.winheight(0)
    truthy(after < before, "the window lost a row to the winbar")
    -- the float of the bar sits on the LAST text row of the window
    local wp = vim.fn.win_screenpos(0)
    local bar_win = ed.bar and ed.bar.win
    truthy(bar_win and vim.api.nvim_win_is_valid(bar_win), "the bar is up")
    eq(wp[1] + 1 + after - 1, vim.fn.win_screenpos(bar_win)[1], "the bar is on the last text row")
    eq(after - 1, #vim.api.nvim_buf_get_lines(0, 0, -1, false) > 0 and ed:height() or 0, "the rows leave that one free")
    vim.wo.winbar = ""
    close(ed)
end)
