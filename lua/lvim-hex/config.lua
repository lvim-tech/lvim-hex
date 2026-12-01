--- lvim-hex.config: the defaults, and what `setup()` changes.
---@module "lvim-hex.config"

---@class LvimHexConfig
---@field bytes_per_row integer      bytes in a row (8, 16, 24, 32 …)
---@field split integer              a wider gap after this many bytes (0: none)
---@field uppercase boolean          A–F instead of a–f
---@field offset_digits integer      digits of the offset column (grows when the file needs more)
---@field big_endian boolean         the inspector reads multi-byte values big endian
---@field scrolloff integer          rows kept between the cursor and the window's edge
---@field inspector boolean          the inspector float is on when a file opens
---@field backup boolean             `file~` is kept beside the file when it is saved
---@field detect_binary boolean      a file with a NUL byte in its first 8 KiB opens as hex when it is opened (`nvim file.bin`)
---@field detect_max integer         ... only up to this many bytes (a bigger file is read as text first: use `auto` or `:LvimHex`)
---@field detect_skip string[]      extensions that `detect_binary` leaves alone (pictures, documents: a viewer opens them) — `:LvimHex` still opens them
---@field full_rows integer          up to this many rows (16 bytes each: 16 MiB) the buffer has a line for every row, so `line(\".\")`, `line(\"$\")` and `%P` in a statusline are the place in the file; a bigger file keeps only the rows that show
---@field bar "bottom"|"top"|false     where the bar with the position, the mode and the rest is: over the window's last row, in its winbar, or off
---@field auto string[]              file patterns opened as hex (`{ "*.bin", "*.exe" }`); empty: only `:LvimHex`
---@field keys table<string, string|false> the keys of the editor, by action (false: off)
---@field mouse boolean              click puts the cursor, drag selects
---@field ascii_dot string           the character for a byte that does not print
local M = {}

---@type LvimHexConfig
M.defaults = {
    bytes_per_row = 16,
    split = 8,
    uppercase = false,
    offset_digits = 8,
    big_endian = false,
    scrolloff = 3,
    inspector = false,
    backup = false,
    auto = {},
    bar = "bottom",
    full_rows = 1000000,
    detect_binary = false,
    detect_skip = { "png", "jpg", "jpeg", "gif", "webp", "bmp", "ico", "avif", "tif", "tiff", "heic", "svg", "pdf", "mp4", "mkv", "webm", "mp3", "flac", "ogg", "wav" },
    detect_max = 64 * 1024 * 1024,
    mouse = true,
    ascii_dot = ".",
    keys = {},
}

---@type LvimHexConfig
M.options = vim.deepcopy(M.defaults)

---@param opts? table
function M.setup(opts)
    M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
    local o = M.options
    o.bytes_per_row = math.max(1, math.floor(tonumber(o.bytes_per_row) or 16))
    o.split = math.max(0, math.floor(tonumber(o.split) or 0))
    if o.ascii_dot == "" then
        o.ascii_dot = "."
    end
end

return M
