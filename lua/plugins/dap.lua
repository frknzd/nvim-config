-- Debugger UI: nvim-dap-view (one tabbed panel on the right) replaces LazyVim's nvim-dap-ui.
-- LazyVim's `dap.core` extra still provides nvim-dap, its <leader>d* keys and nvim-dap-virtual-text;
-- <leader>du / <leader>de / <leader>dr keep their dap-ui meaning (toggle UI / evaluate / REPL).

--- Tab label that stays readable in a narrow side panel: the selected tab shows its name, the
--- others only their key (press the key to switch). Wide panels show every name.
---@param id string
---@param name string
---@param key string
local function label(id, name, key)
  return function(width, current)
    return (current == id or width >= 120) and (name .. " " .. key) or key
  end
end

-- Tab keys are `g` + letter: dap-view's default single capitals (W, B, E, T, ...) shadow motions
-- in the panel. <Tab>/<S-Tab> cycle through the tabs.
local sections = {
  { "scopes", "Scopes", "gs" },
  { "watches", "Watches", "gw" },
  { "threads", "Threads", "gf" }, -- frames
  { "breakpoints", "Breakpoints", "gb" },
  { "exceptions", "Exceptions", "gx" },
  { "repl", "REPL", "gr" },
  { "console", "Console", "gc" },
  { "sessions", "Sessions", "gS" },
}

local base_sections = {}
for _, s in ipairs(sections) do
  base_sections[s[1]] = { label = label(s[1], s[2], s[3]), keymap = s[3] }
end

return {
  {
    "mfussenegger/nvim-dap",
    -- Loaded with nvim-dap so auto_toggle's listeners exist before the first session starts.
    dependencies = { "igorlfs/nvim-dap-view", "Jorenar/nvim-dap-disasm" },
    keys = {
      {
        "<leader>dD",
        function()
          require("dap").clear_breakpoints()
        end,
        desc = "Clear All Breakpoints",
      },
      {
        -- The REPL lives in the panel: show it, or close the panel if it is already showing.
        "<leader>dr",
        function()
          local dv, state = require("dap-view"), require("dap-view.state")
          if state.current_section == "repl" and state.winnr and vim.api.nvim_win_is_valid(state.winnr) then
            dv.close()
          else
            dv.jump_to_view("repl")
          end
        end,
        desc = "Toggle REPL",
      },
    },
  },

  { "rcarriga/nvim-dap-ui", enabled = false },

  {
    "igorlfs/nvim-dap-view",
    version = "1.*",
    keys = {
      {
        "<leader>du",
        function()
          require("dap-view").toggle()
        end,
        desc = "Dap View",
      },
      {
        "<leader>de",
        function()
          require("dap-view").hover()
        end,
        mode = { "n", "x" },
        desc = "Eval",
      },
    },
    opts = {
      winbar = {
        -- "console" as a section: program output shares the panel instead of a second window.
        sections = { "scopes", "watches", "threads", "breakpoints", "exceptions", "repl", "console", "disassembly" },
        default_section = "scopes",
        show_keymap_hints = false, -- the labels carry the keys
        base_sections = base_sections,
        controls = { enabled = true },
      },
      keymaps = {
        base = { next_view = "<Tab>", prev_view = "<S-Tab>" },
      },
      windows = {
        position = "right",
        size = function()
          return math.max(60, math.floor(vim.o.columns * 0.38))
        end,
      },
      -- Open when a session starts, close when the last one ends (what LazyVim did for dap-ui).
      auto_toggle = true,
    },
    config = function(_, opts)
      require("dap-view").setup(opts)
      require("config.dap_panel").setup() -- h/l tree keys, cursor keeping, <C-hjkl>, q
    end,
  },

  -- Disassembly tab (`D`) in dap-view: instructions around the PC, with instruction stepping.
  -- K on an instruction shows its docs (lua/asmdoc, set up in plugins/asm.lua).
  {
    "Jorenar/nvim-dap-disasm",
    main = "dap-disasm",
    -- dap-view must be set up first so the plugin registers its section there.
    dependencies = { "igorlfs/nvim-dap-view" },
    opts = {
      dapui_register = false,
      dapview = { keymap = "gd", label = label("disassembly", "Disassembly", "gd") },
    },
  },

  {
    "nvim-treesitter/nvim-treesitter",
    opts = { ensure_installed = { "disassembly" } },
  },
}
