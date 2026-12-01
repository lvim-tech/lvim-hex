--- lvim-hex: a hex editor for Neovim. `:LvimHex [file]` opens a file as bytes (any size: it is read by pieces, edits live in a piece
--- table, save streams it back through a temp file); see the README for the keys.
---@module "lvim-hex"

local config = require("lvim-hex.config")

local M = {}

local api = vim.api

local group = api.nvim_create_augroup("LvimHex", { clear = true })

--- The window options of the editor's window.
---@param win integer
local function window_options(win)
    for k, v in pairs({
        number = false,
        relativenumber = false,
        cursorline = false,
        cursorcolumn = false,
        wrap = false,
        list = false,
        signcolumn = "no",
        foldcolumn = "0",
        colorcolumn = "",
        spell = false,
        scrolloff = 0,
        sidescrolloff = 0,
        statuscolumn = "",
    }) do
        pcall(function()
            vim.wo[win][k] = v
        end)
    end
end

---@param buf? integer
---@return LvimHexEditor?
local function editor_of(buf)
    return require("lvim-hex.editor").editors[buf or api.nvim_get_current_buf()]
end

--- Redraw every editor that shows (a resize changes how many rows fit).
local function redraw_visible()
    for _, win in ipairs(api.nvim_list_wins()) do
        local ed = editor_of(api.nvim_win_get_buf(win))
        if ed then
            ed.win = win
            ed:redraw()
        end
    end
end

