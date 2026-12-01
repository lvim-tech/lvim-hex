--- lvim-hex.render: the rows of the editor. The buffer only holds the rows that show; this module makes their text, and puts the
--- colours on it (the class of each byte, what was changed, the search hits, the selection, the cursor).
---@module "lvim-hex.render"

local M = {}

local ns = vim.api.nvim_create_namespace("lvim-hex")
M.ns = ns

---@class LvimHexLayout
---@field bpr integer
---@field split integer
---@field ow integer      width of the offset column
---@field hex0 integer    0-based column of the first byte's hex
---@field asc0 integer    0-based column of the first byte's character
---@field width integer
local Layout = {}
Layout.__index = Layout

--- The geometry of a row for `bpr` bytes, a gap after every `split`, an offset of at least `digits` hex digits (more when `len` needs).
---@param bpr integer
---@param split integer
---@param digits integer
---@param len integer
---@return LvimHexLayout
function M.layout(bpr, split, digits, len)
    local need = #("%x"):format(math.max(len, 1))
    local self = setmetatable({ bpr = bpr, split = split, ow = math.max(digits, need) }, Layout)
    self.hex0 = self.ow + 2
    self.asc0 = self:hexcol(bpr - 1) + 2 + 2 + 1
    self.width = self.asc0 + bpr + 1
    return self
end

--- The column of the hex of byte `i` (0-based, in the row).
---@param i integer
---@return integer
function Layout:hexcol(i)
    return self.hex0 + i * 3 + (self.split > 0 and math.floor(i / self.split) or 0)
end

--- The column of the character of byte `i`.
---@param i integer
---@return integer
function Layout:asccol(i)
    return self.asc0 + i
end

--- Which byte (0-based in the row) and pane a column belongs to: `nil` when it is in the offset or a gap.
---@param col integer  0-based
---@return integer? i, "hex"|"ascii"? pane, integer? nibble
function Layout:locate(col)
    if col >= self.asc0 and col < self.asc0 + self.bpr then
        return col - self.asc0, "ascii", 0
    end
    if col >= self.hex0 and col < self:hexcol(self.bpr - 1) + 2 then
        local best
        for i = 0, self.bpr - 1 do
            local c = self:hexcol(i)
            if col >= c and col < c + 2 then
                return i, "hex", col - c
            end
            if col < c and not best then
                best = i -- a gap: the byte after it
            end
        end
        return best, "hex", 0
    end
    if col >= self.asc0 + self.bpr then
        return self.bpr - 1, "ascii", 0
    end
    return nil
end

--- The highlight group of a byte by its class.
---@param b integer
---@return string
local function class(b)
    if b == 0 then
        return "LvimHexNull"
    elseif b == 0x20 or b == 9 or b == 10 or b == 13 then
        return "LvimHexSpace"
    elseif b > 32 and b < 127 then
        return "LvimHexPrint"
    elseif b >= 128 then
        return "LvimHexHigh"
    end
    return "LvimHexControl"
end
M.class = class

