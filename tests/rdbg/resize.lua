-- Terminal resizes keep the paused/browsed Source row and the editor view,
-- despite native 'splitkeep' clamping and a LazyVim-style `tabdo wincmd =`.
local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Layout = H.load("rdbg.layout")
  vim.o.splitkeep, vim.o.scrolloff = "screen", 4
  local group = api.nvim_create_augroup("rdbg-test-resize", {})
  api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      local tab = vim.fn.tabpagenr()
      vim.cmd("tabdo wincmd =")
      vim.cmd("tabnext " .. tab)
    end,
  })
  local function screen(cols, lines)
    vim.o.columns, vim.o.lines = cols, lines
    api.nvim_exec_autocmds("VimResized", {})
  end
  vim.o.columns, vim.o.lines = 200, 50
  local lines = {}
  for i = 1, 80 do
    lines[i] = "line " .. i
  end
  local editor = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(editor, 0, -1, false, lines)
  local origin = api.nvim_get_current_win()
  api.nvim_win_set_buf(origin, editor)
  vim.cmd("vnew")
  vim.cmd("wincmd p")
  api.nvim_win_set_cursor(origin, { 40, 2 })
  vim.cmd("normal! zt")
  local editor_view = vim.fn.winsaveview()

  local source = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(source, 0, -1, false, lines)
  local layout = Layout.new()
  layout:subscribe(function()
    local win = layout:win("source")
    if win and api.nvim_win_get_buf(win) ~= source then
      api.nvim_win_set_buf(win, source)
    end
  end)
  layout:update({ phase = "paused", session = {}, session_id = 1 }, "session")
  H.eq("source", layout:active())

  local function cursor()
    return api.nvim_win_get_cursor(layout:win("source"))[1]
  end
  local function check(line, label)
    vim.cmd("redraw")
    H.eq(line, cursor(), label .. " cursor")
    H.eq("source", layout:active(), label .. " focus")
    local win = layout:win("source")
    local top, bottom = vim.fn.line("w0", win), vim.fn.line("w$", win)
    assert(top <= line and line <= bottom, ("%s: line %d outside %d-%d"):format(label, line, top, bottom))
  end
  local function cycle(line)
    -- SafeState records the view the user last saw at the settled size.
    api.nvim_exec_autocmds("SafeState", {})
    for _, size in ipairs({ { 120, 32, "standard" }, { 80, 24, "compact" }, { 200, 44, "wide" }, { 200, 50, "wide" } }) do
      screen(size[1], size[2])
      H.wait(function()
        return layout.size == size[3] and layout.columns == vim.o.columns and layout.lines == vim.o.lines
      end, "reflow " .. size[1] .. "x" .. size[2])
      check(line, size[1] .. "x" .. size[2])
      api.nvim_exec_autocmds("SafeState", {})
    end
  end

  -- Paused line near the bottom of the wide pane: shrinking would clamp it.
  api.nvim_win_set_cursor(layout:win("source"), { 30, 0 })
  vim.fn.win_execute(layout:win("source"), "normal! zb")
  check(30, "wide")
  cycle(30)
  -- A deliberately browsed row keeps its identity too.
  api.nvim_win_set_cursor(layout:win("source"), { 55, 0 })
  cycle(55)

  layout:hide()
  H.eq(origin, api.nvim_get_current_win(), "origin window")
  H.eq(editor_view, vim.fn.winsaveview(), "editor view")
  layout:dispose()
  api.nvim_del_augroup_by_id(group)
end)
