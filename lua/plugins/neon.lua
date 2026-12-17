return {
  {
    "neon",
    virtual = true,
    event = "VeryLazy",
    opts = { duration = 420, color = "#9ffff0" },
    config = function(_, opts)
      local neon = require("neon")
      neon.setup(opts)
      Snacks.toggle({
        name = "Typing Afterglow",
        get = neon.is_enabled,
        set = neon.set_enabled,
      }):map("<leader>uG")
    end,
  },
}
