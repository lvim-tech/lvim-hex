--- lvim-hex.keymaps: the keys of the editor. Every key is the plugin's own (the buffer is only a place to draw), and every one has a
--- NAME: `setup({ keys = { delete = "X" } })` moves it, `{ delete = false }` removes it. The visual state is the plugin's too (it is
--- a state of the editor, not Neovim's visual mode), so a command acts on the selection when there is one.
---@module "lvim-hex.keymaps"

local M = {}

---@param ed LvimHexEditor
---@param fmt string  the key of the format after `gy`
local YANK_FORMATS = { h = "hex", a = "ascii", c = "c", b = "base64", B = "bin", e = "escaped" }

--- The next typed character (nil on <Esc>).
---@return string?
local function next_char()
    vim.cmd("redraw")
    local c = vim.fn.getcharstr()
    return (c ~= "\27") and c or nil
end

--- Read a byte typed as hex (`ff`) or `0xff` or decimal with `#`: for fill / xor.
---@param prompt string
---@param cb fun(n: integer)
local function ask_byte(prompt, cb)
    vim.ui.input({ prompt = prompt .. " (hex byte, e.g. ff, or #255): " }, function(t)
        if not t or t == "" then
            return
        end
        t = vim.trim(t)
        local n = t:match("^#(%d+)$") and tonumber(t:sub(2)) or tonumber((t:gsub("^0[xX]", "")), 16)
        if not n or n < 0 or n > 255 then
            vim.notify("lvim-hex: not a byte: " .. t, vim.log.levels.WARN)
            return
        end
        cb(n)
    end)
end

