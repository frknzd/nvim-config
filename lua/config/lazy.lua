local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
  local lazyrepo = "https://github.com/folke/lazy.nvim.git"
  local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })
  if vim.v.shell_error ~= 0 then
    vim.api.nvim_echo({
      { "Failed to clone lazy.nvim:\n", "ErrorMsg" },
      { out, "WarningMsg" },
      { "\nPress any key to exit..." },
    }, true, {})
    vim.fn.getchar()
    os.exit(1)
  end
end
vim.opt.rtp:prepend(lazypath)

require("lazy").setup({
  spec = {
    { "LazyVim/LazyVim", import = "lazyvim.plugins" },
    { import = "plugins" },
  },
  defaults = {
    lazy = false, -- only LazyVim's own plugins are lazy by default
    version = false, -- track the latest commit (many plugins have stale releases)
  },
  ui = { border = require("config.popup").border() },
  install = { colorscheme = { "groove", "habamax" } },
  rocks = { enabled = false }, -- no plugin needs luarocks
  checker = { enabled = true, notify = false }, -- check for updates in the background, silently
  performance = {
    rtp = {
      disabled_plugins = {
        "gzip",
        "netrwPlugin", -- the Snacks explorer opens directories
        "tarPlugin",
        "tohtml",
        "tutor",
        "zipPlugin",
      },
    },
  },
})
