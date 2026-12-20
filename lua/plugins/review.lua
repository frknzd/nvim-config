-- Pi checkpoint + automatic per-turn review tab (<leader>r).
return {
  {
    dir = vim.fn.stdpath("config") .. "/lua/review",
    name = "pi-review",
    event = "VeryLazy",
    config = function()
      require("review").setup()
    end,
    keys = {
      { "<leader>rr", function() require("review").open_latest() end, desc = "Open Latest Pi Review" },
      { "<leader>rl", function() require("review").pick() end, desc = "List Pending Pi Reviews" },
      { "<leader>rs", function() require("review").status() end, desc = "Pi Review Status" },
    },
  },
  {
    "folke/which-key.nvim",
    opts = {
      spec = {
        { "<leader>r", group = "review", mode = "n" },
      },
    },
  },
}
