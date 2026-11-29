local c = require("groove.palette")

return {
  -- Old colorschemes (vscode.nvim was the Ember base; the other two ship with LazyVim).
  { "Mofiqul/vscode.nvim", enabled = false },
  { "folke/tokyonight.nvim", enabled = false },
  { "catppuccin/nvim", name = "catppuccin", enabled = false },
  { "loctvl842/monokai-pro.nvim", enabled = false },
  { "ellisonleao/gruvbox.nvim", enabled = false },

  {
    "LazyVim/LazyVim",
    opts = {
      colorscheme = "groove",
    },
  },

  {
    "neovim/nvim-lspconfig",
    opts = { diagnostics = { underline = true, signs = true, virtual_text = { prefix = "●" } } },
  },

  -- Statusline: mode badges come from the lualine theme; here we colour the
  -- components LazyVim configures: filename fg_muted (fg_bright when
  -- modified), diff counts green/yellow/red.
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      opts.options = opts.options or {}
      opts.options.theme = "groove"
      local sections = opts.sections or {}
      for i, component in ipairs(sections.lualine_b or {}) do
        if component == "branch" then
          sections.lualine_b[i] = { "branch", color = { fg = c.branch } }
        elseif type(component) == "table" and component[1] == "branch" then
          component.color = { fg = c.branch }
        end
      end
      local lualine_c = sections.lualine_c or {}
      for i, component in ipairs(lualine_c) do
        if type(component) == "table" and type(component[1]) == "function" then
          if i == 1 and component.cond then
            -- LazyVim.lualine.root_dir(): gray like the rest of the path
            lualine_c[i] = LazyVim.lualine.root_dir({ color = { fg = c.fg_muted } })
          elseif component.cond == nil and component.color == nil and vim.tbl_count(component) == 1 then
            -- LazyVim.lualine.pretty_path()
            lualine_c[i] = {
              LazyVim.lualine.pretty_path({
                directory_hl = "GrooveStatusDir",
                filename_hl = "GrooveStatusFile",
                modified_hl = "GrooveStatusModified",
              }),
            }
          end
        end
      end
      for _, component in ipairs(sections.lualine_x or {}) do
        if type(component) == "table" and component[1] == "diff" then
          component.diff_color = {
            added = { fg = c.added },
            modified = { fg = c.changed },
            removed = { fg = c.removed },
          }
        end
      end
    end,
  },

  -- Tabs: active = focus on bg2, inactive = fg_faint on bg0.
  {
    "akinsho/bufferline.nvim",
    opts = function(_, opts)
      local active = { fg = c.focus, bg = c.bg2, bold = false, italic = false }
      local inactive = { fg = c.fg_faint, bg = c.bg0 }
      local visible = { fg = c.fg_dim, bg = c.bg0 }
      local h = {
        fill = { bg = c.bg0 },
        background = inactive,
        buffer_visible = visible,
        buffer_selected = active,
        tab = inactive,
        tab_selected = active,
        tab_separator = { fg = c.bg0, bg = c.bg0 },
        tab_separator_selected = { fg = c.bg0, bg = c.bg2 },
        tab_close = inactive,
        close_button = inactive,
        close_button_visible = visible,
        close_button_selected = { fg = c.fg_muted, bg = c.bg2 },
        separator = { fg = c.bg0, bg = c.bg0 },
        separator_visible = { fg = c.bg0, bg = c.bg0 },
        separator_selected = { fg = c.bg0, bg = c.bg2 },
        offset_separator = { fg = c.bg3, bg = c.bg0 },
        indicator_visible = { fg = c.bg0, bg = c.bg0 },
        indicator_selected = { fg = c.focus, bg = c.bg2 },
        modified = { fg = c.type, bg = c.bg0 },
        modified_visible = { fg = c.type, bg = c.bg0 },
        modified_selected = { fg = c.type, bg = c.bg2 },
        duplicate = { fg = c.fg_faint, bg = c.bg0, italic = true },
        duplicate_visible = { fg = c.fg_dim, bg = c.bg0, italic = true },
        duplicate_selected = { fg = c.fg_muted, bg = c.bg2, italic = true },
        numbers = inactive,
        numbers_visible = visible,
        numbers_selected = active,
        pick = { fg = c.bg, bg = c.focus, bold = true },
        pick_visible = { fg = c.bg, bg = c.focus, bold = true },
        pick_selected = { fg = c.bg, bg = c.focus, bold = true },
        trunc_marker = { fg = c.fg_faint, bg = c.bg0 },
      }
      for kind, colour in pairs({ error = c.error, warning = c.warning, info = c.info, hint = c.hint }) do
        for _, suffix in ipairs({ "", "_diagnostic" }) do
          h[kind .. suffix] = { fg = colour, bg = c.bg0, sp = colour }
          h[kind .. suffix .. "_visible"] = { fg = colour, bg = c.bg0 }
          h[kind .. suffix .. "_selected"] = { fg = colour, bg = c.bg2, sp = colour, bold = false, italic = false }
        end
      end
      h.diagnostic = inactive
      h.diagnostic_visible = visible
      h.diagnostic_selected = { fg = c.fg_muted, bg = c.bg2 }
      opts.highlights = vim.tbl_deep_extend("force", opts.highlights or {}, h)
    end,
  },

  -- TODO orange, NOTE aqua, WARN yellow, FIX red; PERF/TEST stay gray.
  {
    "folke/todo-comments.nvim",
    optional = true,
    opts = {
      colors = {
        default = { "GrooveTodoDefault", c.fg_muted },
        info = { c.focus },
        hint = { "DiagnosticHint", c.hint },
        test = { "GrooveTodoDefault", c.fg_muted },
      },
    },
  },
}
