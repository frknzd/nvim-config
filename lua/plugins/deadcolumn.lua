-- Line-length hint: fades in the colorcolumn as the current line nears the limit,
-- turning red once past it. Purely visual -- no textwidth, no auto-wrapping.
return {
  {
    "Bekaboo/deadcolumn.nvim",
    event = "VeryLazy",
    -- deadcolumn only shows something when `colorcolumn` is set.
    init = function()
      vim.opt.colorcolumn = "100"
    end,
    -- Show in every mode, not just insert/replace (the default).
    opts = { modes = true },
  },
}
