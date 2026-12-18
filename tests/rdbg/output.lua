local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Output = H.load("rdbg.output")
  local Session = require("rdbg.session")
  local Layout = require("rdbg.layout")
  local api = vim.api
  vim.o.columns, vim.o.lines = 200, 50
  local f = H.fake()
  local a, b = f:session(), f:session()
  local out, repl
  local bridge = Session.new({
    dap = f.dap,
    terminal_win_cmd = function(config)
      return out:terminal_win_cmd(config)
    end,
  })
  local layout = Layout.new({})
  local panels = {}
  local refreshes = 0
  local function reconcile()
    local ctx = bridge:context()
    for id, p in pairs(panels) do
      if p.win and p.win ~= layout:win(id) then
        p:detach()
      end
    end
    for id, p in pairs(panels) do
      local w = layout:win(id)
      if w and p.win ~= w then
        p:attach(w)
      end
      p:render(ctx)
    end
  end
  local function tick()
    local done
    vim.schedule(function()
      done = true
    end)
    H.wait(function()
      return done
    end)
  end
  -- Fake native REPL: like dap.repl.append, creates the prompt buffer lazily.
  local fake_repl = {}
  function fake_repl.append(text)
    local buf = fake_repl.buf
    if not buf then
      buf = api.nvim_create_buf(false, true)
      vim.bo[buf].buftype = "prompt"
      vim.bo[buf].filetype = "dap-repl"
      vim.fn.prompt_setprompt(buf, "dap> ")
      fake_repl.buf = buf
    end
    local n = api.nvim_buf_line_count(buf) - 1
    api.nvim_buf_set_lines(buf, n, n, true, { text })
  end
  out = Output.new({
    id = "output",
    session = bridge,
    layout = layout,
    max_lines = 500,
    max_line = 64,
    max_sessions = 2,
    scrollback = 1234,
    refresh = function()
      refreshes = refreshes + 1
      reconcile()
    end,
  })
  repl = Output.new({ id = "repl", session = bridge, layout = layout, repl = fake_repl })
  panels.output, panels.repl = out, repl
  local unsub = { bridge:subscribe(reconcile), layout:subscribe(reconcile) }
  local function emit(s, category, text)
    f:event(s, "output", { category = category, output = text })
    f:deliver()
  end
  local function lines(buf)
    return api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  -- Early output: before focus and before any layout exists. Split chunks,
  -- CRLF, stderr and telemetry. Nothing is displayed or focused yet.
  local origin = api.nvim_get_current_win()
  local wins = #api.nvim_list_wins()
  emit(a, "stdout", "hel")
  emit(a, "stdout", "lo\r\nwor")
  emit(a, "stdout", "ld\n")
  emit(a, "stderr", "oops\n")
  emit(a, "telemetry", "secret\n")
  emit(a, "console", "x" .. string.rep("y", 99) .. "\n")
  tick()
  H.eq(origin, api.nvim_get_current_win(), "early output steals no focus")
  H.eq(wins, #api.nvim_list_wins(), "early output opens no window")
  local abuf = out:buffer(a)
  H.eq({ "hello", "world", "oops", "x" .. string.rep("y", 63), string.rep("y", 36) }, lines(abuf))
  local marks = api.nvim_buf_get_extmarks(abuf, out.ns, 0, -1, { details = true })
  H.eq(1, #marks, "one stderr line")
  H.eq(2, marks[1][2])
  H.eq("RdbgError", marks[1][4].line_hl_group)

  f.dap.set_session(a)
  layout:show()
  local win = assert(layout:win("output"), "output visible in wide layout")
  local focus = api.nvim_get_current_win()
  local layout_wins = #api.nvim_list_wins()
  H.eq(abuf, api.nvim_win_get_buf(win), "early output shown on attach")
  H.eq(5, api.nvim_win_get_cursor(win)[1], "attach at tail")
  H.eq(false, vim.wo[win].number)

  local prefix = string.rep("a", 63)
  emit(a, "stdout", prefix)
  tick()
  emit(a, "stdout", "🌿\n" .. prefix .. "界\n")
  tick()
  H.eq({ prefix, "🌿", prefix, "界" }, vim.list_slice(lines(abuf), 6), "wrap at UTF-8 boundaries")

  -- Flood at tail: bounded, coalesced into one flush, follows tail.
  local before = api.nvim_buf_get_changedtick(abuf)
  for i = 1, 300 do
    local chunk = {}
    for j = 1, 10 do
      chunk[j] = ("line %d"):format((i - 1) * 10 + j)
    end
    emit(a, "stdout", table.concat(chunk, "\n") .. "\n")
  end
  tick()
  H.eq(500, api.nvim_buf_line_count(abuf), "bounded history")
  H.eq("line 3000", lines(abuf)[500])
  assert(api.nvim_buf_get_changedtick(abuf) - before < 12, "chunks coalesced")
  H.eq(500, api.nvim_win_get_cursor(win)[1], "follows tail")
  H.eq(0, out:unread())
  H.eq(focus, api.nvim_get_current_win())

  -- Scrolled up: burst neither moves the visible text nor the cursor text,
  -- even while old lines are trimmed above it. Unread counts new lines.
  api.nvim_win_call(win, function()
    vim.fn.winrestview({ lnum = 300, topline = 295, col = 0 })
  end)
  local anchor = lines(abuf)[300]
  local top = lines(abuf)[295]
  emit(a, "stdout", "partial ")
  for i = 1, 20 do
    emit(a, "stdout", ("burst %d\n"):format(i))
  end
  tick()
  local view = api.nvim_win_call(win, vim.fn.winsaveview)
  H.eq(anchor, lines(abuf)[view.lnum], "no scroll jump (cursor)")
  H.eq(top, lines(abuf)[view.topline], "no scroll jump (topline)")
  H.eq(500, api.nvim_buf_line_count(abuf))
  H.eq("partial burst 1", lines(abuf)[481])
  H.eq(20, out:unread(), "unread while scrolled up")
  local ind = api.nvim_buf_get_extmarks(abuf, out.marks, 0, -1, { details = true })
  local found
  for _, m in ipairs(ind) do
    if m[4].virt_text and m[4].virt_text[1][1]:find("+20 new", 1, true) then
      found = true
    end
  end
  assert(found, "unread indicator")
  -- Returning to the tail (cursor movement in the focused window) clears it.
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(win, { 500, 0 })
  api.nvim_exec_autocmds("CursorMoved", {})
  H.eq(0, out:unread(), "unread clears at tail")
  emit(a, "stdout", "next\n")
  tick()
  H.eq(500, api.nvim_win_get_cursor(win)[1], "follows again")
  api.nvim_set_current_win(focus)

  -- Hidden tab: output keeps collecting, no windows, no reopen.
  layout:hide()
  local hidden_wins = #api.nvim_list_wins()
  local hidden_focus = api.nvim_get_current_win()
  emit(a, "stdout", "while hidden\n")
  tick()
  H.eq(hidden_wins, #api.nvim_list_wins())
  H.eq(hidden_focus, api.nvim_get_current_win())
  assert(not layout:visible())
  H.eq("while hidden", lines(abuf)[500])
  layout:show()
  win = assert(layout:win("output"))
  H.eq(500, api.nvim_win_get_cursor(win)[1], "tail restored after hide")
  vim.wo[win].list = true -- user's window setting
  focus = api.nvim_get_current_win()

  -- Concurrent session: background output stays isolated.
  emit(b, "stdout", "from b\n")
  tick()
  H.eq(abuf, api.nvim_win_get_buf(win), "background output not shown")
  H.eq({ "from b" }, lines(out:buffer(b)))
  for _, l in ipairs(lines(abuf)) do
    assert(l ~= "from b", "no cross-session output")
  end
  f.dap.set_session(b)
  local bbuf = out:buffer(b)
  H.eq(bbuf, api.nvim_win_get_buf(win), "follows focused session")
  H.eq("while hidden", lines(abuf)[500], "a retained")

  -- Integrated terminal: dap's terminal_win_cmd gets only a buffer back.
  local tbuf, twin = f.dap.defaults.fallback.terminal_win_cmd(b.config)
  H.eq(nil, twin, "no window returned to dap")
  H.eq(layout_wins, #api.nvim_list_wins(), "no terminal split")
  b.term_buf = tbuf -- as nvim-dap run_in_terminal does
  local job
  api.nvim_buf_call(tbuf, function()
    job = vim.fn.jobstart({ "sh", "-c", 'printf "name? "; read x; echo "got:$x"; exit 3' }, { term = true })
  end)
  assert(job > 0)
  tick()
  H.eq(tbuf, api.nvim_win_get_buf(win), "terminal shown in output view")
  H.eq(focus, api.nvim_get_current_win(), "terminal steals no focus")
  H.eq(1234, vim.bo[tbuf].scrollback, "bounded scrollback")
  H.eq(false, vim.wo[win].list, "terminal window settings")
  H.eq(layout_wins, #api.nvim_list_wins())
  -- An unrelated terminal (e.g. Snacks) is never adopted.
  local other = api.nvim_create_buf(false, true)
  api.nvim_buf_call(other, function()
    vim.fn.jobstart({ "sh", "-c", "sleep 5" }, { term = true })
  end)
  vim.bo[other].filetype = "snacks_terminal"
  reconcile()
  H.eq(tbuf, api.nvim_win_get_buf(win))

  -- stdin through terminal mode, input split across a REPL swap.
  H.wait(function()
    return table.concat(lines(tbuf), "\n"):find("name?", 1, true) ~= nil
  end, "prompt")
  assert(out:input())
  H.eq(win, api.nvim_get_current_win())
  -- Headless -l has no typeahead loop for terminal mode, so write the same
  -- bytes terminal mode would send. Input is split across a REPL swap.
  vim.cmd.stopinsert()
  vim.fn.chansend(job, "hel")
  H.wait(function()
    return table.concat(lines(tbuf), "\n"):find("name? hel", 1, true) ~= nil
  end, "echoed partial input")
  api.nvim_set_current_win(focus)
  assert(Output.toggle(layout))
  local rwin = layout:win("repl")
  H.eq(win, rwin, "REPL swaps in place")
  H.eq(fake_repl.buf, api.nvim_win_get_buf(win), "native REPL buffer")
  H.eq(layout_wins, #api.nvim_list_wins(), "no REPL split")
  H.eq(true, vim.wo[win].list, "terminal settings restored")
  H.eq(false, vim.wo[win].winfixwidth, "REPL does not inherit terminal width protection")
  H.eq(1, api.nvim_buf_line_count(fake_repl.buf), "no stray line in REPL")
  fake_repl.append("console message")
  assert(Output.toggle(layout))
  H.eq(tbuf, api.nvim_win_get_buf(win), "output back")
  H.eq(layout_wins, #api.nvim_list_wins())
  H.eq(-1, vim.fn.jobwait({ job }, 0)[1], "debuggee alive across swap")
  layout:hide()
  H.eq(-1, vim.fn.jobwait({ job }, 0)[1], "hiding does not kill debuggee")
  layout:show()
  win = assert(layout:win("output"))
  H.eq(tbuf, api.nvim_win_get_buf(win))
  vim.fn.chansend(job, "lo\n")
  H.wait(function()
    return table.concat(lines(tbuf), "\n"):find("got:hello", 1, true) ~= nil
  end, "stdin preserved")
  H.wait(function()
    return vim.fn.jobwait({ job }, 0)[1] ~= -1
  end, "debuggee exits")
  local ok, why = out:input()
  H.eq({ false, "Program has exited" }, { ok, why })

  -- Exit and disconnect keep the final output visible.
  f:event(b, "exited", { exitCode = 3 })
  f:deliver()
  f.dap.set_session(nil)
  tick()
  H.eq(tbuf, api.nvim_win_get_buf(win), "final terminal output retained")
  assert(table.concat(lines(tbuf), "\n"):find("got:hello", 1, true))

  -- Log-mode exit marker for a session without a terminal.
  f.dap.set_session(a)
  H.eq(abuf, api.nvim_win_get_buf(win))
  H.eq(true, vim.wo[win].list, "log view does not inherit terminal settings")
  H.eq(false, vim.wo[win].winfixwidth, "log view does not inherit terminal width protection")
  ok, why = out:input()
  H.eq({ false, "Program has no terminal; use the REPL" }, { ok, why })
  f:event(a, "exited", { exitCode = 0 })
  f:deliver()
  f.dap.set_session(nil)
  tick()
  H.eq(abuf, api.nvim_win_get_buf(win), "final log retained")
  local final
  for _, m in ipairs(api.nvim_buf_get_extmarks(abuf, out.marks, 0, -1, { details = true })) do
    if m[4].virt_lines then
      final = m[4].virt_lines[1][1][1]
    end
  end
  H.eq("-- exited 0 --", final)

  -- Retained sessions are bounded; the shown one is never evicted.
  local c = f:session()
  emit(c, "stdout", "c\n")
  tick()
  assert(api.nvim_buf_is_valid(abuf), "shown session kept")
  H.eq(nil, out:buffer(b), "oldest hidden session evicted")
  assert(api.nvim_buf_is_valid(tbuf), "eviction never deletes terminals")

  H.eq(0, #vim.tbl_filter(function(w)
    return api.nvim_win_get_buf(w) == other
  end, api.nvim_list_wins()))
  H.eq(layout_wins, #api.nvim_list_wins(), "no extra windows")
  for _, fn in ipairs(unsub) do
    fn()
  end
  out:dispose()
  repl:dispose()
  out:dispose()
  assert(not api.nvim_buf_is_valid(abuf), "logs released")
  assert(api.nvim_buf_is_valid(tbuf), "terminal kept")
  assert(api.nvim_buf_is_valid(fake_repl.buf), "REPL kept")
  H.eq(nil, next(f.dap.listeners.after.event_output), "listener removed")
  layout:dispose()
  bridge:dispose()
end)
