--- lvim-hex.highlights: the groups of the editor. Every group has a default that links to a standard one, so any colorscheme gives
--- it colours; with the lvim colorscheme's palette (lvim-utils) the bytes take its colours.
---@module "lvim-hex.highlights"

local M = {}

local LINKS = {
    LvimHexOffset = "LineNr",
    LvimHexOffsetCurrent = "CursorLineNr",
    LvimHexNull = "Comment",
    LvimHexPrint = "String",
    LvimHexSpace = "Special",
    LvimHexHigh = "Number",
    LvimHexControl = "Constant",
    LvimHexChanged = "DiffText",
    LvimHexSearch = "Search",
    LvimHexVisual = "Visual",
    LvimHexMark = "Todo",
    LvimHexCursor = "Cursor",
    LvimHexCursorAlt = "CursorColumn",
    LvimHexCursorInsert = "DiffAdd",
    LvimHexCursorAltInsert = "DiffAdd",
    LvimHexCursorReplace = "DiffDelete",
    LvimHexCursorAltReplace = "DiffDelete",
    -- the bar over the editor: the bar itself and its chips (the file, the position, the mode, the pane, the byte order, the selection, the search)
    LvimHexBar = "TabLineFill",
    LvimHexBarFile = "TabLineSel",
    LvimHexBarDirty = "WarningMsg",
    LvimHexBarPos = "TabLine",
    LvimHexBarNormal = "DiffAdd",
    LvimHexBarVisual = "Visual",
    LvimHexBarInsert = "DiffChange",
    LvimHexBarReplace = "DiffDelete",
    LvimHexBarPane = "PmenuSel",
    LvimHexBarOrder = "TabLine",
    LvimHexBarSel = "Search",
    LvimHexBarSearch = "IncSearch",
}

local done = false

--- The defaults, as links to standard groups: they only apply to a group nothing else defined (the palette's, a colorscheme's, the user's).
local function link_defaults()
    for group, link in pairs(LINKS) do
        vim.api.nvim_set_hl(0, group, { link = link, default = true })
    end
end


function M.setup()
    if done then
        return
    end
    done = true
    local ok, hl = pcall(require, "lvim-utils.highlight")
    if not ok or not hl.bind then
        link_defaults()
        return
    end
    hl.bind(function(c)
        local blend = hl.blend
        local function chip(color)
            return { fg = c.bg, bg = color, bold = true }
        end
        local function fg(k, fallback)
            return { fg = c[k] or c[fallback] or c.fg }
        end
        return {
            LvimHexNull = fg("comment"),
            LvimHexPrint = fg("green"),
            LvimHexSpace = fg("cyan", "blue"),
            LvimHexHigh = fg("orange", "yellow"),
            LvimHexControl = fg("red"),
            LvimHexChanged = { fg = c.yellow or c.fg, bold = true },
            LvimHexOffset = fg("comment"),
            LvimHexOffsetCurrent = { fg = c.blue or c.fg, bold = true },
            -- the cursor in insert (orange) and replace (red): the byte on the tint, the nibble or character being typed on the full colour
            LvimHexCursorInsert = chip(c.orange or c.yellow),
            LvimHexCursorAltInsert = { fg = c.orange or c.yellow, bg = blend(c.orange or c.yellow, c.bg, 0.3), bold = true },
            LvimHexCursorReplace = chip(c.red),
            LvimHexCursorAltReplace = { fg = c.red, bg = blend(c.red, c.bg, 0.3), bold = true },
            LvimHexMark = { fg = c.bg, bg = c.magenta or c.purple or c.blue },
            -- the bar: the blue at 0.2 over the background (as lvc's bar), and the chips in bold colours, the dark text on the bright colour
            LvimHexBar = { fg = c.blue, bg = blend(c.blue, c.bg, 0.2) },
            LvimHexBarFile = chip(c.blue),
            LvimHexBarDirty = chip(c.orange or c.yellow),
            LvimHexBarPos = { fg = c.yellow or c.fg, bg = blend(c.blue, c.bg, 0.2), bold = true },
            LvimHexBarNormal = chip(c.green),
            LvimHexBarVisual = chip(c.magenta or c.purple or c.blue),
            LvimHexBarInsert = chip(c.orange or c.yellow),
            LvimHexBarReplace = chip(c.red),
            LvimHexBarPane = chip(c.cyan or c.blue),
            LvimHexBarOrder = { fg = c.blue, bg = blend(c.blue, c.bg, 0.35), bold = true },
            LvimHexBarSel = chip(c.yellow),
            LvimHexBarSearch = chip(c.purple or c.magenta or c.blue),
        }
    end)
    link_defaults()
end
return M
