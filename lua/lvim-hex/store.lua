--- lvim-hex.store: the bytes of a file as a PIECE TABLE. The file is never read whole: its pieces point into the file (read with
--- `pread`, a few blocks cached) or into an append buffer that holds what was typed. An edit only cuts and joins the piece list, so
--- insert / delete / overwrite cost O(pieces) whatever the size of the file; undo / redo swap the piece list back (the lists are never
--- changed in place, so a snapshot is the list itself). Save streams the pieces into a temp file beside the target and renames it.
---@module "lvim-hex.store"

local uv = vim.uv or vim.loop

local BLOCK = 65536
local CACHE_MAX = 64

---@class LvimHexPiece
---@field [1] integer  source: 0 = the append buffer, n >= 1 = the n-th opened file
---@field [2] integer  start in the source
---@field [3] integer  length

---@class LvimHexState
---@field pieces LvimHexPiece[]
---@field len integer
---@field id integer

---@class LvimHexStore
---@field path string?
---@field srcs table<integer, { fd: integer, size: integer }>
---@field add string
---@field cur LvimHexState
---@field undo LvimHexState[]
---@field redo LvimHexState[]
---@field saved_id integer
---@field depth integer
---@field pushed boolean
---@field next_id integer
---@field nsrc integer
---@field cache table
---@field cache_n integer
local Store = {}
Store.__index = Store

local M = {}

--- A store over `path` (nil or a file that does not exist yet: empty).
---@param path string?
---@return LvimHexStore? store, string? err
function M.open(path)
    local self = setmetatable({
        path = path,
        srcs = {},
        add = "",
        undo = {},
        redo = {},
        depth = 0,
        pushed = false,
        next_id = 1,
        cache = {},
        cache_n = 0,
        nsrc = 0,
    }, Store)
    local pieces, len = {}, 0
    if path and uv.fs_stat(path) then
        local st = uv.fs_stat(path)
        if st.type ~= "file" then
            return nil, "not a regular file: " .. path
        end
        local fd, err = uv.fs_open(path, "r", 438)
        if not fd then
            return nil, err
        end
        self.nsrc = 1
        self.srcs[1] = { fd = fd, size = st.size }
        if st.size > 0 then
            pieces[1] = { 1, 0, st.size }
        end
        len = st.size
    end
    self.cur = { pieces = pieces, len = len, id = 0 }
    self.saved_id = 0
    return self
end

