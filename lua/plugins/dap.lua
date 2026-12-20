return {
  { "rcarriga/nvim-dap-ui", enabled = false },
  {
    "mfussenegger/nvim-dap",
    -- Lazy resolves opts before running dap.core's config. Install the listeners here
    -- so the first session works even when rustaceanvim loads dap without a keypress.
    opts = function()
      require("rdbg").setup()
      -- js-debug needs __workspaceFolder/outFiles for pre-launch TS breakpoints.
      require("rdbg.jsdebug").install()
      require("config.clojure_dap").setup()
    end,
    keys = function(_, keys)
      for _, spec in ipairs(require("rdbg").keys()) do
        spec.id = nil -- internal action id, not a vim.keymap.set option
        keys[#keys + 1] = spec
      end
    end,
  },
  {
    "nvim-treesitter/nvim-treesitter",
    opts = { ensure_installed = { "disassembly" } },
  },
}
