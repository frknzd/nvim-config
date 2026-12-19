-- Side panels open on the right instead of at the bottom. Related: the debugger panel
-- (plugins/dap.lua), rustaceanvim's runner terminal (plugins/rust.lua) and splitasm (plugins/asm.lua).
local function right_width()
  return math.max(60, math.floor(vim.o.columns * 0.38))
end

-- LazyVim's terminal keys, with a right split. Only these calls change: setting a default position
-- for all Snacks terminals would also turn lazygit (a Snacks terminal) into a split.
local function terminal(cwd)
  return { cwd = cwd, win = { position = "right", width = right_width() } }
end

return {
  {
    "folke/snacks.nvim",
    keys = {
      {
        "<leader>fT",
        function()
          Snacks.terminal(nil, terminal())
        end,
        desc = "Terminal (cwd)",
      },
      {
        "<leader>ft",
        function()
          Snacks.terminal(nil, terminal(LazyVim.root()))
        end,
        desc = "Terminal (Root Dir)",
      },
      {
        "<c-/>",
        function()
          Snacks.terminal.focus(nil, terminal(LazyVim.root()))
        end,
        mode = { "n", "t" },
        desc = "Terminal (Root Dir)",
      },
      {
        "<c-_>",
        function()
          Snacks.terminal.focus(nil, terminal(LazyVim.root()))
        end,
        mode = { "n", "t" },
        desc = "which_key_ignore",
      },
    },
  },

  {
    "nvim-neotest/neotest",
    optional = true,
    opts = {
      -- Neotest creates and resizes output floats with noautocmd, bypassing WinNew.
      floating = { border = require("config.popup").border() },
      output_panel = {
        open = function()
          vim.cmd("botright vsplit")
          vim.cmd("vertical resize " .. right_width())
        end,
      },
    },
  },
}
