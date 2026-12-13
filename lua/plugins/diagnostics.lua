-- Diagnostics UI: rectangular inline boxes (lua/diagbox) instead of native virtual text, a bordered
-- float with source and code, and severity-coloured line numbers. The spec is virtual and loads
-- at startup so the handler exists before the first LSP/linter publishes diagnostics.
local sev = vim.diagnostic.severity

local function icon(name)
  return vim.trim(LazyVim.config.icons.diagnostics[name])
end

return {
  {
    "diagbox",
    virtual = true,
    lazy = false,
    config = function()
      local diagbox = require("diagbox")
      diagbox.setup({
        icons = { [sev.ERROR] = icon("Error"), [sev.WARN] = icon("Warn"), [sev.INFO] = icon("Info"), [sev.HINT] = icon("Hint") },
      })
      local saved = nil
      Snacks.toggle({
        name = "Inline Diagnostic Boxes",
        get = function()
          return vim.diagnostic.config().diagbox ~= false and vim.diagnostic.config().diagbox ~= nil
        end,
        set = function(on)
          if on then
            vim.diagnostic.config({ diagbox = saved or {} })
          else
            saved = vim.diagnostic.config().diagbox
            vim.diagnostic.config({ diagbox = false })
          end
        end,
      }):map("<leader>uv")
    end,
  },
  {
    "neovim/nvim-lspconfig",
    opts = function(_, opts)
      local by_sev = {
        [sev.ERROR] = "Error",
        [sev.WARN] = "Warn",
        [sev.INFO] = "Info",
        [sev.HINT] = "Hint",
      }
      opts.diagnostics = vim.tbl_deep_extend("force", opts.diagnostics or {}, {
        severity_sort = true,
        virtual_text = false, -- replaced by the diagbox handler
        diagbox = {}, -- handler options must be a table (vim.diagnostic reads .severity)
        signs = {
          numhl = {
            [sev.ERROR] = "DiagnosticSignError",
            [sev.WARN] = "DiagnosticSignWarn",
            [sev.INFO] = "DiagnosticSignInfo",
            [sev.HINT] = "DiagnosticSignHint",
          },
        },
        float = {
          border = "rounded",
          source = "if_many",
          header = "",
          prefix = function(d)
            local name = by_sev[d.severity] or "Error"
            return icon(name) .. " ", "Diagnostic" .. name
          end,
          suffix = function(d)
            return d.code and ("  " .. d.code) or "", "Comment"
          end,
        },
      })
    end,
  },
}
