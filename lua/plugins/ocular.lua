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

  -- Statusline: index spinner / progress while ocular is on (hidden otherwise).
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}
      table.insert(opts.sections.lualine_x, 1, {
        function()
          -- Plain text in, statusline out: "37%" must become "37%%".
          return (require("ocular").status():gsub("%%", "%%%%"))
        end,
        cond = function()
          return package.loaded.ocular ~= nil and require("ocular").is_enabled()
        end,
        color = function()
          return { fg = require("groove.palette").fg_muted }
        end,
      })
    end,
  },
}
