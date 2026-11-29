return {
  {
    "mfussenegger/nvim-dap",
    keys = {
      {
        "<leader>dD",
        function()
          require("dap").clear_breakpoints()
        end,
        desc = "Clear All Breakpoints",
      },
    },
  },
}
