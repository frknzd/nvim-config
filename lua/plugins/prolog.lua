-- Treat .pl files as Prolog instead of Perl
vim.filetype.add({
  extension = {
    pl = "prolog",
  },
})

return {
  {
    url = "https://codeberg.org/foxy/tree-sitter-prolog.git",
    name = "tree-sitter-prolog",
    lazy = true,
  },
  {
    "nvim-treesitter/nvim-treesitter",
    init = function()
      vim.api.nvim_create_autocmd("User", {
        pattern = "TSUpdate",
        callback = function()
          require("nvim-treesitter.parsers").prolog = {
            install_info = {
              path = require("lazy.core.config").plugins["tree-sitter-prolog"].dir,
              location = "grammars/prolog",
              queries = "grammars/prolog/queries",
            },
          }
        end,
      })
    end,
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      if not vim.tbl_contains(opts.ensure_installed, "prolog") then
        table.insert(opts.ensure_installed, "prolog")
      end
    end,
  },
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        prolog_ls = {
          mason = false,
          -- Load a sidecar that makes lsp_server analyse the unsaved buffer
          -- (symbols, definitions, diagnostics) instead of the file on disk.
          cmd = {
            "swipl",
            "-g",
            "use_module(library(lsp_server)).",
            "-g",
            "use_module('" .. vim.fn.stdpath("config") .. "/prolog/lsp_live.pl').",
            "-g",
            "lsp_server:main",
            "-t",
            "halt",
            "--",
            "stdio",
          },
          root_markers = { "pack.pl", ".git" },
        },
      },
    },
  },
}
