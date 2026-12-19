-- Compact 5-cell status column: `[number][sign][border]`, e.g. ` 12 │` or ` 12●┃`.
-- Snacks reserves two cells on each side of the number; with 1-cell glyphs that
-- is mostly blank space. Instead:
--   * a thin border separates the gutter from the text; git changes recolour it
--     (heavy stroke in the git sign's colour) instead of taking a cell,
--   * diagnostics paint the line number in their severity colour,
--   * the one sign cell shows other signs (breakpoints, ...) or closed folds.
-- Sign collection (and its cache) is reused from Snacks.
local M = {}

vim.api.nvim_set_hl(0, "StatusColumnBorder", { link = "WinSeparator", default = true })

local BORDER = "%#StatusColumnBorder#│%*"
local priority = { sign = 1, fold = 2 }
local icons = {} ---@type table<string, string>

local function icon(sign)
  local key = (sign.text or "") .. "\0" .. (sign.texthl or "")
  if not icons[key] then
    local text = vim.fn.strcharpart(vim.trim(sign.text or ""), 0, 1)
    text = text ~= "" and text or " "
    icons[key] = sign.texthl and ("%#" .. sign.texthl .. "#" .. text .. "%*") or text
  end
  return icons[key]
end

local function get()
  local sc = require("snacks.statuscolumn")
  sc.setup() -- starts the timer that invalidates Snacks' sign cache
  local win = vim.g.statusline_winid
  local wo = vim.wo[win]
  local nu, rnu = wo.number, wo.relativenumber
  local signs = wo.signcolumn ~= "no"
  if not (signs or nu or rnu) then
    return ""
  end

  local number, slot, border, numhl = "", " ", BORDER, nil
  if signs and vim.v.virtnum >= 0 then
    local buf = vim.api.nvim_win_get_buf(win)
    local best, diagnostic, git
    -- line_signs is sorted by sign priority (errors first with severity_sort);
    -- keep the first sign of each kind.
    for _, s in ipairs(sc.line_signs(win, buf, vim.v.lnum, { sign = true, fold = true, git = true })) do
      if s.type == "git" then
        git = git or s.texthl
      elseif s.type == "sign" and (s.texthl or ""):find("^DiagnosticSign") then
        diagnostic = diagnostic or s.texthl
      elseif not best or priority[s.type] < priority[best.type] then
        best = s
      end
    end
    -- Wrapped rows keep the git stroke so a changed line reads as one block.
    border = git and ("%#" .. git .. "#┃%*") or BORDER
    if vim.v.virtnum == 0 then
      slot = best and icon(best) or " "
      numhl = diagnostic
    end
  end
  if (nu or rnu) and vim.v.virtnum == 0 then
    local num = (rnu and not (nu and vim.v.relnum == 0)) and vim.v.relnum or vim.v.lnum
    number = numhl and ("%#" .. numhl .. "#" .. num .. "%*") or num
  end
  return "%@v:lua.require'snacks.statuscolumn'.click_fold@%=" .. number .. slot .. border .. "%T"
end

function M.get()
  local ok, ret = pcall(get)
  return ok and ret or ""
end

return M
