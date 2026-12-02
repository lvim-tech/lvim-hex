# lvim-hex

A full hex editor for Neovim. The file is never read whole: it is read by pieces (`pread`), the edits live in a **piece table**, and a save
streams the pieces into a temp file beside the file and renames it — so a 1 GiB file opens at once, `G` is instant, a search over it takes
a fraction of a second, and an insert or a delete in the middle costs nothing. Undo and redo are unlimited (up to 1000 steps).

```
 firmware.bin  │  0x7 (7) / 0x3E (62)  │  NORMAL  │  HEX  │  LE
00000000  48 65 6c 6c 6f 41 ff 2c  20 68 65 78 20 65 64 69  |HelloA., hex edi|
00000010  74 6f 72 21 20 30 31 32  33 34 35 36 37 38 39 20  |tor! 0123456789 |
```

- **Two panes** (`<Tab>`): the hex and the characters. Type in either.
- **Insert** (`i`, `a`, `I`, `A`) makes new bytes, **replace** (`R`) goes over the old ones nibble by nibble, `r` replaces one byte.
- **Visual** selection (`v`, `V`, the mouse), then yank, delete, fill, invert, XOR, reverse.
- **Search** hex with wildcards (`7f 45 ?? 46`), strings (`"ELF"`), typed numbers (`u16:513`, `be:u32:1`, `f32:1.5`); `n` / `N`, `*`.
  **Replace all** with a pattern of another length.
- **Inspector** (`gi`): the bytes under the cursor as u8…u64, i8…i64, f32, f64, binary, octal, UTF-8, Unix time, colour; `ge` flips the order.
- Marks, go to an offset (`0x1f4`, `500`, `+16`, `50%`, `$`), 8 / 16 / 24 / 32 bytes a row, upper / lower case.
- Changed bytes are marked until they are saved; `:w`, `:w other`, `:wq`, `:q` (it refuses with unsaved changes) are Vim's own.
- Yank as text: hex, ASCII, a C array, base64, binary, `\x..` escapes — and paste hex text from the clipboard.

## Install

Requires [`lvim-utils`](https://github.com/lvim-tech/lvim-utils). lazy.nvim / lvim-pack style, nothing to build:

```lua
{ "lvim-tech/lvim-hex", dependencies = { "lvim-tech/lvim-utils" }, cmd = "LvimHex", opts = {} }
```

lvim-pack installs the required plugin by itself (from `lua/lvim-hex/pack.lua`); other managers need the `dependencies` entry.

`opts` (all optional):

```lua
require("lvim-hex").setup({
    bytes_per_row = 16,    -- 8, 16, 24, 32 …
    split = 8,             -- a wider gap after this many bytes (0: none)
    uppercase = false,     -- A–F
    big_endian = false,    -- the inspector's default order
    scrolloff = 3,
    inspector = false,     -- the inspector float is on when a file opens
    backup = false,        -- keep `file~` when saving
    auto = {},             -- file patterns opened as hex: { "*.bin", "*.exe", "*.o" }
    detect_binary = false, -- `nvim file.bin`: a file with a NUL byte in its first 8 KiB opens as hex (up to `detect_max`, 64 MiB)
    detect_skip = { "png", "jpg", "pdf", "mp4" … }, -- extensions `detect_binary` leaves to their viewers (`:LvimHex` still opens them)
    full_rows = 1000000,   -- up to this many rows (16 MiB) the buffer has a line per row: `line('.')`, `line('$')`, `%P` read the place in the FILE
    bar = "bottom",         -- the bar: over the window's last row ("bottom"), in its winbar ("top"), or false
    mouse = true,
    keys = {},             -- by action name: { delete = "X" } moves a key, { undo = false } removes it
})
```

Highlights (`LvimHexNull`, `Print`, `Space`, `High`, `Control`, `Offset`, `OffsetCurrent`, `Changed`, `Search`, `Visual`, `Mark`, `Cursor`,
`CursorAlt`) link to standard groups, and take the live palette of `lvim-utils`.

## Commands

| Command | |
|---|---|
| `:LvimHex start` | this buffer's file becomes the hex editor (`!`: even with unsaved changes in the text buffer: the file as it is on disk) |
| `:LvimHex stop` | back to the text, in the same window (refuses with unsaved changes; `!` drops them) |
| `:LvimHex toggle` | start or stop |
| `:LvimHex open {file}` or `:LvimHex {file}` | open a file as bytes |
| `:LvimHexText` | the same as `stop` |
| `:LvimHexGoto {offset}` | `0x1f4`, `500`, `+16`, `-0x10`, `50%`, `$` |
| `:LvimHexSearch {pattern}` | hex `7f 45 ?? 46`, `"text"`, `u16:513` |
| `:LvimHexReplace {find} / {replacement}` | every match, one undo step |
| `:LvimHexYank [hex\|ascii\|c\|base64\|bin\|escaped]` | the selection (or the byte) as text, into `"` and `+` |
| `:LvimHexFill {byte}` | the selection with a byte |
| `:LvimHexWidth [n]` | bytes in a row |
| `:LvimHexInspector` | the value inspector |

## Keys

Movement (counts work): `h l j k` · arrows · `w` / `b` (4 bytes) · `0` / `$` (row) · `gg` / `G` · `go` or `{n}go` (offset) ·
`<C-f>` `<C-b>` `<C-d>` `<C-u>` `<C-e>` `<C-y>` · the wheel · `zt zz zb` · `<Tab>` (pane).

Typing: `i` `a` `I` `A` (insert) · `R` (replace) · `r` (one byte) · `<Esc>` · in the hex pane the digits `0-9a-f`, in the ASCII pane
any character · `<BS>`. A whole typing is one undo step.

Editing: `x` `X` `dd` · `y` (`yy`) `gy{h a c b B e}` (as text) · `p` `P` `gp` (paste after / before / over) · `u` `<C-r>` ·
`v` `V` `o` (selection) · `f` (fill) · `~` (invert) · `gx` (XOR) · `gR` (reverse).

Search and marks: `/` `?` `n` `N` `*` · `m{a-z}` `'{a-z}`.

Save: `:w` (the file), `:w {other}` (save as), `:wq` / `:x` / `ZZ`. A key for it is yours to choose (`keys = { save = "<C-s>" }`, also while typing): there is none by default, so a `<C-s>` of your own keeps working in the editor. `:q` refuses while there are unsaved changes, `:q!` drops them.

View: `gi` (inspector) · `ge` (endian) · `gW` (width) · `gu` (case).

## Limits and notes

- **The ruler and scrollbars of your statusline** read the buffer: up to `full_rows` rows (16 MiB) the buffer has a line for every row of the file
  (the ones out of view empty), so `%l/%L`, `%P` and a scrollbar are the place in the FILE. A bigger file keeps only the rows that show (its
  position is in the bar above, offset and percent).
- It edits bytes, it does not interpret formats (no ELF / PNG structure) and does not disassemble.
- A file changed by another program while it is open is not followed; reopen it.
- Typing in the ASCII pane writes one byte per key: for a character that is not ASCII, type its bytes in the hex pane.
- Tests: `make test` (headless Neovim, no framework).

## Licence

MIT.