--- The text of one row: `data` is its bytes (fewer than `bpr` in the last row).
---@param L LvimHexLayout
---@param off integer  offset of the row's first byte
---@param data string
---@param opts { upper: boolean?, dot: string }
---@return string
function M.row(L, off, data, opts)
    local fmt = opts.upper and "%02X" or "%02x"
    local hex, asc = {}, {}
    local n = #data
    for i = 0, L.bpr - 1 do
        if L.split > 0 and i > 0 and i % L.split == 0 then
            hex[#hex + 1] = " "
        end
        if i < n then
            local b = data:byte(i + 1)
            hex[#hex + 1] = fmt:format(b)
            asc[#asc + 1] = (b >= 32 and b < 127) and string.char(b) or opts.dot
        else
            hex[#hex + 1] = "  "
            asc[#asc + 1] = " "
        end
        if i < L.bpr - 1 then
            hex[#hex + 1] = " "
        end
    end
    return (opts.upper and "%0" .. L.ow .. "X" or "%0" .. L.ow .. "x"):format(off) .. "  " .. table.concat(hex) .. "  |" .. table.concat(asc) .. "|"
end

--- The colours of the rows that show, by buffer: `spans[buf][line] = { { c0, c1, group, priority }, ... }` (1-based line). They are drawn
--- by the decoration provider below as EPHEMERAL marks: nothing is stored in the buffer's mark tree, so nothing has to be cleared or
--- rewritten on every move (a few hundred persistent extmarks replaced at each key were the suspect of a crash inside Neovim's redraw).
---@type table<integer, table<integer, table[]>>
M.spans = {}

vim.api.nvim_set_decoration_provider(ns, {
    on_win = function(_, _, buf)
        return M.spans[buf] ~= nil
    end,
    on_line = function(_, _, buf, row)
        local line = M.spans[buf] and M.spans[buf][row + 1]
        if line then
            for _, sp in ipairs(line) do
                pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, sp[1], { end_col = sp[2], hl_group = sp[3], priority = sp[4], ephemeral = true })
            end
        end
    end,
})

--- Forget the colours of a buffer (it is going away).
---@param buf integer
function M.forget(buf)
    M.spans[buf] = nil
end

--- Draw `nrows` rows from row `top` into the editor's buffer, with every colour, and report where the cursor is.
---@param ed table  the editor (see editor.lua): buf, store, L, top, cur, nib, pane, sel (a, b), hits (a function), marks, upper, dot
---@param nrows integer
---@return integer? line, integer? col  the 0-based line and column of the cursor in the buffer
function M.paint(ed, nrows)
    local L, store, bpr = ed.L, ed.store, ed.L.bpr
    local first = ed.top * bpr
    local data = store:read(first, nrows * bpr)
    local lines = {}
    for r = 0, nrows - 1 do
        local chunk = data:sub(r * bpr + 1, (r + 1) * bpr)
        local off = first + r * bpr
        if chunk == "" and off > store:len() then
            break
        end
        lines[#lines + 1] = M.row(L, off, chunk, { upper = ed.upper, dot = ed.dot })
    end
    local buf = ed.buf
    -- SPARSE: the buffer has a line for EVERY row of the file (the ones out of view empty), and the window's top line is the row at the
    -- top — so what Neovim and the statusline segments read (`line(".")`, `line("$")`, `%P`, a scrollbar) is the place in the FILE. Past
    -- `full_rows` the buffer holds only the rows that show.
    local rows_total = ed:total_rows()
    local sparse = rows_total <= (require("lvim-hex.config").options.full_rows or 1000000)
    ed.sparse = sparse
    local base = sparse and ed.top or 0 -- the buffer line of the first drawn row
    local spans = {}
    local function mark(_, row, c0, c1, group, prio)
        local line = spans[base + row + 1]
        if not line then
            line = {}
            spans[base + row + 1] = line
        end
        line[#line + 1] = { c0, c1, group, prio }
    end
    -- only the rows that differ are written (a move of the cursor writes none)
    ed.drawn = table.concat(lines, "\n") -- what the buffer must hold: a guard restores it if anything else got in
    ed.drawn_first = base
    local last, last_first = ed.last_lines, ed.last_first or 0
    local was = vim.bo[buf].modifiable -- (on while typing: `startinsert` needs it)
    vim.bo[buf].modifiable = true
    local set = vim.api.nvim_buf_set_lines
    local function blanks(n)
        local t = {}
        for i = 1, n do
            t[i] = ""
        end
        return t
    end
    if sparse then
        local have = vim.api.nvim_buf_line_count(buf)
        if have < rows_total then
            set(buf, have, have, false, blanks(rows_total - have)) -- the file grew: more (empty) lines at the end
        elseif have > rows_total then
            set(buf, rows_total, -1, false, {}) -- it got shorter
        end
        have = rows_total
        if last and (last_first ~= base or #last ~= #lines) then
            -- the rows that showed are emptied (what is left of them out of view), then the new ones are written whole
            local from, to = last_first, math.min(last_first + #last, rows_total)
            if to > from then
                set(buf, from, to, false, blanks(to - from))
            end
            last = nil
        end
        if last then
            local i = 1
            while i <= #lines do
                if last[i] ~= lines[i] then
                    local j = i
                    while j < #lines and last[j + 1] ~= lines[j + 1] do
                        j = j + 1
                    end
                    set(buf, base + i - 1, base + j, false, vim.list_slice(lines, i, j))
                    i = j + 1
                else
                    i = i + 1
                end
            end
        else
            set(buf, base, base + #lines, false, lines)
        end
    elseif last and #last == #lines and vim.api.nvim_buf_line_count(buf) == #lines then
        local i = 1
        while i <= #lines do
            if last[i] ~= lines[i] then
                local j = i
                while j < #lines and last[j + 1] ~= lines[j + 1] do
                    j = j + 1
                end
                set(buf, i - 1, j, false, vim.list_slice(lines, i, j))
                i = j + 1
            else
                i = i + 1
            end
        end
    else
        set(buf, 0, -1, false, lines)
    end
    vim.bo[buf].modifiable = was
    ed.last_lines, ed.last_first = lines, base
    local total = store:len()
    local cur_row = math.floor(ed.cur / bpr)
    local changed = store:changed(first, #lines * bpr)
    local hits = ed:hits(first, #lines * bpr)
    local plen = ed.pattern_len or 0
    local sel_a, sel_b = ed:selection()
    for r = 0, #lines - 1 do
        local row_off = first + r * bpr
        mark(buf, r, 0, L.ow, row_off <= ed.cur and ed.cur < row_off + bpr and "LvimHexOffsetCurrent" or "LvimHexOffset", 90)
        local chunk = data:sub(r * bpr + 1, (r + 1) * bpr)
        for i = 0, #chunk - 1 do
            local g = class(chunk:byte(i + 1))
            local hc, ac = L:hexcol(i), L:asccol(i)
            mark(buf, r, hc, hc + 2, g, 100)
            mark(buf, r, ac, ac + 1, g, 100)
        end
        if ed.marks then
            for _, at in pairs(ed.marks) do
                if at >= row_off and at < row_off + bpr then
                    local i = at - row_off
                    mark(buf, r, L:hexcol(i), L:hexcol(i) + 2, "LvimHexMark", 115)
                end
            end
        end
    end
    local function span(a, b, group, prio) -- bytes [a, b) over the rows that show
        a, b = math.max(a, first), math.min(b, first + #lines * bpr)
        local o = a
        while o < b do
            local r = math.floor((o - first) / bpr)
            local i = (o - first) % bpr
            local stop = math.min(b, first + (r + 1) * bpr)
            local last = (stop - 1 - first) % bpr
            mark(buf, r, L:hexcol(i), L:hexcol(last) + 2, group, prio)
            mark(buf, r, L:asccol(i), L:asccol(last) + 1, group, prio)
            o = stop
        end
    end
    for _, c in ipairs(changed) do
        span(c[1], c[2], "LvimHexChanged", 110)
    end
    for _, h in ipairs(hits) do
        span(h, h + plen, "LvimHexSearch", 120)
    end
    if sel_a then
        span(sel_a, sel_b + 1, "LvimHexVisual", 130)
    end
    -- the cursor: the byte in both panes — bright in the pane that has it, dimmer in the other; the nibble being typed stands out
    local mode = ed:shown_mode()
    local cursor = mode == "replace" and "LvimHexCursorReplace" or (mode == "insert" and "LvimHexCursorInsert" or "LvimHexCursor")
    local cursor_alt = mode == "replace" and "LvimHexCursorAltReplace" or (mode == "insert" and "LvimHexCursorAltInsert" or "LvimHexCursorAlt")
    local line, col
    if cur_row >= ed.top and cur_row < ed.top + #lines then
        local r = cur_row - ed.top
        local i = ed.cur - cur_row * bpr
        local hexc, ascc = L:hexcol(i), L:asccol(i)
        local on_byte = ed.cur < total
        if ed.pane == "hex" then
            mark(buf, r, hexc, hexc + 2, cursor_alt, 140)
            mark(buf, r, hexc + ed.nib, hexc + ed.nib + 1, cursor, 150)
            if on_byte then
                mark(buf, r, ascc, ascc + 1, cursor_alt, 140)
            end
            line, col = base + r, hexc + ed.nib
        else
            if on_byte then
                mark(buf, r, hexc, hexc + 2, cursor_alt, 140)
            end
            mark(buf, r, ascc, ascc + 1, cursor, 150)
            line, col = base + r, ascc
        end
    end
    M.spans[buf] = spans
    pcall(vim.api.nvim__redraw, { buf = buf, valid = false })
    return line, col
end

return M