--- Open `path` as bytes in the current window (nil: the file of the current buffer). `opts.buf`: a buffer to turn into the editor
--- (the one an auto pattern is reading).
---@param path? string
---@param opts? { buf: integer?, force: boolean? }
---@return LvimHexEditor?
function M.open(path, opts)
    opts = opts or {}
    local editor = require("lvim-hex.editor")
    local cur = api.nvim_get_current_buf()
    if not path or path == "" then
        local name = api.nvim_buf_get_name(cur)
        if name == "" or vim.startswith(name, "hex://") then
            vim.notify("lvim-hex: no file: :LvimHex {file}", vim.log.levels.WARN)
            return nil
        end
        if vim.bo[cur].modified and not opts.force then
            vim.notify("lvim-hex: the buffer has unsaved changes (:LvimHex! opens the file as it is on disk)", vim.log.levels.WARN)
            return nil
        end
        path = name
    end
    path = vim.fn.fnamemodify(path, ":p")
    -- already open: show it
    local existing = vim.fn.bufnr("hex://" .. path)
    if existing > 0 and editor.editors[existing] and not opts.buf then
        api.nvim_win_set_buf(0, existing)
        return editor.editors[existing]
    end
    local store, err = require("lvim-hex.store").open(path)
    if not store then
        vim.notify("lvim-hex: cannot open " .. path .. ": " .. tostring(err), vim.log.levels.ERROR)
        return nil
    end
    store.path = path
    -- the buffer is made COMPLETE before a window shows it: a scratch buffer (`nofile`) on show, even for a moment, makes the editor chrome
    -- (lvim-hud's tabline / winbar) take the window for a panel and hide the tab bar, which comes back only on the next event
    local buf = opts.buf or api.nvim_create_buf(true, false)
    local win = api.nvim_get_current_win()
    pcall(api.nvim_buf_set_name, buf, "hex://" .. path)
    for k, v in pairs({ buftype = "acwrite", swapfile = false, bufhidden = "wipe", filetype = "lvimhex", undolevels = -1 }) do
        vim.bo[buf][k] = v
    end
    if not opts.buf then
        api.nvim_win_set_buf(win, buf)
    end
    require("lvim-hex.highlights").setup()
    local ed = editor.new(store, buf, win)
    window_options(win)
    require("lvim-hex.keymaps").attach(buf, function()
        return editor.editors[buf]
    end, config.options.keys)
    api.nvim_create_autocmd("BufWriteCmd", {
        group = group,
        buffer = buf,
        callback = function(ev)
            local e = editor.editors[buf]
            if e then
                local target = ev.file
                e:save((target and not vim.startswith(target, "hex://")) and target or nil)
            end
        end,
    })
    -- the buffer is only a place to draw: whatever Neovim itself puts in it (a paste, a key not mapped) is drawn over at once
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        group = group,
        buffer = buf,
        callback = function()
            local e = editor.editors[buf]
            if not (e and e.drawn) then
                return
            end
            local from = e.drawn_first or 0
            local _, lines = pcall(api.nvim_buf_get_lines, buf, from, from + #(e.last_lines or {}), false)
            local count_ok = (not e.sparse) or api.nvim_buf_line_count(buf) == e:total_rows()
            if not count_ok or table.concat(lines or {}, "\n") ~= e.drawn or (not e.sparse and api.nvim_buf_line_count(buf) ~= #(e.last_lines or {})) then
                e.last_lines = nil -- the buffer is not what was drawn: write every row again, not just the ones that changed
                e:redraw()
            end
        end,
    })
    api.nvim_create_autocmd("BufWipeout", {
        group = group,
        buffer = buf,
        callback = function()
            local e = editor.editors[buf]
            if e then
                e:close()
            end
        end,
    })
    -- the buffer leaves its window (`:LvimHex stop`, another buffer): the bar over the window's last row goes with it
    api.nvim_create_autocmd({ "BufWinLeave", "BufHidden" }, {
        group = group,
        buffer = buf,
        callback = function()
            local e = editor.editors[buf]
            if e then
                e:hide_bar()
            end
        end,
    })
    api.nvim_create_autocmd("BufWinEnter", {
        group = group,
        buffer = buf,
        callback = function()
            local e = editor.editors[buf]
            if e then
                e.win = api.nvim_get_current_win()
                window_options(e.win)
                e:redraw()
                vim.schedule(function()
                    if editor.editors[buf] then
                        editor.editors[buf]:redraw()
                    end
                end)
            end
        end,
    })
    ed:redraw()
    vim.schedule(function()
        if editor.editors[buf] then
            editor.editors[buf]:redraw()
        end
    end)
    if config.options.inspector then
        ed:toggle_inspector()
    end
    return ed
end

--- Leave the hex editor: the file of the current hex buffer opens as text again, in the same window.
---@param force? boolean  drop unsaved changes
function M.stop(force)
    local ed = editor_of()
    if not ed or not ed.path then
        vim.notify("lvim-hex: not a hex buffer", vim.log.levels.WARN)
        return
    end
    if ed.store:dirty() and not force then
        vim.notify("lvim-hex: unsaved changes (:w first, or :LvimHex! stop drops them)", vim.log.levels.WARN)
        return
    end
    local path, buf = ed.path, api.nvim_get_current_buf()
    vim.bo[buf].modified = false
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    pcall(api.nvim_buf_delete, buf, { force = true })
end

M.text = M.stop

--- Is the current buffer the hex editor?
---@return boolean
function M.active()
    return editor_of() ~= nil
end

--- `:LvimHex` without an argument or `start`: the file of this buffer becomes the hex editor; in the hex editor `toggle` leaves it.
function M.toggle(force)
    if M.active() then
        M.stop(force)
    else
        M.open(nil, { force = force })
    end
end

local FORMATS = { "hex", "ascii", "c", "base64", "bin", "escaped" }

--- The user commands (defined from plugin/, so they are there before `setup`).
function M.register_commands()
    local function need()
        local ed = editor_of()
        if not ed then
            vim.notify("lvim-hex: not a hex buffer (:LvimHex opens one)", vim.log.levels.WARN)
        end
        return ed
    end
    local cmd = api.nvim_create_user_command
    cmd("LvimHex", function(o)
        local sub, rest = o.args:match("^(%S+)%s*(.*)$")
        if sub == "start" then
            if M.active() then
                vim.notify("lvim-hex: already the hex editor (:LvimHex stop leaves it)", vim.log.levels.INFO)
            else
                M.open(rest ~= "" and rest or nil, { force = o.bang })
            end
        elseif sub == "stop" then
            M.stop(o.bang)
        elseif sub == "toggle" then
            M.toggle(o.bang)
        elseif sub == "open" then
            M.open(rest ~= "" and rest or nil, { force = o.bang })
        else
            M.open(o.args ~= "" and o.args or nil, { force = o.bang }) -- a bare file name opens it too
        end
    end, {
        nargs = "*",
        bang = true,
        complete = function(lead, line)
            local words = vim.split(line, "%s+", { trimempty = true })
            if #words <= 1 or (#words == 2 and not line:match("%s$")) then
                return vim.tbl_filter(function(w)
                    return vim.startswith(w, lead)
                end, { "start", "stop", "toggle", "open" })
            end
            return vim.fn.getcompletion(lead, "file")
        end,
        desc = "The hex editor: start (this buffer's file) / stop / toggle / open {file}",
    })
    cmd("LvimHexText", function(o)
        M.stop(o.bang)
    end, { bang = true, desc = "Leave the hex editor (the same as :LvimHex stop)" })
    cmd("LvimHexGoto", function(o)
        local ed = need()
        if ed then
            ed:goto_prompt(o.args ~= "" and o.args or nil)
        end
    end, { nargs = "?", desc = "Go to an offset (0x1f4, 500, +16, 50%, $)" })
    cmd("LvimHexSearch", function(o)
        local ed = need()
        if ed and ed:set_pattern(o.args, ed.pane == "ascii" and "text" or "hex") then
            ed:search_next(1)
        end
    end, { nargs = 1, desc = 'Search: hex (7f 45 ?? 46), "text", u16:513, f32:1.5' })
    cmd("LvimHexReplace", function(o)
        local ed = need()
        if not ed then
            return
        end
        local find, repl = o.args:match("^(.-)%s+/%s+(.*)$")
        if not find then
            vim.notify("lvim-hex: :LvimHexReplace {find} / {replacement}", vim.log.levels.WARN)
            return
        end
        ed:replace_all(find, repl, ed.pane == "ascii" and "text" or "hex")
    end, { nargs = "+", desc = "Replace every match: {find} / {replacement}" })
    cmd("LvimHexYank", function(o)
        local ed = need()
        if ed then
            ed:yank_as(o.args ~= "" and o.args or "hex")
        end
    end, {
        nargs = "?",
        complete = function()
            return FORMATS
        end,
        desc = "Yank the selection (or the byte) as text: hex, ascii, c, base64, bin, escaped",
    })
    cmd("LvimHexFill", function(o)
        local ed = need()
        local n = tonumber((o.args:gsub("^0[xX]", "")), 16)
        if ed and n and n >= 0 and n < 256 then
            ed:fill(n)
        end
    end, { nargs = 1, desc = "Fill the selection with a byte (hex)" })
    cmd("LvimHexWidth", function(o)
        local ed = need()
        if ed then
            ed:set_width(tonumber(o.args))
        end
    end, { nargs = "?", desc = "Bytes in a row (cycles 8, 16, 24, 32 without a number)" })
    cmd("LvimHexInspector", function()
        local ed = need()
        if ed then
            ed:toggle_inspector()
        end
    end, { desc = "Show / hide the value inspector" })
end

--- Set the plugin up.
---@param opts? LvimHexConfig
function M.setup(opts)
    config.setup(opts)
    M.register_commands()
    api.nvim_clear_autocmds({ group = group })
    api.nvim_create_autocmd({ "VimResized", "WinResized" }, { group = group, callback = redraw_visible })
    -- a bar set on the window (lvim-hud's winbar, after the editor drew) takes a text row from it: the rows and the bar over the last one
    -- are laid out again
    api.nvim_create_autocmd("OptionSet", {
        group = group,
        pattern = { "winbar", "laststatus", "cmdheight", "showtabline" },
        callback = function()
            vim.schedule(redraw_visible)
        end,
    })
    api.nvim_create_autocmd("ColorScheme", {
        group = group,
        callback = function()
            require("lvim-hex.highlights").setup()
        end,
    })
    if config.options.detect_binary then
        api.nvim_create_autocmd("BufReadPost", {
            group = group,
            callback = function(ev)
                if vim.bo[ev.buf].buftype ~= "" or vim.startswith(ev.file, "hex://") then
                    return
                end
                local path = vim.fn.fnamemodify(ev.file, ":p")
                local ext = path:match("%.([^./]+)$")
                if ext and vim.tbl_contains(config.options.detect_skip, ext:lower()) then
                    return -- a picture or a document: its viewer opens it
                end
                local st = vim.uv.fs_stat(path)
                if not st or st.type ~= "file" or st.size == 0 or st.size > config.options.detect_max then
                    return
                end
                local fd = vim.uv.fs_open(path, "r", 438)
                if not fd then
                    return
                end
                local head = vim.uv.fs_read(fd, 8192, 0) or ""
                vim.uv.fs_close(fd)
                if not head:find("\0", 1, true) then
                    return
                end
                -- the text buffer that was read gives way to the hex one, in the same window
                vim.schedule(function()
                    if not api.nvim_buf_is_valid(ev.buf) then
                        return
                    end
                    local wins = vim.fn.win_findbuf(ev.buf)
                    if #wins > 0 then
                        api.nvim_set_current_win(wins[1])
                    end
                    if M.open(path, { force = true }) then
                        pcall(api.nvim_buf_delete, ev.buf, { force = true })
                    end
                end)
            end,
        })
    end
    if #config.options.auto > 0 then
        api.nvim_create_autocmd("BufReadCmd", {
            group = group,
            pattern = config.options.auto,
            callback = function(ev)
                M.open(ev.file, { buf = ev.buf })
            end,
        })
    end
end

return M
