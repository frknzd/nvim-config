-- Run: nvim --headless '+luafile tests/diagbox.lua' '+qa!'
require("lazy").load({ plugins = { "nvim-lspconfig" } })
local api, diagbox = vim.api, require("diagbox")
local ns = api.nvim_create_namespace("diagbox-test")
local function card()
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    if #api.nvim_buf_get_extmarks(buf, api.nvim_get_namespaces()["diagbox.card"], 0, -1, {}) > 0 then
      return vim.tbl_map(vim.trim, api.nvim_buf_get_lines(buf, 0, -1, false)), win
    end
  end
end
local function expect(message)
  assert(
    vim.wait(900, function()
      return card() ~= nil
    end, 10),
    "Missing preview: " .. message
  )
  local lines, win = card()
  assert(lines[2] == message, vim.inspect(lines))
  return lines, win
end
local function move(col)
  api.nvim_win_set_cursor(0, { 1, col })
  api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  assert(not card(), "Movement should dismiss immediately")
end
local function keys(input)
  api.nvim_feedkeys(vim.keycode(input), "mx", false)
end
local ok, err = xpcall(function()
  local cfg = vim.diagnostic.config()
  assert(cfg.diagbox and not cfg.virtual_lines and not cfg.virtual_text and not cfg.signs.numhl)
  local border = require("config.popup").border
  assert(vim.deep_equal(cfg.float.border, border()) and cfg.signs.text[1] and cfg.underline)
  vim.o.columns, vim.o.lines = 120, 40
  vim.cmd("enew")
  api.nvim_buf_set_lines(0, 0, -1, false, { "short", "second", "last" })
  local source = api.nvim_get_current_win()
  local items = {
    { lnum = 0, col = 0, end_col = 2, severity = 1, message = "first problem" },
    { lnum = 0, col = 2, end_col = 4, severity = 2, message = "second problem", source = "lint", code = "W9" },
    { lnum = 2, col = 0, severity = 4, message = "last problem" },
  }
  vim.diagnostic.set(ns, 0, items)
  vim.cmd.redraw()
  local before = vim.fn.screenpos(0, 2, 1)
  assert(diagbox.delay == 300)
  vim.wait(100)
  assert(not card(), "No card while navigating")
  local lines, win = expect("first problem")
  assert(lines[1]:find("Error   1/2", 1, true))
  local config = api.nvim_win_get_config(win)
  assert(not config.focusable and config.relative == "editor" and config.row == before.row - 1)
  assert(vim.deep_equal(config.border, border(vim.diagnostic.severity.ERROR)))
  vim.cmd.redraw()
  assert(api.nvim_get_current_win() == source and vim.deep_equal(before, vim.fn.screenpos(0, 2, 1)))
  diagbox.delay = 40
  keys("]D")
  api.nvim_exec_autocmds("CmdAtom", {})
  vim.wait(100)
  lines, win = expect("second problem")
  assert(vim.deep_equal(api.nvim_win_get_config(win).border, border(vim.diagnostic.severity.WARN)))
  assert(lines[1]:find("Warn   2/2", 1, true) and lines[3] == "lint · W9")
  keys("[D")
  expect("first problem")
  for _, col in ipairs({ 3, 2, 4 }) do
    move(col)
    expect(col == 4 and "first problem" or "second problem")
  end
  local mc = require("mcursor")
  mc.place()
  assert(not card())
  vim.wait(100)
  assert(not card(), "No card during multicursor editing")
  mc.clear()
  expect("first problem")
  api.nvim_create_autocmd("InsertEnter", {
    once = true,
    callback = function()
      _G.diagbox_hidden = not card()
    end,
  })
  keys("a<Esc>")
  assert(_G.diagbox_hidden, "InsertEnter should dismiss")
  expect("first problem")
  local _, details = vim.diagnostic.open_float({ scope = "line" })
  assert(details and vim.wait(250, function()
    return not card()
  end), "Full details replace the preview")
  api.nvim_win_close(details, true)
  move(0)
  vim.diagnostic.enable(false)
  vim.wait(100)
  assert(not card(), "Disable must cancel pending previews")
  vim.diagnostic.enable(true)
  expect("first problem")
  vim.diagnostic.config({ diagbox = false })
  assert(not card())
  keys("]D")
  assert(api.nvim_win_get_cursor(0)[1] == 3, "Native last diagnostic outside the card")
  vim.diagnostic.config({ diagbox = {} })
  expect("last problem")
  vim.diagnostic.reset(ns, 0)
  assert(not card())
end, debug.traceback)
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("PASS diagbox")
