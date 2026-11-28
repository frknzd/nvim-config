local capabilities = {
  textDocument = {
    completion = {
      completionItem = { snippetSupport = false },
    },
  },
}

return {
  -- Ask every language server for plain-text completions, not placeholders.
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        ["*"] = { capabilities = capabilities },
        lua_ls = { settings = { Lua = { completion = { callSnippet = "Disable" } } } },
      },
    },
  },
  -- Java starts its client separately and supplies its own capabilities.
  {
    "mfussenegger/nvim-jdtls",
    opts = { jdtls = { capabilities = capabilities } },
  },
  {
    "mrcjkb/rustaceanvim",
    opts = {
      server = {
        default_settings = {
          ["rust-analyzer"] = {
            completion = { callable = { snippets = "none" } },
          },
        },
      },
    },
  },
  { "rafamadriz/friendly-snippets", enabled = false },
  -- The Haskell extra otherwise installs LuaSnip, but Blink uses native snippets.
  { "mrcjkb/haskell-snippets.nvim", enabled = false },
  {
    "saghen/blink.cmp",
    opts = function(_, opts)
      -- LazyVim extends this list; replace it after merging to remove snippets.
      opts.sources.default = { "lsp", "path", "buffer" }
      return vim.tbl_deep_extend("force", opts, {
        keymap = {
          ["<CR>"] = { "fallback" },
          ["<Tab>"] = { "fallback" },
          ["<S-Tab>"] = { "fallback" },
          ["<C-y>"] = { "select_and_accept" },
          ["<C-e>"] = { "cancel", "fallback" },
        },
        completion = {
          list = { selection = { preselect = false, auto_insert = false } },
          accept = { auto_brackets = { enabled = false } },
        },
        sources = {
          providers = {
            snippets = {
              opts = {
                friendly_snippets = false,
              },
            },
          },
        },
      })
    end,
  },
}
