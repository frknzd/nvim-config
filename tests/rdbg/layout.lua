local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Layout = H.load("rdbg.layout")
  local views = require("rdbg.types").views
  local function screen(cols, lines)
    vim.o.columns, vim.o.lines = cols, lines
  end
  screen(200, 50)
  vim.o.hidden = false
  vim.cmd("vsplit | split")
  local origin = api.nvim_get_current_win()
  local original = vim.fn.winlayout()
  local source = api.nvim_create_buf(true, false)
  local lines = {}
  for i = 1, 150 do
    lines[i] = "unsaved " .. i
  end
  api.nvim_buf_set_lines(source, 0, -1, false, lines)
  api.nvim_win_set_buf(origin, source)
  api.nvim_win_set_cursor(origin, { 7, 2 })
  local original_view = vim.fn.winsaveview()
  local function check_origin()
    H.eq(origin, api.nvim_get_current_win(), "origin window")
    H.eq(original, vim.fn.winlayout(), "editing tree")
    H.eq(original_view, vim.fn.winsaveview(), "origin view")
    H.eq(lines, api.nvim_buf_get_lines(source, 0, -1, false), "unsaved source")
    assert(vim.bo[source].modified)
  end
  local term = api.nvim_create_buf(false, true)
  local job = api.nvim_buf_call(term, function()
    return vim.fn.jobstart({ "cat" }, { term = true })
  end)
  assert(job > 0)
  -- Unlike the editing buffer, this modified file has no other windows.
  local debug_source = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(debug_source, 0, -1, false, lines)
  local buffers = { source = debug_source, output = term }
  for _, view in ipairs(views) do
    buffers[view] = buffers[view] or api.nvim_create_buf(false, true)
  end
  local layout = Layout.new()
  local hooks = #api.nvim_get_autocmds({ group = layout.augroup })
  local unsubscribe = layout:subscribe(function()
    for view, buf in pairs(buffers) do
      local win = layout:win(view)
      if win and api.nvim_win_get_buf(win) ~= buf then
        api.nvim_win_set_buf(win, buf)
      end
    end
  end)
  local function check(n)
    H.eq(n, #layout:panes(), "pane count")
    H.eq(n, #api.nvim_tabpage_list_wins(0), "real windows")
    local seen = {}
    for _, id in ipairs(layout:panes()) do
      local displayed = 0
      for _, view in ipairs(layout:views(id)) do
        assert(not seen[view], "duplicate " .. view)
        seen[view] = true
        H.eq(id, layout:pane(view))
        local win = layout:win(view)
        if win then
          H.eq(view, layout:view(win))
          H.eq(buffers[view], api.nvim_win_get_buf(win))
          displayed = displayed + 1
        end
      end
      H.eq(1, displayed)
    end
    if not layout.zoomed then
      H.eq(#views, vim.tbl_count(seen))
    end
  end
  local function sizes()
    local result = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      table.insert(result, { api.nvim_win_get_width(win), api.nvim_win_get_height(win) })
    end
    return result
  end
  local original_fill = { vim.go.fillchars, vim.wo[origin].fillchars }
  local session = {}
  local start = { phase = "starting", session = session, session_id = 9 }
  layout:update(start, "session")
  check(5)
  H.eq("source", layout:active())
  H.eq({ "code", "asm", "inspector", "navigation", "console" }, layout:panes())
  H.eq({ { 90, 32 }, { 60, 32 }, { 151, 14 }, { 48, 32 }, { 48, 14 } }, sizes())
  local source_win = layout:win("source")
  api.nvim_win_set_cursor(source_win, { 80, 3 })
  vim.cmd("normal! zt")
  local saved = vim.fn.winsaveview()
  api.nvim_win_set_width(source_win, 75)
  api.nvim_win_set_height(layout:win("locals"), 16)
  local resized = sizes()
  local frame = { name = "%{oops}\nfn", source = { path = "/src/100%.rs" }, line = 80 }
  local paused = { phase = "paused", session = session, session_id = 9, reason = "%{halt}", frame = frame }
  layout:update(paused, "stop")
  local function bar(win)
    return api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  end
  assert(vim.wo[source_win].winbar:find("%=%#RdbgStatus#", 1, true))
  assert(bar(source_win):find("paused: %{halt} #9 · %{oops} fn:80 ", 1, true))
  assert(vim.wo[source_win].fillchars:find("vert:│", 1, true))
  H.eq(original_fill, { vim.go.fillchars, vim.wo[origin].fillchars }, "separators stay local")
  assert(bar(layout:win("locals")):find("▎ Locals   Watch", 1, true))
  assert(not bar(layout:win("locals")):find("paused"), "show session status only once")
  H.eq(resized, sizes(), "manual sizing on stop")
  local asm_win = layout:win("assembly")
  assert(bar(source_win):find("▎ Source", 1, true))
  assert(not bar(asm_win):find("instruction"))
  api.nvim_set_current_win(asm_win)
  session.stopped_thread_id = 1
  paused.capabilities = { supportsDisassembleRequest = true }
  layout:update(paused, "data")
  assert(bar(asm_win):find("▎ Assembly", 1, true))
  assert(not bar(asm_win):find("instruction"), "unsupported step")
  paused.capabilities.supportsSteppingGranularity = true
  layout:update(paused, "data")
  assert(bar(asm_win):find("F10/F11: instruction", 1, true))
  session.stopped_thread_id = nil
  layout:update(paused, "data")
  assert(not bar(asm_win):find("instruction"), "step in flight")
  paused.capabilities = nil
  layout:update(paused, "data")
  layout:show_view("locals")
  layout:cycle(1)
  H.eq("watch", layout:active())
  layout:cycle(-1)
  H.eq("locals", layout:active())
  layout:move("watch", "navigation")
  H.eq("watch", layout:active())
  check(5)
  layout:zoom()
  check(1)
  layout:zoom()
  check(5)
  H.eq(resized, sizes(), "zoom restore")
  layout:move("source", "console")
  check(4)
  H.eq("source", layout:active())
  H.eq({ 80, 3 }, api.nvim_win_get_cursor(0))
  api.nvim_win_set_width(layout:win("source"), 56)
  api.nvim_win_set_height(layout:win("source"), 16)
  api.nvim_exec_autocmds("WinResized", {})
  local moved = sizes()
  for _ = 1, 2 do
    layout:hide()
    check_origin()
    layout:update(start, "phase")
    layout:update(paused, "stop")
    assert(not layout:visible())
    layout:show()
    layout:show()
    check(4)
    H.eq(moved, sizes(), "hide restore")
    H.eq("source", layout:active())
  end
  screen(120, 35)
  api.nvim_exec_autocmds("VimResized", {})
  H.wait(function()
    return layout.size == "standard"
  end, "standard reflow")
  check(4)
  H.eq("console", layout:pane("source"))
  screen(80, 24)
  layout:reflow()
  check(2)
  H.eq("tools", layout:pane("source"))
  H.eq("source", layout:active())
  layout:show_view("watch")
  screen(60, 12)
  layout:reflow()
  check(1)
  H.eq("watch", layout:active())
  screen(200, 50)
  layout:reflow()
  check(4)
  H.eq("navigation", layout:pane("watch"))
  H.eq("console", layout:pane("source"))
  H.eq(moved, sizes(), "wide restored")
  layout:reset()
  check(5)
  H.eq("code", layout:pane("source"))
  H.eq("inspector", layout:pane("watch"))
  layout:show_view("source")
  H.eq(saved.lnum, vim.fn.winsaveview().lnum)
  H.eq(saved.topline, vim.fn.winsaveview().topline)
  screen(120, 35)
  layout:reflow()
  check(4)
  screen(80, 24)
  layout:reflow()
  check(2)
  layout:show_view("assembly")
  local code = layout:win("assembly")
  layout:show_view("source")
  H.eq(code, layout:win("source"))
  assert(not layout:win("assembly"))
  local debug_tab = api.nvim_get_current_tabpage()
  vim.cmd("tabprevious")
  assert(not layout:active())
  layout:update(paused, "stop")
  H.eq(origin, api.nvim_get_current_win())
  vim.cmd("tabnext")
  H.eq(debug_tab, api.nvim_get_current_tabpage())
  api.nvim_win_close(layout:win("watch"), false)
  assert(not layout:win("watch"))
  layout:show_view("watch")
  check(2)
  layout:update({ phase = "exited", exit_code = 0, session_id = 9 }, "phase")
  assert(layout:visible() and bar(layout:win("source")):find("Program exited (0) #9", 1, true))
  layout:show_view("output")
  assert(not bar(layout:win("output")):find("helper", 1, true))
  layout:update({ phase = "exited", exit_code = 7, terminal_helper = true }, "phase")
  assert(bar(layout:win("output")):find("Program: 7  [Process]: helper", 1, true))
  layout:hide()
  screen(200, 50)
  check_origin()
  layout:update({ phase = "exited", exit_code = 1 }, "phase")
  assert(not layout:visible())
  layout:show()
  -- :tabclose follows Neovim's normal modified-buffer rules.
  vim.o.hidden = true
  vim.cmd("tabclose")
  assert(not layout:visible())
  check_origin()
  layout:show()
  vim.cmd("tabclose " .. api.nvim_tabpage_get_number(api.nvim_win_get_tabpage(origin)))
  layout:hide()
  H.eq(1, #api.nvim_list_tabpages())
  H.eq(-1, vim.fn.jobwait({ job }, 0)[1], "terminal still alive")
  H.eq(hooks, #api.nvim_get_autocmds({ group = layout.augroup }))
  screen(12, 4)
  layout:show()
  check(1)
  layout:hide()
  screen(80, 24)
  layout:show()
  vim.cmd("split")
  local extra = api.nvim_get_current_win()
  layout:hide()
  assert(api.nvim_win_is_valid(extra), "unowned split was closed")
  unsubscribe()
  layout:dispose()
  layout:dispose()
  assert(not api.nvim_buf_is_valid(layout.scratch) and not _G[layout.callback])
  H.eq(lines, api.nvim_buf_get_lines(source, 0, -1, false))
  H.eq(lines, api.nvim_buf_get_lines(debug_source, 0, -1, false))
  assert(vim.bo[debug_source].modified)
  assert(not pcall(api.nvim_get_autocmds, { group = layout.augroup }))
  vim.fn.jobstop(job)
end)
