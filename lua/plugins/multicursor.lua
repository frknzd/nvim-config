-- Native multicursor (:h mcursor, Neovim 0.13+): keymaps in lua/mcursor, and lua/termcursors to
-- draw the cursors as real kitty cursors inside tmux (outside tmux Neovim's TUI does it itself).
return {
  {
    "mcursor",
    virtual = true,
    event = "VeryLazy",
    config = function()
      require("mcursor").setup()
      require("termcursors").setup()
    end,
  },
  {
    "folke/which-key.nvim",
    opts = { spec = { { "<leader>m", group = "multicursor", mode = { "n", "x" } } } },
  },
}
