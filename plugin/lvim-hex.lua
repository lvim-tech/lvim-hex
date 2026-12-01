if vim.g.loaded_lvim_hex then
    return
end
vim.g.loaded_lvim_hex = true
require("lvim-hex").register_commands()