--- The normal-mode actions: `{ name, default key(s), function(ed) }`.
---@return table[]
local function actions()
    local c1 = function()
        return vim.v.count1
    end
    return {
        { "left", { "h", "<Left>" }, function(ed) ed:move(-c1()) end },
        { "right", { "l", "<Right>" }, function(ed) ed:move(c1()) end },
        { "down", { "j", "<Down>" }, function(ed) ed:move_rows(c1()) end },
        { "up", { "k", "<Up>" }, function(ed) ed:move_rows(-c1()) end },
        { "word_next", { "w" }, function(ed) ed:move(4 * c1()) end },
        { "word_prev", { "b" }, function(ed) ed:move(-4 * c1()) end },
        { "row_start", { "0", "<Home>" }, function(ed) ed:jump(math.floor(ed.cur / ed.bpr) * ed.bpr) end },
        { "row_end", { "$", "<End>" }, function(ed) ed:jump(math.floor(ed.cur / ed.bpr) * ed.bpr + ed.bpr - 1) end },
        { "first", { "gg" }, function(ed) ed:jump(0) end },
        { "last", { "G" }, function(ed) ed:jump(ed.store:len()) end },
        {
            "goto",
            { "go" },
            function(ed)
                if vim.v.count > 0 then
                    ed:jump(vim.v.count)
                else
                    ed:goto_prompt()
                end
            end,
        },
        { "page_down", { "<C-f>", "<PageDown>" }, function(ed) ed:scroll(ed:height() * c1()) end },
        { "page_up", { "<C-b>", "<PageUp>" }, function(ed) ed:scroll(-ed:height() * c1()) end },
        { "half_down", { "<C-d>" }, function(ed) ed:scroll(math.floor(ed:height() / 2) * c1()) end },
        { "half_up", { "<C-u>" }, function(ed) ed:scroll(-math.floor(ed:height() / 2) * c1()) end },
        { "line_down", { "<C-e>", "<ScrollWheelDown>" }, function(ed) ed:scroll(c1()) end },
        { "line_up", { "<C-y>", "<ScrollWheelUp>" }, function(ed) ed:scroll(-c1()) end },
        { "view_top", { "zt" }, function(ed) ed:place("top") end },
        { "view_center", { "zz" }, function(ed) ed:place("center") end },
        { "view_bottom", { "zb" }, function(ed) ed:place("bottom") end },
        { "pane", { "<Tab>" }, function(ed) ed:switch_pane() end },
        { "replace_one", { "r" }, function(ed) ed:replace_one() end },
        { "replace", { "R" }, function(ed) ed:start_typing("replace") end },
        { "insert", { "i" }, function(ed) ed:start_typing("insert") end },
        { "append", { "a" }, function(ed) ed:start_typing("insert", ed.cur + (ed.store:len() > 0 and 1 or 0)) end },
        { "insert_row", { "I" }, function(ed) ed:start_typing("insert", math.floor(ed.cur / ed.bpr) * ed.bpr) end },
        { "append_end", { "A" }, function(ed) ed:start_typing("insert", ed.store:len()) end },
        {
            "delete",
            { "x", "<Del>" },
            function(ed)
                ed:delete(c1())
            end,
        },
        { "delete_before", { "X" }, function(ed) ed:delete_before(c1()) end },
        {
            "d",
            { "d" },
            function(ed)
                if ed.mode == "visual" then
                    return ed:delete()
                end
                if next_char() == "d" then
                    ed:delete_row(c1())
                end
            end,
        },
        {
            "y",
            { "y" },
            function(ed)
                if ed.mode == "visual" then
                    return ed:yank()
                end
                if next_char() == "y" then
                    ed:yank(c1())
                end
            end,
        },
        {
            "yank_as",
            { "gy" },
            function(ed)
                local fmt = YANK_FORMATS[next_char() or ""]
                if fmt then
                    ed:yank_as(fmt)
                end
            end,
        },
        { "paste", { "p" }, function(ed) ed:paste("after", c1()) end },
        { "paste_before", { "P" }, function(ed) ed:paste("before", c1()) end },
        { "paste_over", { "gp" }, function(ed) ed:paste("over", c1()) end },
        { "undo", { "u" }, function(ed) for _ = 1, c1() do ed:undo() end end },
        { "redo", { "<C-r>" }, function(ed) for _ = 1, c1() do ed:redo() end end },
        { "visual", { "v" }, function(ed) ed:visual(false) end },
        { "visual_row", { "V" }, function(ed) ed:visual(true) end },
        { "visual_other_end", { "o" }, function(ed) ed:visual_other_end() end },
        { "fill", { "f" }, function(ed) ask_byte("Fill with", function(n) ed:fill(n) end) end },
        { "invert", { "~" }, function(ed) ed:invert() end },
        { "xor", { "gx" }, function(ed) ask_byte("XOR with", function(n) ed:arith("xor", n) end) end },
        { "reverse", { "gR" }, function(ed) ed:reverse() end },
        { "search", { "/" }, function(ed) ed:search_prompt(1) end },
        { "search_back", { "?" }, function(ed) ed:search_prompt(-1) end },
        { "next", { "n" }, function(ed) ed:search_next(1, c1()) end },
        { "prev", { "N" }, function(ed) ed:search_next(-1, c1()) end },
        { "search_selection", { "*" }, function(ed) ed:search_selection() end },
        {
            "mark",
            { "m" },
            function(ed)
                local c = next_char()
                if c and c:match("^%w$") then
                    ed:set_mark(c)
                end
            end,
        },
        {
            "jump_mark",
            { "'", "`" },
            function(ed)
                local c = next_char()
                if c and c:match("^%w$") then
                    ed:jump_mark(c)
                end
            end,
        },
        { "inspector", { "gi" }, function(ed) ed:toggle_inspector() end },
        { "endian", { "ge" }, function(ed) ed:toggle_endian() end },
        { "width", { "gW" }, function(ed) ed:set_width() end },
        { "case", { "gu" }, function(ed) ed:toggle_case() end },
        -- no default key: a global `<C-s>` of the user's own (a file tree, a save) must keep working in the editor — `:w` saves, and
        -- `keys = { save = "<C-s>" }` puts it here if wanted
        { "save", {}, function(ed) ed:save() end },
        { "escape", { "<Esc>" }, function(ed) ed:escape() end },
        { "click", { "<LeftMouse>" }, function(ed) ed:mouse(false) end },
        { "drag", { "<LeftDrag>" }, function(ed) ed:mouse(true) end },
    }
end

