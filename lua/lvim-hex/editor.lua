--- lvim-hex.editor: one editor is one open file: the store (the bytes), the cursor (a byte, a nibble, a pane), the selection, the
--- search, and every command that moves or changes them. The buffer is only a place to draw (see render.lua), so every key is the
--- plugin's own (keymaps.lua) and the file may be of any size.
---@module "lvim-hex.editor"

local bytes = require("lvim-hex.bytes")
local config = require("lvim-hex.config")
local inspect = require("lvim-hex.inspect")
local render = require("lvim-hex.render")

local api = vim.api

---@class LvimHexEditor
---@field buf integer
---@field win integer
---@field store LvimHexStore
---@field path string?
---@field L LvimHexLayout
---@field top integer          the first row that shows (0-based)
---@field cur integer          the byte the cursor is on (0-based; the length when the cursor is past the end)
---@field nib integer          0: the high nibble, 1: the low one
---@field pane "hex"|"ascii"
---@field mode "normal"|"visual"|"insert"|"replace"
---@field anchor integer?      where the selection started
---@field pend boolean         a byte was just inserted and its low nibble waits
---@field upper boolean
---@field dot string
---@field big boolean
---@field marks table<string, integer>
---@field pattern (integer|false)[]?
---@field pattern_len integer
---@field pattern_text string?
---@field reg string?          what was yanked
---@field insp { buf: integer, win: integer? }?
local Editor = {}
Editor.__index = Editor

local M = {}

---@type table<integer, LvimHexEditor>
M.editors = {}

---@param msg string
---@param level? integer
local function say(msg, level)
    vim.notify("lvim-hex: " .. msg, level or vim.log.levels.INFO)
end

--- A new editor over `store`, drawn in `win` / `buf`.
---@param store LvimHexStore
---@param buf integer
---@param win integer
---@return LvimHexEditor
function M.new(store, buf, win)
    local o = config.options
    local self = setmetatable({
        buf = buf,
        win = win,
        store = store,
        path = store.path,
        top = 0,
        cur = 0,
        nib = 0,
        pane = "hex",
        mode = "normal",
        pend = false,
        upper = o.uppercase,
        dot = o.ascii_dot,
        big = o.big_endian,
        marks = {},
        pattern_len = 0,
        bpr = o.bytes_per_row,
    }, Editor)
    self.L = render.layout(self.bpr, o.split, o.offset_digits, store:len())
    M.editors[buf] = self
    return self
end

-- ── geometry ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

---@return integer
function Editor:height()
    if self.win and api.nvim_win_is_valid(self.win) then
        -- (the bar at the bottom covers the last row of the window)
        -- `winheight()`: the TEXT rows (`nvim_win_get_height` also counts the row of a winbar)
        return math.max(1, vim.fn.winheight(self.win) - (config.options.bar == "bottom" and 1 or 0))
    end
    return 24
end

---@return integer
function Editor:total_rows()
    return math.floor(self.store:len() / self.bpr) + 1
end

--- The last byte the cursor may stand on: the end of the data while typing (a byte can be put there), else the last byte.
---@return integer
function Editor:max_cur()
    local len = self.store:len()
    if self.mode == "insert" or self.mode == "replace" then
        return len
    end
    return math.max(0, len - 1)
end

function Editor:clamp()
    self.cur = math.max(0, math.min(self.cur, self:max_cur()))
end

function Editor:ensure_visible()
    local h, so = self:height(), math.min(config.options.scrolloff, math.floor((self:height() - 1) / 2))
    local row = math.floor(self.cur / self.bpr)
    if row < self.top + so then
        self.top = row - so
    elseif row > self.top + h - 1 - so then
        self.top = row - h + 1 + so
    end
    self.top = math.max(0, math.min(self.top, math.max(0, self:total_rows() - h)))
end

--- The selection as `{ first, last }` (inclusive), or nil.
---@return integer?, integer?
function Editor:selection()
    if self.mode ~= "visual" or not self.anchor then
        return nil
    end
    local len = self.store:len()
    if len == 0 then
        return nil
    end
    local a, b = math.min(self.anchor, self.cur), math.max(self.anchor, self.cur)
    return math.min(a, len - 1), math.min(b, len - 1)
