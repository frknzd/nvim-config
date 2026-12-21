-- Ocular mode: dim code by its relation to the scope under the cursor (see lua/ocular/init.lua).
-- Lives in this config, so the spec is virtual: nothing to install.
return {
  {
    "ocular",
    virtual = true,
    event = "VeryLazy",
    opts = {},
    config = function(_, opts)
      local ocular = require("ocular")
      ocular.setup(opts)
      Snacks.toggle({
        name = "Ocular Mode",
        get = ocular.is_enabled,
        set = ocular.set_enabled,
      }):map("<leader>uo")
      Snacks.toggle({
        name = "Ocular Lens",
        get = ocular.is_lens,
        set = ocular.set_lens,
      }):map("<leader>uO")
    end,
  },
}