--- The printable keys, as mapping left-hand sides.
---@return table<string, string>  character -> lhs
local function printable()
    local out = {}
    for code = 32, 126 do
        local ch = string.char(code)
        local lhs = ch
        if ch == " " then
            lhs = "<Space>"
        elseif ch == "|" then
            lhs = "<Bar>"
        elseif ch == "<" then
            lhs = "<lt>"
        elseif ch == "\\" then
            lhs = "<Bslash>"
        end
        out[ch] = lhs
    end
    return out
end

--- Map every key of the editor in `buf`.
---@param buf integer
---@param get fun(): LvimHexEditor?  the editor of the buffer
---@param user table<string, string|false>  `config.keys`
function M.attach(buf, get, user)
    local function map(mode, lhs, fn, desc)
        vim.keymap.set(mode, lhs, function()
            local ed = get()
            if ed then
                fn(ed)
            end
        end, { buffer = buf, nowait = true, silent = true, desc = "lvim-hex: " .. desc })
    end
    for _, a in ipairs(actions()) do
        local name, keys, fn = a[1], a[2], a[3]
        local override = user[name]
        if override ~= false then
            for _, lhs in ipairs(override and { override } or keys) do
                map("n", lhs, fn, name)
            end
        end
    end
    -- typing (insert and replace): the keys that make bytes, and those that move or leave
    for ch, lhs in pairs(printable()) do
        map("i", lhs, function(ed)
            if ed.pane == "hex" then
                local d = tonumber(ch, 16)
                if d then
                    ed:type_digit(d)
                end
            else
                ed:type_char(ch)
            end
        end, "type")
    end
    map("i", "<Esc>", function(ed) ed:escape() end, "escape")
    map("i", "<C-c>", function(ed) ed:escape() end, "escape")
    map("i", "<C-[>", function(ed) ed:escape() end, "escape")
    map("i", "<BS>", function(ed) ed:backspace() end, "backspace")
    map("i", "<C-h>", function(ed) ed:backspace() end, "backspace")
    map("i", "<Tab>", function(ed) ed:switch_pane() end, "pane")
    map("i", "<Left>", function(ed) ed.pend = false; ed:move(-1) end, "left")
    map("i", "<Right>", function(ed) ed.pend = false; ed:move(1) end, "right")
    map("i", "<Up>", function(ed) ed.pend = false; ed:move_rows(-1) end, "up")
    map("i", "<Down>", function(ed) ed.pend = false; ed:move_rows(1) end, "down")
    map("i", "<Del>", function(ed) ed.store:delete(ed.cur, 1); ed:redraw() end, "delete")
    map("i", "<CR>", function() end, "none")
    map("i", "<Home>", function(ed) ed.pend = false; ed:jump(math.floor(ed.cur / ed.bpr) * ed.bpr) end, "row start")
    map("i", "<End>", function(ed) ed.pend = false; ed:jump(math.floor(ed.cur / ed.bpr) * ed.bpr + ed.bpr - 1) end, "row end")
    map("i", "<PageDown>", function(ed) ed:scroll(ed:height()) end, "page down")
    map("i", "<PageUp>", function(ed) ed:scroll(-ed:height()) end, "page up")
    -- every other key that would put text in the buffer (the buffer is open to Neovim's own typing while the editor types) does nothing
    local used = { ["<C-c>"] = true, ["<C-h>"] = true, ["<C-[>"] = true, [(type(user.save) == "string" and user.save) or ""] = true }
    for code = string.byte("a"), string.byte("z") do
        local lhs = "<C-" .. string.char(code) .. ">"
        if not used[lhs] then
            map("i", lhs, function() end, "none")
        end
    end
    for _, lhs in ipairs({ "<C-@>", "<C-\\>", "<C-]>", "<C-^>", "<C-_>", "<S-Tab>", "<Insert>", "<S-Left>", "<S-Right>", "<C-Left>", "<C-Right>", "<C-Del>", "<C-BS>", "<MiddleMouse>", "<RightMouse>" }) do
        map("i", lhs, function() end, "none")
    end
    if type(user.save) == "string" then
        map("i", user.save, function(ed) ed:escape(); ed:save() end, "save")
    end
end

return M
