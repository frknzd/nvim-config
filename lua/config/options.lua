-- Options are automatically loaded before lazy.nvim startup
-- Default options that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
-- Add any additional options here
vim.g.autoformat = false

require("config.conjure").setup()

-- Write in place instead of rename+create. Otherwise a floating terminal
-- (tail -f, a file watcher, cat of an already-open fd) keeps the old inode.
vim.opt.backupcopy = "yes"
