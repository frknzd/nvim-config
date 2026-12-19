-- Loaded by LazyVim before plugins. Defaults:
-- https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
vim.g.autoformat = false
require("config.popup").setup()

require("config.conjure").setup()
require("config.jar_uri").setup() -- go-to-definition into jars (clojure-lsp)

-- Write in place instead of rename+create. Otherwise a floating terminal
-- (tail -f, a file watcher, cat of an already-open fd) keeps the old inode.
vim.opt.backupcopy = "yes"
