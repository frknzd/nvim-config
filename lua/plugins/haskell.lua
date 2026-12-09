-- The Haskell extra makes mason install haskell-language-server (via ghcup) and
-- haskell-debug-adapter (via cabal). Neither tool is installed here, so mason
-- retried and failed on every start. HLS comes from Homebrew
-- (haskell-language-server-wrapper), which haskell-tools finds on PATH.
return {
  {
    "neovim/nvim-lspconfig",
    opts = { servers = { hls = { mason = false } } },
  },
  {
    "mason-org/mason.nvim",
    opts = function(_, opts)
      opts.ensure_installed = vim.tbl_filter(function(pkg)
        return pkg ~= "haskell-language-server" and pkg ~= "haskell-debug-adapter"
      end, opts.ensure_installed or {})
    end,
  },
}
