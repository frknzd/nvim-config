return {
  { "rafamadriz/friendly-snippets", enabled = false },
  -- The Haskell extra otherwise installs LuaSnip, but Blink uses native snippets.
  { "mrcjkb/haskell-snippets.nvim", enabled = false },
  {
    "saghen/blink.cmp",
    opts = {
      sources = {
        providers = {
          snippets = {
            opts = {
              friendly_snippets = false,
            },
          },
        },
      },
    },
  },
}