--- A store over bytes held in memory (tests, a scratch buffer).
---@param bytes string
---@return LvimHexStore
function M.from_string(bytes)
    local self = assert(M.open(nil))
    if #bytes > 0 then
        self.nsrc = 1
        self.srcs[1] = { mem = bytes, size = #bytes }
        self.cur = { pieces = { { 1, 0, #bytes } }, len = #bytes, id = 0 }
    end
    return self
end

function Store:len()
    return self.cur.len
end

function Store:dirty()
    return self.cur.id ~= self.saved_id
end

--- The bytes of one block of an opened file (cached).
---@param src integer
---@param block integer
---@return string
function Store:_block(src, block)
    local key = src * 4294967296 + block
    local hit = self.cache[key]
    if hit then
        return hit
    end
    if self.cache_n >= CACHE_MAX then
        self.cache, self.cache_n = {}, 0
    end
    local s = self.srcs[src]
    local want = math.min(BLOCK, s.size - block * BLOCK)
    local data = (want > 0 and uv.fs_read(s.fd, want, block * BLOCK)) or ""
    if #data < want then
        data = data .. string.rep("\0", want - #data) -- the file got shorter under us: keep the offsets stable
    end
    self.cache[key] = data
    self.cache_n = self.cache_n + 1
    return data
end

---@param src integer
---@param start integer  0-based
---@param n integer
---@return string
function Store:_source(src, start, n)
    if src == 0 then
        return self.add:sub(start + 1, start + n)
    end
    local mem = self.srcs[src].mem
    if mem then
        return mem:sub(start + 1, start + n)
    end
    local out, pos, left = {}, start, n
    while left > 0 do
        local block = math.floor(pos / BLOCK)
        local data = self:_block(src, block)
        local inside = pos - block * BLOCK
        local take = math.min(left, #data - inside)
        if take <= 0 then
            break
        end
        out[#out + 1] = data:sub(inside + 1, inside + take)
        pos, left = pos + take, left - take
    end
    return table.concat(out)
end

--- `n` bytes from `off` (0-based), fewer at the end of the data.
---@param off integer
---@param n integer
---@return string
function Store:read(off, n)
    local len = self.cur.len
    if off < 0 then
        n, off = n + off, 0
    end
    n = math.min(n, len - off)
    if n <= 0 then
        return ""
    end
    local out, pos = {}, 0
    for _, p in ipairs(self.cur.pieces) do
        local pe = pos + p[3]
        if pe > off then
            local from = math.max(off, pos)
            local to = math.min(off + n, pe)
            out[#out + 1] = self:_source(p[1], p[2] + (from - pos), to - from)
            if pe >= off + n then
                break
            end
        end
        pos = pe
    end
    return table.concat(out)
end

--- The byte at `off` (0-based) as a number, or nil past the end.
---@param off integer
---@return integer?
function Store:byte(off)
    local s = self:read(off, 1)
    return s ~= "" and s:byte() or nil
end

---@param pieces LvimHexPiece[]
---@return LvimHexPiece[]
local function merge(pieces)
    local out = {}
    for _, p in ipairs(pieces) do
        if p[3] > 0 then
            local last = out[#out]
            if last and last[1] == p[1] and last[2] + last[3] == p[2] then
                out[#out] = { last[1], last[2], last[3] + p[3] }
            else
                out[#out + 1] = p
            end
        end
    end
    return out
end

--- The pieces cut at `off`: the list and the index of the piece that STARTS at `off` (#list + 1 at the end).
---@param pieces LvimHexPiece[]
---@param off integer
---@return LvimHexPiece[], integer
local function cut(pieces, off)
    local out, pos, idx = {}, 0, nil
    for _, p in ipairs(pieces) do
        local pe = pos + p[3]
        if not idx and off > pos and off < pe then
            local a = off - pos
            out[#out + 1] = { p[1], p[2], a }
            out[#out + 1] = { p[1], p[2] + a, p[3] - a }
            idx = #out
        else
            out[#out + 1] = p
            if not idx and pos == off then
                idx = #out
            end
        end
        pos = pe
    end
    return out, idx or (#out + 1)
end

--- Take a new state: the old one goes to the undo list, unless a group already did that.
---@param pieces LvimHexPiece[]
---@param len integer
function Store:_commit(pieces, len)
    if self.depth == 0 or not self.pushed then
        self.undo[#self.undo + 1] = self.cur
        self.pushed = self.depth > 0
        if #self.undo > 1000 then
            table.remove(self.undo, 1)
        end
    end
    self.redo = {}
    self.cur = { pieces = merge(pieces), len = len, id = self.next_id }
    self.next_id = self.next_id + 1
end

--- Open a group: the edits until `finish` undo as one step (groups nest).
function Store:begin()
    self.depth = self.depth + 1
    if self.depth == 1 then
        self.pushed = false
    end
end

function Store:finish()
    self.depth = math.max(0, self.depth - 1)
    if self.depth == 0 then
        self.pushed = false
    end
end

--- Several edits that undo as one: `store:group(function() ... end)`.
---@param fn fun()
function Store:group(fn)
    self:begin()
    local ok, err = pcall(fn)
    self:finish()
    if not ok then
        error(err, 0)
    end
end

--- Put `bytes` in at `off` (0-based; `off` may be the end).
---@param off integer
---@param bytes string
function Store:insert(off, bytes)
    if bytes == "" then
        return
    end
    off = math.max(0, math.min(off, self.cur.len))
    local pieces, idx = cut(self.cur.pieces, off)
    local start = #self.add
    self.add = self.add .. bytes
    table.insert(pieces, idx, { 0, start, #bytes })
    self:_commit(pieces, self.cur.len + #bytes)
end

--- Remove `n` bytes from `off`.
---@param off integer
---@param n integer
---@return string removed
function Store:delete(off, n)
    off = math.max(0, off)
    n = math.min(n, self.cur.len - off)
    if n <= 0 then
        return ""
    end
    local removed = self:read(off, n)
    -- cutting at `off + n` can only split a piece at or after index `a`, so `a` stays right
    local pieces, a = cut(self.cur.pieces, off)
    local b
    pieces, b = cut(pieces, off + n)
    local out = {}
    for i, p in ipairs(pieces) do
        if i < a or i >= b then
            out[#out + 1] = p
        end
    end
    self:_commit(out, self.cur.len - n)
    return removed
end

--- Overwrite the bytes from `off` with `bytes` (the data grows when it runs past the end).
---@param off integer
---@param bytes string
function Store:replace(off, bytes)
    if bytes == "" then
        return
    end
    self:group(function()
        local over = math.max(0, math.min(#bytes, self.cur.len - off))
        if over > 0 then
            self:delete(off, over)
        end
        self:insert(off, bytes)
    end)
end

--- The ranges `[a, b)` of the bytes in `[off, off + n)` that were typed (they live in the append buffer), in the current offsets.
---@param off integer
---@param n integer
---@return integer[][]
function Store:changed(off, n)
    local out, pos = {}, 0
    for _, p in ipairs(self.cur.pieces) do
        local pe = pos + p[3]
        if pe > off and pos < off + n then
            if p[1] == 0 then
                out[#out + 1] = { math.max(pos, off), math.min(pe, off + n) }
            end
        end
        if pos >= off + n then
            break
        end
        pos = pe
    end
    return out
end

---@return boolean
function Store:undo_step()
    local prev = table.remove(self.undo)
    if not prev then
        return false
    end
    self.redo[#self.redo + 1] = self.cur
    self.cur = prev
    return true
end

---@return boolean
function Store:redo_step()
    local nxt = table.remove(self.redo)
    if not nxt then
        return false
    end
    self.undo[#self.undo + 1] = self.cur
    self.cur = nxt
    return true
end

--- Write the data to `path` (default: the file it was opened from): into a temp file beside it, flushed, then renamed over it.
---@param path string?
---@param opts? { backup: boolean? }
---@return boolean ok, string? err
function Store:save(path, opts)
    opts = opts or {}
    path = path or self.path
    if not path then
        return false, "no file name"
    end
    local tmp = path .. ".lvimhex-" .. uv.os_getpid() .. ".tmp"
    local fd, err = uv.fs_open(tmp, "w", 384)
    if not fd then
        return false, err
    end
    local ok, werr = pcall(function()
        local pos = 0
        local total = self.cur.len
        while pos < total do
            local chunk = self:read(pos, 1048576)
            if chunk == "" then
                error("short read at " .. pos)
            end
            assert(uv.fs_write(fd, chunk, pos))
            pos = pos + #chunk
        end
        assert(uv.fs_fsync(fd))
    end)
    uv.fs_close(fd)
    if not ok then
        uv.fs_unlink(tmp)
        return false, tostring(werr)
    end
    local st = uv.fs_stat(path)
    if st then
        pcall(uv.fs_chmod, tmp, st.mode % 4096)
        if opts.backup then
            pcall(uv.fs_copyfile, path, path .. "~")
        end
    end
    local rok, rerr = uv.fs_rename(tmp, path)
    if not rok then
        uv.fs_unlink(tmp)
        return false, rerr
    end
    -- the undo snapshots still read the old file: it stays open (its inode is alive while a descriptor holds it); the saved data
    -- becomes the new source
    local nfd = uv.fs_open(path, "r", 438)
    local size = uv.fs_stat(path).size
    local n = self.nsrc + 1
    self.nsrc = n
    self.srcs[n] = { fd = nfd, size = size }
    self.path = path
    self.cur = { pieces = size > 0 and { { n, 0, size } } or {}, len = size, id = self.next_id }
    self.next_id = self.next_id + 1
    self.saved_id = self.cur.id
    self.undo, self.redo = {}, {} -- (the old snapshots would keep every old file open for nothing)
    for i = 1, n - 1 do
        if self.srcs[i] then
            if self.srcs[i].fd then
                uv.fs_close(self.srcs[i].fd)
            end
            self.srcs[i] = nil
        end
    end
    self.add, self.cache, self.cache_n = "", {}, 0
    return true
end

function Store:close()
    for i, s in pairs(self.srcs) do
        if s.fd then
            pcall(uv.fs_close, s.fd)
        end
        self.srcs[i] = nil
    end
end

return M