end

--- The bytes the next command works on: the selection, else `n` bytes from the cursor.
---@param n? integer
---@return integer first, integer count
function Editor:range(n)
    local a, b = self:selection()
    if a then
        return a, b - a + 1
    end
    return self.cur, math.min(n or 1, math.max(0, self.store:len() - self.cur))
end

--- The mode as the person sees it: the one-key replace (`r`) shows as REPLACE while it waits for its key.
---@return "normal"|"visual"|"insert"|"replace"
function Editor:shown_mode()
    if self.oneshot then
        return "replace"
    end
    return self.mode
end

-- ── drawing ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

--- The segments of the bar: chips in bold colours (the file, the position, the mode, the pane, the byte order) at the left, then — at
--- the right end, so that what comes and goes never moves the rest — the selection and the search. Every chip on the left has a FIXED
--- width. Each segment is `{ text, group }`.
---@return table[] left, table[] right
function Editor:bar_parts()
    local store = self.store
    local len = store:len()
    local name = self.path and vim.fn.fnamemodify(self.path, ":~:.") or "[no name]"
    local digits = self.L and self.L.ow or 8
    local dw = #tostring(len)
    local pct = len > 0 and math.floor(math.min(self.cur, len - 1) * 100 / math.max(len - 1, 1)) or 0
    local pos = ("0x%0" .. digits .. "X %" .. dw .. "d / 0x%0" .. digits .. "X %" .. dw .. "d  %3d%%"):format(self.cur, self.cur, len, len, pct)
    local shown = self:shown_mode()
    local mode = ({ normal = "NORMAL ", visual = "VISUAL ", insert = "INSERT ", replace = "REPLACE" })[shown]
    local mode_group = ({ normal = "LvimHexBarNormal", visual = "LvimHexBarVisual", insert = "LvimHexBarInsert", replace = "LvimHexBarReplace" })[shown]
    local left = {
        { " " .. name .. (store:dirty() and " [+]" or "") .. " ", store:dirty() and "LvimHexBarDirty" or "LvimHexBarFile" },
        { " " .. pos .. " ", "LvimHexBarPos" },
        { " " .. mode .. " ", mode_group },
        { " " .. (self.pane == "hex" and "HEX  " or "ASCII") .. " ", "LvimHexBarPane" },
        { " " .. (self.big and "BE" or "LE") .. " ", "LvimHexBarOrder" },
    }
    local right = {}
    local a, b = self:selection()
    if a then
        right[#right + 1] = { (" %d selected "):format(b - a + 1), "LvimHexBarSel" }
    end
    if self.pattern_text then
        right[#right + 1] = { " /" .. self.pattern_text .. " ", "LvimHexBarSearch" }
    end
    return left, right
end

--- The bar as a `winbar` string (`bar = "top"`).
---@return string
function Editor:winbar()
    local left, right = self:bar_parts()
    local function seg(x)
        return "%#" .. x[2] .. "#" .. x[1]:gsub("%%", "%%%%")
    end
    local out = {}
    for _, x in ipairs(left) do
        out[#out + 1] = seg(x)
    end
    out[#out + 1] = "%#LvimHexBar#%="
    for _, x in ipairs(right) do
        out[#out + 1] = seg(x)
    end
    return table.concat(out)
end

local bar_ns = api.nvim_create_namespace("lvim-hex-bar")

--- Put the bar where `config.bar` says: over the editor's last row (a one-line float, `"bottom"`), in the window's `winbar` (`"top"`),
--- or nowhere (`false`).
function Editor:draw_bar()
    local where = config.options.bar
    if where == "top" then
        self:hide_bar()
        vim.wo[self.win].winbar = self:winbar()
        return
    elseif where ~= "bottom" then
        self:hide_bar()
        return
    end
    local left, right = self:bar_parts()
    local width = api.nvim_win_get_width(self.win)
    local function text_of(list)
        local t = {}
        for _, x in ipairs(list) do
            t[#t + 1] = x[1]
        end
        return table.concat(t)
    end
    local lt, rt = text_of(left), text_of(right)
    local pad = math.max(1, width - vim.fn.strdisplaywidth(lt) - vim.fn.strdisplaywidth(rt))
    local line = lt .. string.rep(" ", pad) .. rt
    local bar = self.bar
    if not (bar and bar.buf and api.nvim_buf_is_valid(bar.buf)) then
        bar = { buf = api.nvim_create_buf(false, true) }
        vim.bo[bar.buf].bufhidden = "wipe"
        self.bar = bar
    end
    local cfg = {
        relative = "win",
        win = self.win,
        anchor = "NW",
        row = math.max(0, vim.fn.winheight(self.win) - 1), -- the last TEXT row (the row 0 of a float is the first one under a winbar)
        col = 0,
        width = width,
        height = 1,
        style = "minimal",
        focusable = false,
        zindex = 30,
    }
    if bar.win and api.nvim_win_is_valid(bar.win) then
        api.nvim_win_set_config(bar.win, cfg)
    else
        bar.win = api.nvim_open_win(bar.buf, false, cfg)
    end
    api.nvim_buf_set_lines(bar.buf, 0, -1, false, { line })
    api.nvim_buf_clear_namespace(bar.buf, bar_ns, 0, -1)
    api.nvim_buf_set_extmark(bar.buf, bar_ns, 0, 0, { end_col = #line, hl_group = "LvimHexBar", priority = 10 })
    local col = 0
    for _, x in ipairs(left) do
        api.nvim_buf_set_extmark(bar.buf, bar_ns, 0, col, { end_col = col + #x[1], hl_group = x[2], priority = 20 })
        col = col + #x[1]
    end
    col = #lt + pad
    for _, x in ipairs(right) do
        api.nvim_buf_set_extmark(bar.buf, bar_ns, 0, col, { end_col = col + #x[1], hl_group = x[2], priority = 20 })
        col = col + #x[1]
    end
end

--- Take the bar's float away (the buffer left the window, or the bar is on the top).
function Editor:hide_bar()
    if self.bar and self.bar.win and api.nvim_win_is_valid(self.bar.win) then
        pcall(api.nvim_win_close, self.bar.win, true)
    end
    if self.bar then
        self.bar.win = nil
    end
end

---@param off integer first byte the search hits are wanted from
---@param n integer
---@return integer[]
function Editor:hits(off, n)
    if not self.pattern then
        return {}
    end
    return bytes.within(self.store, self.pattern, off, off + n)
end

--- Draw the editor: keep the cursor in view, paint the rows, put the real cursor on the byte, refresh the bar and the inspector.
function Editor:redraw()
    if not (api.nvim_buf_is_valid(self.buf) and self.win and api.nvim_win_is_valid(self.win)) then
        return
    end
    self:clamp()
    self.L = render.layout(self.bpr, config.options.split, config.options.offset_digits, self.store:len())
    self:ensure_visible()
    local h = self:height()
    local n = math.min(h, self:total_rows() - self.top)
    local line, col = render.paint(self, n)
    if self.sparse then
        -- the window's first line is the row at the top, the cursor's line its row: the real position in the file
        local view = { topline = self.top + 1, lnum = (line or (self.top + n - 1)) + 1, col = col or 0, leftcol = 0, topfill = 0 }
        pcall(api.nvim_win_call, self.win, function()
            vim.fn.winrestview(view)
        end)
    elseif line then
        pcall(api.nvim_win_set_cursor, self.win, { line + 1, col })
    end
    self:draw_bar()
    vim.bo[self.buf].modified = self.store:dirty()
    self:update_inspector()
end

-- ── movement ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

--- Put the cursor on byte `off`.
---@param off integer
---@param nib? integer
function Editor:jump(off, nib)
    self.cur = off
    self.nib = nib or 0
    if self.mode ~= "visual" and self.mode ~= "insert" and self.mode ~= "replace" then
        self.pend = false
    end
    self:clamp()
    self:redraw()
end

---@param n integer  bytes (negative: back)
function Editor:move(n)
    self.nib = 0
    self:jump(self.cur + n)
end

---@param rows integer
function Editor:move_rows(rows)
    self:jump(self.cur + rows * self.bpr, self.nib)
end

--- Scroll the view by `rows` and keep the cursor inside it.
---@param rows integer
function Editor:scroll(rows)
    local h = self:height()
    self.top = math.max(0, math.min(self.top + rows, math.max(0, self:total_rows() - h)))
    local row = math.floor(self.cur / self.bpr)
    local so = math.min(config.options.scrolloff, math.floor((h - 1) / 2))
    if row < self.top + so then
        self.cur = (self.top + so) * self.bpr + (self.cur % self.bpr)
    elseif row > self.top + h - 1 - so then
        self.cur = (self.top + h - 1 - so) * self.bpr + (self.cur % self.bpr)
    end
    self:clamp()
    -- redraw without ensure_visible moving the view back
    self:redraw()
end

--- Put the byte `cur` on the centre / top / bottom row of the window.
---@param where "center"|"top"|"bottom"
function Editor:place(where)
    local h, row = self:height(), math.floor(self.cur / self.bpr)
    self.top = where == "top" and row or (where == "bottom" and row - h + 1 or row - math.floor(h / 2))
    self.top = math.max(0, math.min(self.top, math.max(0, self:total_rows() - h)))
    self:redraw()
end

function Editor:switch_pane()
    self.pane = self.pane == "hex" and "ascii" or "hex"
    self.nib = 0
    self:redraw()
end

--- A click or a drag at the mouse position.
---@param drag boolean
function Editor:mouse(drag)
    local pos = vim.fn.getmousepos()
    if pos.winid ~= self.win then
        return
    end
    local line = pos.line - 1
    if line < 0 then
        return
    end
    local i, pane, nib = self.L:locate(pos.column - 1)
    if not i then
        return
    end
    local off = (self.sparse and line or (self.top + line)) * self.bpr + i
    if drag then
        if self.mode ~= "visual" then
            self.anchor = self.cur
            self.mode = "visual"
        end
    elseif self.mode == "visual" then
        self.mode, self.anchor = "normal", nil
    end
    self.pane = pane
    self.cur = math.min(off, self:max_cur())
    self.nib = pane == "hex" and nib or 0
    self:redraw()
end

-- ── the modes ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────

function Editor:visual(linewise)
    if self.mode == "visual" and not linewise then
        self:escape()
        return
    end
    self.mode = "visual"
    if linewise then
        local row = math.floor(self.cur / self.bpr)
        self.anchor = row * self.bpr
        self.cur = math.min(self.anchor + self.bpr - 1, self:max_cur())
    else
        self.anchor = self.cur
    end
    self:redraw()
end

--- Swap the two ends of the selection.
function Editor:visual_other_end()
    if self.mode == "visual" and self.anchor then
        self.anchor, self.cur = self.cur, self.anchor
        self:redraw()
    end
end

--- Leave visual / insert / replace.
function Editor:escape()
    local was = self.mode
    if was == "insert" or was == "replace" then
        self.store:finish()
        vim.cmd("stopinsert")
        vim.bo[self.buf].modifiable = false
    end
    self.mode, self.anchor, self.pend, self.nib = "normal", nil, false, 0
    if was == "insert" or was == "replace" then
        self.cur = math.min(self.cur, math.max(0, self.store:len() - 1))
    end
    self:redraw()
end

--- Start typing: `kind` is "insert" (new bytes) or "replace" (over the old ones).
---@param kind "insert"|"replace"
---@param at? integer
function Editor:start_typing(kind, at)
    if at then
        self.cur = math.max(0, math.min(at, self.store:len()))
    end
    self.mode, self.anchor, self.pend, self.nib = kind, nil, false, 0
    self.store:begin()
    vim.bo[self.buf].modifiable = true
    vim.cmd("startinsert")
    self:redraw()
end

--- A hex digit typed in the hex pane.
---@param d integer 0..15
function Editor:type_digit(d)
    local store = self.store
    if self.mode == "insert" then
        if not self.pend then
            store:insert(self.cur, string.char(d * 16))
            self.pend, self.nib = true, 1
        else
            local b = store:byte(self.cur) or 0
            store:replace(self.cur, string.char(b - b % 16 + d))
            self.cur, self.pend, self.nib = self.cur + 1, false, 0
        end
    else -- replace: nibble by nibble over what is there
        local b = store:byte(self.cur)
        if self.nib == 0 then
            store:replace(self.cur, string.char(d * 16 + ((b or 0) % 16)))
            self.nib = 1
        else
            store:replace(self.cur, string.char((b or 0) - (b or 0) % 16 + d))
            self.cur, self.nib = self.cur + 1, 0
        end
    end
    self:redraw()
end

--- A character typed in the ASCII pane (one byte).
---@param ch string
function Editor:type_char(ch)
    if self.mode == "insert" then
        self.store:insert(self.cur, ch)
    else
        self.store:replace(self.cur, ch)
    end
    self.cur = self.cur + 1
    self:redraw()
end

--- <BS> while typing.
function Editor:backspace()
    local store = self.store
    if self.mode == "insert" then
        if self.pend then
            store:delete(self.cur, 1)
            self.pend, self.nib = false, 0
        elseif self.cur > 0 then
            store:delete(self.cur - 1, 1)
            self.cur = self.cur - 1
        end
    else
        if self.nib == 1 then
            self.nib = 0
        elseif self.cur > 0 then
            self.cur = self.cur - 1
            self.nib = 1
        end
    end
    self:redraw()
end

--- `r`: the next typed byte replaces the one under the cursor (two hex digits, or one character in the ASCII pane).
function Editor:replace_one()
    local len = self.store:len()
    if self.cur >= len then
        return
    end
    self.oneshot = true -- the bar and the cursor say REPLACE while the key is awaited
    self:redraw()
    local function key()
        vim.cmd("redraw")
        local c = vim.fn.getcharstr()
        return c ~= "\27" and c or nil
    end
    local b
    if self.pane == "hex" then
        local h = key()
        local l = h and key()
        local v = h and l and tonumber(h .. l, 16)
        b = v and string.char(v)
    else
        local c = key()
        b = c and #c == 1 and c or nil
    end
    self.oneshot = false
    if b then
        self.store:replace(self.cur, b)
    end
    self:redraw()
end

-- ── editing ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

--- Keep `data` as the yanked bytes (and as text in the unnamed register).
---@param data string
function Editor:yank_bytes(data)
    self.reg = data
    pcall(vim.fn.setreg, '"', bytes.hex(data, self.upper))
end

--- Delete the selection, or `n` bytes from the cursor.
---@param n? integer
function Editor:delete(n)
    local first, count = self:range(n)
    if count <= 0 then
        return
    end
    self:yank_bytes(self.store:delete(first, count))
    self.mode, self.anchor = "normal", nil
    self.cur, self.nib = first, 0
    self:redraw()
end

--- Delete the byte before the cursor.
function Editor:delete_before(n)
    local k = math.min(n or 1, self.cur)
    if k <= 0 then
        return
    end
    self:yank_bytes(self.store:delete(self.cur - k, k))
    self.cur = self.cur - k
    self:redraw()
end

--- Delete the row the cursor is on.
---@param rows? integer
function Editor:delete_row(rows)
    local first = math.floor(self.cur / self.bpr) * self.bpr
    local n = math.min((rows or 1) * self.bpr, self.store:len() - first)
    if n <= 0 then
        return
    end
    self:yank_bytes(self.store:delete(first, n))
    self.cur = first
    self:redraw()
end

--- Yank the selection, or `n` bytes from the cursor.
---@param n? integer
function Editor:yank(n)
    local first, count = self:range(n)
    if count <= 0 then
        return
    end
    self:yank_bytes(self.store:read(first, count))
    self.mode, self.anchor = "normal", nil
    self.cur = first
    say(("%d byte%s yanked"):format(count, count == 1 and "" or "s"))
    self:redraw()
end

--- Yank the selection (or the byte) as TEXT in one of the formats, into the registers.
---@param how "hex"|"ascii"|"c"|"base64"|"bin"|"escaped"
function Editor:yank_as(how)
    local first, count = self:range(1)
    if count <= 0 then
        return
    end
    local text = bytes.format(self.store:read(first, count), how, self.upper)
    self.reg = self.store:read(first, count)
    pcall(vim.fn.setreg, '"', text)
    pcall(vim.fn.setreg, "+", text)
    self.mode, self.anchor = "normal", nil
    say(("%d byte%s yanked as %s"):format(count, count == 1 and "" or "s", how))
    self:redraw()
end

--- Paste what was yanked (or hex text from the registers): `where` "after" / "before" the cursor, or "over" the bytes there.
---@param where "after"|"before"|"over"
---@param count? integer
function Editor:paste(where, count)
    local data = self.reg
    if not data then
        data = bytes.from_hex_text(vim.fn.getreg("+")) or bytes.from_hex_text(vim.fn.getreg('"'))
    end
    if not data or data == "" then
        say("nothing to paste", vim.log.levels.WARN)
        return
    end
    data = data:rep(count or 1)
    local at = self.cur
    if where == "after" and self.store:len() > 0 then
        at = at + 1
    end
    if where == "over" then
        self.store:replace(at, data)
    else
        self.store:insert(at, data)
    end
    self.cur = math.max(0, at + #data - 1)
    self:redraw()
end

--- Run `fn(bytes) -> bytes` (the same length) over the selection or the byte, as one undo step.
---@param fn fun(data: string): string
function Editor:transform(fn)
    local first, count = self:range(1)
    if count <= 0 then
        return
    end
    self.store:replace(first, fn(self.store:read(first, count)))
    self.mode, self.anchor = "normal", nil
    self.cur = first
    self:redraw()
end

---@param value integer
function Editor:fill(value)
    self:transform(function(d)
        return string.char(value):rep(#d)
    end)
end

function Editor:invert()
    self:transform(function(d)
        return (d:gsub(".", function(c)
            return string.char(255 - c:byte())
        end))
    end)
end

---@param op "xor"|"and"|"or"|"add"
---@param value integer
function Editor:arith(op, value)
    local f = ({
        xor = bit.bxor,
        ["and"] = bit.band,
        ["or"] = bit.bor,
        add = function(a, b)
            return (a + b) % 256
        end,
    })[op]
    if not f then
        return
    end
    self:transform(function(d)
        return (d:gsub(".", function(c)
            return string.char(f(c:byte(), value) % 256)
        end))
    end)
end

function Editor:reverse()
    self:transform(function(d)
        return d:reverse()
    end)
end

---@return boolean
function Editor:undo()
    local ok = self.store:undo_step()
    if not ok then
        say("already at the oldest change")
    end
    self:redraw()
    return ok
end

---@return boolean
function Editor:redo()
    local ok = self.store:redo_step()
    if not ok then
        say("already at the newest change")
    end
    self:redraw()
    return ok
end

-- ── marks, goto, search ─────────────────────────────────────────────────────────────────────────────────────────────────────────

---@param name string
function Editor:set_mark(name)
    self.marks[name] = self.cur
    self:redraw()
end

---@param name string
function Editor:jump_mark(name)
    local at = self.marks[name]
    if not at then
        say("no mark " .. name, vim.log.levels.WARN)
        return
    end
    self:jump(at)
end

--- An offset typed by the user: `0x1f4`, `500`, `+16`, `-0x10` (from the cursor), `$` (the end), `50%`.
---@param text string
---@return integer?
function Editor:parse_offset(text)
    text = vim.trim(text)
    local len = self.store:len()
    if text == "$" then
        return math.max(0, len - 1)
    end
    local pct = text:match("^(%d+)%%$")
    if pct then
        return math.floor(len * tonumber(pct) / 100)
    end
    local sign, rest = text:match("^([%+%-]?)%s*(.+)$")
    local n = rest and tonumber(rest)
    if not n and rest and rest:match("^%x+$") then
        n = tonumber(rest, 16) -- bare hex: ff
    end
    if not n then
        return nil
    end
    if sign == "+" then
        return self.cur + n
    elseif sign == "-" then
        return self.cur - n
    end
    return n
end

--- Ask for an offset (or take `text`) and go there.
---@param text? string
function Editor:goto_prompt(text)
    local function go(t)
        if not t or t == "" then
            return
        end
        local off = self:parse_offset(t)
        if not off then
            say("not an offset: " .. t, vim.log.levels.WARN)
            return
        end
        if off > self.store:len() then
            say(("0x%X is past the end (0x%X)"):format(off, self.store:len()), vim.log.levels.WARN)
        end
        self:jump(off)
    end
    if text then
        go(text)
    else
        vim.ui.input({ prompt = "Go to offset (0x1f4, 500, +16, 50%, $): " }, go)
    end
end

--- Make `text` the search pattern (`default`: how a pattern with no marks is read).
---@param text string
---@param default "hex"|"text"
---@return boolean
function Editor:set_pattern(text, default)
    local tokens, err = bytes.parse(text, default, self.big)
    if not tokens then
        say(err or "bad pattern", vim.log.levels.WARN)
        return false
    end
    self.pattern, self.pattern_len, self.pattern_text = tokens, #tokens, text
    return true
end

--- Search for the pattern: `dir` 1 forward, -1 back, from the cursor.
---@param dir 1|-1
---@param count? integer
function Editor:search_next(dir, count)
    if not self.pattern then
        say("no pattern: / to search", vim.log.levels.WARN)
        return
    end
    local from = self.cur
    local at, wrapped
    for _ = 1, count or 1 do
        at, wrapped = bytes.find(self.store, self.pattern, dir == 1 and from + 1 or from, dir)
        if not at then
            break
        end
        from = at
    end
    if not at then
        say("not found: " .. self.pattern_text, vim.log.levels.WARN)
        self:redraw()
        return
    end
    if wrapped then
        say("search wrapped")
    end
    self:jump(at)
end

--- Ask for a pattern and search for it.
---@param dir 1|-1
function Editor:search_prompt(dir)
    local default = self.pane == "ascii" and "text" or "hex"
    local hint = default == "hex" and "hex (7f 45 ?? 46), \"text\", u16:513, f32:1.5" or "text, or hex as 7f 45 ?? 46, u16:513"
    vim.ui.input({ prompt = (dir == 1 and "/" or "?") .. " " .. hint .. ": " }, function(t)
        if t and t ~= "" and self:set_pattern(t, default) then
            self:search_next(dir)
        end
    end)
end

--- Search for the selected bytes (or the one under the cursor).
function Editor:search_selection()
    local first, count = self:range(1)
    if count <= 0 then
        return
    end
    local data = self.store:read(first, count)
    local tokens = {}
    for i = 1, #data do
        tokens[i] = data:byte(i)
    end
    self.pattern, self.pattern_len, self.pattern_text = tokens, #tokens, bytes.hex(data, self.upper)
    self.mode, self.anchor = "normal", nil
    self.cur = first
    self:search_next(1)
end

--- Replace every match of `find` with `repl` (hex / text patterns, as the search takes them): the pattern's length may differ.
---@param find string
---@param repl string
---@param default "hex"|"text"
function Editor:replace_all(find, repl, default)
    local tokens, err = bytes.parse(find, default, self.big)
    local rtok, rerr = bytes.parse(repl, default, self.big)
    if not tokens or not rtok then
        say(err or rerr or "bad pattern", vim.log.levels.WARN)
        return
    end
    for _, t in ipairs(rtok) do
        if t == false then
            say("the replacement cannot have ?? in it", vim.log.levels.WARN)
            return
        end
    end
    local new = string.char(unpack(rtok))
    local store, count, from = self.store, 0, 0
    store:begin()
    while true do
        local at = bytes.find(store, tokens, from, 1)
        if not at or at < from then
            break
        end
        store:delete(at, #tokens)
        store:insert(at, new)
        from = at + #new
        count = count + 1
        if count > 1000000 then
            break
        end
    end
    store:finish()
    self.pattern = nil
    self.pattern_len, self.pattern_text = 0, nil
    say(("%d replaced"):format(count))
    self:redraw()
end

-- ── the inspector and the view ─────────────────────────────────────────────────────────────────────────────────────────────────

function Editor:toggle_endian()
    self.big = not self.big
    self:redraw()
end

--- Cycle the bytes in a row through 8 / 16 / 24 / 32 (keeps the cursor's byte).
---@param n? integer
function Editor:set_width(n)
    local sizes = { 8, 16, 24, 32 }
    if not n then
        n = 8
        for i, s in ipairs(sizes) do
            if s == self.bpr then
                n = sizes[i % #sizes + 1]
            end
        end
    end
    self.bpr = math.max(1, n)
    self.top = math.floor(self.cur / self.bpr)
    self:redraw()
end

function Editor:toggle_case()
    self.upper = not self.upper
    self:redraw()
end

function Editor:toggle_inspector()
    if self.insp and self.insp.win and api.nvim_win_is_valid(self.insp.win) then
        api.nvim_win_close(self.insp.win, true)
        self.insp.win = nil
        return
    end
    self.insp = self.insp or {}
    if not (self.insp.buf and api.nvim_buf_is_valid(self.insp.buf)) then
        self.insp.buf = api.nvim_create_buf(false, true)
        vim.bo[self.insp.buf].bufhidden = "wipe"
    end
    self.insp.want = true
    self:update_inspector(true)
end

function Editor:update_inspector(force)
    local insp = self.insp
    if not insp or not insp.buf or not api.nvim_buf_is_valid(insp.buf) then
        return
    end
    if not insp.win and not force then
        return
    end
    local rows = inspect.rows(self.store:read(self.cur, 8), self.big)
    local lw = 0
    for _, r in ipairs(rows) do
        lw = math.max(lw, #r[1])
    end
    local lines, width = {}, 20
    for i, r in ipairs(rows) do
        lines[i] = (" %-" .. lw .. "s  %s "):format(r[1], r[2])
        width = math.max(width, vim.fn.strdisplaywidth(lines[i]))
    end
    vim.bo[insp.buf].modifiable = true
    api.nvim_buf_set_lines(insp.buf, 0, -1, false, lines)
    vim.bo[insp.buf].modifiable = false
    local cfg = {
        relative = "win",
        win = self.win,
        anchor = "NE",
        row = 0,
        col = api.nvim_win_get_width(self.win),
        width = width,
        height = #lines,
        style = "minimal",
        border = "rounded",
        focusable = false,
        zindex = 40,
    }
    if insp.win and api.nvim_win_is_valid(insp.win) then
        api.nvim_win_set_config(insp.win, cfg)
    else
        insp.win = api.nvim_open_win(insp.buf, false, cfg)
    end
end

-- ── the file ──────────────────────────────────────────────────────────────────────────────────────────────────────────────────

--- Save (to `path`, or the file it came from).
---@param path? string
---@return boolean
function Editor:save(path)
    local target = (path and path ~= "") and vim.fn.fnamemodify(path, ":p") or self.path
    if not target then
        say("no file name: :w {file}", vim.log.levels.ERROR)
        return false
    end
    local ok, err = self.store:save(target, { backup = config.options.backup })
    if not ok then
        say("could not write " .. target .. ": " .. tostring(err), vim.log.levels.ERROR)
        return false
    end
    self.path = target
    pcall(api.nvim_buf_set_name, self.buf, "hex://" .. target)
    say(("%d bytes written to %s"):format(self.store:len(), vim.fn.fnamemodify(target, ":~:.")))
    self:redraw()
    return true
end

--- Free what the editor holds (the buffer is going away).
function Editor:close()
    if self.insp and self.insp.win and api.nvim_win_is_valid(self.insp.win) then
        pcall(api.nvim_win_close, self.insp.win, true)
    end
    self.store:close()
    self:hide_bar()
    render.forget(self.buf)
    M.editors[self.buf] = nil
end

return M
