-- rdbg's contextual hint row lives in the global lualine statusline while a
-- debugger pane is focused (rdbg.statusline), instead of racing lualine's
-- per-refresh writes. `config` runs after every spec's opts are merged, so
-- the hint replaces exactly the components configured elsewhere.
return {
  {
    "nvim-lualine/lualine.nvim",
    config = function(_, opts)
      require("lualine").setup(require("rdbg.statusline").lualine(opts))
    end,
  },
}
