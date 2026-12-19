-- C/C++ on top of LazyVim's `lang.clangd` extra (clangd, clangd_extensions, codelldb).
-- Toolchain selection and single-file build/run/debug live in lua/config/cpp.lua.
local brew = vim.env.HOMEBREW_PREFIX or "/opt/homebrew"
local brew_clangd = brew .. "/opt/llvm/bin/clangd"

return {
  {
    "neovim/nvim-lspconfig",
    opts = function(_, opts)
      local clangd = opts.servers.clangd
      if not clangd then
        return
      end
      -- Homebrew's clangd matches Homebrew Clang, so the newest standards are understood.
      if vim.fn.executable(brew_clangd) == 1 then
        clangd.cmd[1] = brew_clangd
      end
      -- Let clangd ask Homebrew GCC for its system include paths (libstdc++). clangd matches the
      -- resolved path, so include the Cellar location the /opt/homebrew/bin symlinks point to.
      clangd.cmd[#clangd.cmd + 1] = "--query-driver="
        .. table.concat({ brew .. "/bin/g*-*", brew .. "/Cellar/gcc/*/bin/g*-*" }, ",")
      -- Prefer the Homebrew build of clangd over a Mason one.
      clangd.mason = false
    end,
  },
  {
    "p00f/clangd_extensions.nvim",
    opts = {
      symbol_info = { border = require("config.popup").border() },
      memory_usage = { border = require("config.popup").border() },
    },
    init = function()
      require("config.cpp").setup()
    end,
  },
  {
    "nvim-treesitter/nvim-treesitter",
    opts = { ensure_installed = { "c", "cpp" } },
  },
}
