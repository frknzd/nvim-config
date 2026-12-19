local M = {}
local names = { "Error", "Warn", "Info", "Hint" }

-- The stroke runs through the middle of a cell. Keep the outside of the
-- bracket on the editor background and paint only the inward half of each cap.
local function highlights()
  local function hl(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  local bg = hl("Normal").bg
  vim.api.nvim_set_hl(0, "PopupCap", { fg = hl("NormalFloat").bg or bg or "bg", bg = bg })
  for _, name in ipairs(names) do
    vim.api.nvim_set_hl(0, "PopupBracket" .. name, { fg = hl("DiagnosticFloating" .. name).fg, bg = bg })
  end
end

function M.border(role)
  local accent = "PopupBracket" .. (names[role] or (role == "code" and "Hint" or "Info"))
  return {
    { "┏", accent },
    { "▄", "PopupCap" },
    { "┓", accent },
    { "│", accent },
    { "┛", accent },
    { "▀", "PopupCap" },
    { "┗", accent },
    { "│", accent },
  }
end

function M.setup()
  -- 'winborder' cannot encode per-cell highlights. Use a named default (also
  -- understood by NUI) and upgrade ordinary frames without touching overlays,
  -- partial borders, custom highlights or windows with no border.
  vim.o.winborder = "single"
  local single = { "┌", "─", "┐", "│", "┘", "─", "└", "│" }
  local rounded = { "╭", "─", "╮", "│", "╯", "─", "╰", "│" }
  local group = vim.api.nvim_create_augroup("PopupBrackets", { clear = true })
  highlights()
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })
  vim.api.nvim_create_autocmd("WinNew", {
    group = group,
    callback = function(ev)
      local cfg = vim.api.nvim_win_get_config(ev.win)
      if cfg.relative == "" or not (vim.deep_equal(cfg.border, single) or vim.deep_equal(cfg.border, rounded)) then
        return
      end
      -- Full-screen dimmers (notably lazy.nvim's backdrop) inherit winborder
      -- without reserving space for it. Only frame the dialog above them.
      local backdrop = cfg.relative == "editor"
        and not cfg.focusable
        and cfg.width == vim.o.columns
        and cfg.height == vim.o.lines
      vim.api.nvim_win_set_config(ev.win, { border = backdrop and "none" or M.border() })
    end,
  })
end

return M
