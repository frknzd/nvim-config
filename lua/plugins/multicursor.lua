-- Native multicursor (:h mcursor, Neovim 0.13+): keymaps in lua/mcursor, and lua/termcursors to
-- draw the cursors as real kitty cursors inside tmux (outside tmux Neovim's TUI does it itself).
return {
  {
    "mcursor",
    virtual = true,
    event = "VeryLazy",
    config = function()
      local mcursor = require("mcursor")
      mcursor.setup()
      require("termcursors").setup({ group = mcursor.group })
    end,
  },
  {
    -- Selecting a completion item previews it in the text (auto_insert). With multicursors that
    -- preview is mirrored to every cursor and then the accepted item is mirrored again, doubling
    -- it; so with cursors the item is only inserted on accept.
    "saghen/blink.cmp",
    optional = true,
    opts = {
      completion = {
        list = {
          selection = {
            auto_insert = function()
              return not require("mcursor").active()
            end,
          },
        },
      },
    },
  },
  {
    "folke/which-key.nvim",
    opts = { spec = { { "<leader>m", group = "multicursor", mode = { "n", "x" } } } },
  },
}
