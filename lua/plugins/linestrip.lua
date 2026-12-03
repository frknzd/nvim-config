-- Line-length strip at column 101 (see lua/linestrip/init.lua). Lives in this config, so the spec
-- is virtual: nothing to install. The scrollbar marks are wired up in satellite.lua.
return {
  {
    "linestrip",
    virtual = true,
    event = "VeryLazy",
    opts = { limit = 100 },
    config = function(_, opts)
      local linestrip = require("linestrip")
      linestrip.setup(opts)
      Snacks.toggle({
        name = "Line Length Strip",
        get = linestrip.is_enabled,
        set = linestrip.set_enabled,
      }):map("<leader>u|")
    end,
  },
}
