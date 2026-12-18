local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Session = H.load("rdbg.session")
  local Panel = H.load("rdbg.stack")
  local api = vim.api
  local f, mix = H.fake(), H.mix()
  local native = f:session()
  local bridge = Session.new({ dap = f.dap })
  local function event(name, body)
    f:event(native, name, body)
    f:deliver()
  end
  local function reply(body, err)
    f:reply(#f.log, body, err)
    f:deliver()
    local done
    vim.schedule(function()
      done = true
    end)
    H.wait(function()
      return done
    end)
  end
  local focus = api.nvim_get_current_win()
  vim.cmd("vsplit")
  local win = api.nvim_get_current_win()
  api.nvim_set_current_win(focus)
  local layout = {
    win = function(self, id)
      return self.active == id and win or nil
    end,
  }
  local active, selections, refreshes = nil, 0, 0
  local function render()
    active:render(bridge:context())
  end
  local function new(id)
    return Panel.new({
      id = id,
      session = bridge,
      layout = layout,
      refresh = function()
        refreshes = refreshes + 1
        render()
      end,
    })
  end
  local stack, threads = new("stack"), new("threads")
  vim.wo[win].number, vim.wo[win].signcolumn, vim.wo[win].statuscolumn = true, "yes", "%l " -- source-window gutter
  local function show(panel)
    if active then
      active:detach()
    end
    active, layout.active = panel, panel.id
    panel:attach(win)
    render()
    H.eq("rdbg_" .. panel.id, vim.bo[api.nvim_win_get_buf(win)].filetype)
    H.eq({ false, false, "no", "" }, { vim.wo[win].number, vim.wo[win].relativenumber, vim.wo[win].signcolumn, vim.wo[win].statuscolumn }, "no gutter")
  end
  local function line(n)
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), n - 1, n, false)[1]
  end
  local function open(n)
    return active:open(active:row(n))
  end
  local function mark(n)
    local t = vim.trim(line(n) or "")
    for _, m in ipairs({ "➜", "◆" }) do
      if vim.startswith(t, m) then
        return m
      end
    end
    return " "
  end
  local function markers(a, b, first)
    first = first or 2
    H.eq({ a, b }, { mark(first), mark(first + 1) })
  end
  local function find(text)
    for n = 1, api.nvim_buf_line_count(api.nvim_win_get_buf(win)) do
      if line(n):find(text, 1, true) then
        return n
      end
    end
  end
  local function hl(n, group)
    for _, m in ipairs(api.nvim_buf_get_extmarks(0 + api.nvim_win_get_buf(win), active.ns, { n - 1, 0 }, { n - 1, -1 }, { details = true })) do
      if m[4].hl_group == group then
        return true
      end
    end
  end
  show(stack)
  H.eq("idle", line(1))
  f.dap.set_session(native)
  render()
  H.eq("starting", line(1))
  native.event_stopped = function()
    native.stopped_thread_id = 7
    native.threads[7] = { id = 7, name = "main", stopped = true }
    native.threads[8] = { id = 8, name = "worker", stopped = true }
    native:request("stackTrace", { threadId = 7, startFrame = 0 }, function(_, body)
      native.threads[7].frames = body.stackFrames
      native.current_frame = body.stackFrames[1]
    end)
  end
  f:expect("stackTrace")
  event("stopped", mix.stopped)
  render()
  render()
  H.eq(1, #f.log, "join native stack, no eager request")
  assert(line(2):find("Waiting for stack", 1, true))
  H.eq(nil, line(4), "waiting state must not snapshot itself")
  mix.stackTrace.totalFrames = 40
  reply(mix.stackTrace)
  render()
  -- Thread groups: stopped thread expanded, others collapsed with state.
  H.eq('󰓦 Thread 7 "main" ▾', vim.trim(line(1)))
  H.eq("thread", stack:row(1).data.kind)
  markers("➜", " ")
  assert(line(2):find("^  ➜ mix +main%.rs:8$"), line(2))
  H.eq(api.nvim_win_get_width(win), vim.fn.strdisplaywidth(line(2)), "location right-aligned")
  assert(hl(2, "RdbgPC") and hl(2, "RdbgDim"))
  -- External code (no source) collapses; Enter toggles it, frames dimmed.
  H.eq("    [External Code] (1 frames) ▸", line(4))
  assert(open(4))
  H.eq("[External Code] (1 frames) ▾", vim.trim(line(4)))
  assert(line(5):find("_start", 1, true) and line(5):find("[no source]", 1, true))
  assert(hl(5, "RdbgDim"))
  H.eq(13, stack:row(5).data.frame_id)
  assert(stack:expand(stack:row(4)))
  assert(line(5):find("More frames", 1, true))
  H.eq('󰓦 Thread 8 "worker" (stopped) ▸', vim.trim(line(6)))
  -- Narrow window truncates the name, keeps location.
  local wide = api.nvim_win_get_width(win)
  api.nvim_win_set_width(win, 16)
  native.threads[7].frames[1].name = "a_really_long_function_name"
  render()
  assert(line(2):find("…%s+main%.rs:8$"), line(2))
  native.threads[7].frames[1].name = "mix"
  api.nvim_win_set_width(win, wide)
  render()
  local off = bridge:subscribe(function(_, change)
    if change == "selection" then
      selections = selections + 1
    end
  end)
  api.nvim_win_set_cursor(win, { 1, 0 })
  api.nvim_win_call(win, function()
    vim.cmd("normal! j")
  end)
  render()
  H.eq(2, api.nvim_win_get_cursor(win)[1])
  H.eq(11, bridge:context().frame.id)
  H.eq(0, selections)
  H.eq(1, #f.log)
  assert(open(3))
  H.eq(1, selections)
  H.eq(12, bridge:context().frame.id)
  render()
  markers("➜", "◆")
  assert(hl(3, "RdbgFrameSelected"))
  assert(bridge:return_to_pc())
  render()
  markers("➜", " ")
  H.eq(2, selections)
  H.eq(2, api.nvim_win_get_cursor(win)[1], "cursor independent of inspection")

  local function request_page(start, n)
    f:expect("stackTrace", { threadId = 7, startFrame = start, levels = 32 })
    assert(open(n))
    assert(not open(n))
    render()
  end
  request_page(3, 5)
  reply(nil, { message = "Read failed" })
  assert(line(5):find("Read failed", 1, true))
  request_page(3, 5)
  local frames = {}
  for i = 1, 32 do
    frames[i] = { id = 13 + i, name = "caller", instructionPointerReference = "0xff00000000000001" }
  end
  reply({ stackFrames = frames, totalFrames = 40 })
  H.eq("    [External Code] (33 frames) ▸", line(4))
  assert(open(4))
  H.eq("0xff00000000000001", stack:row(37).address)
  assert(line(37):find("caller +0xff00000000000001"))
  assert(open(37))
  render()
  H.eq(45, bridge:context().frame.id)
  H.eq("◆", mark(37))
  H.eq(3, selections)
  request_page(35, 38)
  local before = refreshes
  show(threads)
  reply({ stackFrames = { { id = 46, name = "late" } } })
  H.eq(before, refreshes, "detached page cancelled")
  -- Threads table.
  assert(line(1):find("│ ID │ Name   │ State   │ Location", 1, true), line(1))
  assert(hl(1, "RdbgHeader"))
  assert(line(2):find("➜ │  7 │ main   │ stopped │ mix", 1, true), line(2))
  assert(line(3):find("│  8 │ worker │ stopped │ ", 1, true), line(3))
  markers("➜", " ")
  api.nvim_win_set_cursor(win, { 3, 0 })
  native.threads[2] = { id = 2, stopped = false }
  render()
  H.eq(4, api.nvim_win_get_cursor(win)[1], "worker follows insertion")
  assert(line(2):find("running", 1, true))
  assert(not open(2))
  native.threads[2] = nil
  render()
  H.eq(3, api.nvim_win_get_cursor(win)[1])
  local function select_worker()
    f:expect("stackTrace", { threadId = 8, startFrame = 0 })
    assert(open(3))
    assert(open(3))
  end
  local worker = { stackFrames = { { id = 91, name = "worker" } } }
  select_worker()
  assert(open(2))
  reply(worker)
  H.eq(4, selections, "late worker cannot override newer selection")
  H.eq(7, bridge:context().thread_id)
  render()
  select_worker()
  reply(worker)
  H.eq(5, selections)
  render()
  markers(" ", "➜")
  show(stack)
  local w = find("◆ worker")
  H.eq("◆", mark(w))
  H.eq(91, stack:row(w).data.frame_id)
  show(threads)
  native.threads[8] = nil
  assert(not open(3))
  event("thread", { threadId = 8, reason = "exited" })
  render()
  H.eq(nil, threads:row(3))
  H.eq(6, selections)
  show(stack)
  markers("➜", " ")
  local old = stack:row(3)
  table.remove(native.threads[7].frames, 2)
  assert(not stack:open(old), "vanished frame")
  render()
  H.eq("external", stack:row(3).data.kind)
  local previous = stack:row(2)
  event("continued", { allThreadsContinued = true })
  render()
  assert(line(1):match("running.*stale"))
  assert(not open(2))
  -- A new stop may reuse frame IDs. Retain a read-only snapshot while
  -- waiting, then never resolve a target from the previous stop by ID.
  f:expect("stackTrace")
  event("stopped", mix.stopped)
  render()
  assert(line(1):find("stale", 1, true))
  assert(not open(4))
  reply(H.mix().stackTrace)
  render()
  assert(not stack:open(previous))
  assert(stack:row(2).id ~= previous.id)
  H.eq("external", stack:row(4).data.kind, "new stack does not inherit old pages")
  H.eq(7, selections)
  markers("➜", " ")
  -- Expanding another stopped thread fetches its stack lazily.
  H.eq('󰓦 Thread 8 "worker" (stopped) ▸', vim.trim(line(5)))
  f:expect("stackTrace", { threadId = 8, startFrame = 0 })
  local n = #f.log
  assert(open(5))
  H.eq(n + 1, #f.log)
  reply({ stackFrames = { { id = 92, name = "lazy", source = { path = vim.fn.getcwd() .. "/src/w.rs" }, line = 3 } } })
  H.eq('󰓦 Thread 8 "worker" ▾', vim.trim(line(5)))
  assert(line(6):find("lazy +w%.rs:3$"), line(6))
  H.eq(nil, bridge.stacks[8], "panel never writes the session stop cache")
  assert(open(5))
  H.eq(nil, line(6))
  H.eq(7, selections)
  show(threads)
  local saved = native.threads
  native.threads = {}
  render()
  H.eq("No threads", line(1))
  assert(not open(1))
  native.threads = saved
  render()
  show(stack)
  H.eq(native, f.dap.session())
  show(threads)
  select_worker()
  show(stack)
  event("exited", { exitCode = 0 })
  f.dap.set_session(nil)
  reply(worker)
  H.eq(nil, f.dap.session(), "late selection cannot refocus a closed session")
  render()
  assert(line(1):match("exited 0.*stale"))
  assert(line(3):find("mix", 1, true))
  H.eq(7, selections)
  H.eq(11, native.current_frame.id)
  H.eq(7, native.stopped_thread_id)
  H.eq(focus, api.nvim_get_current_win())
  for _, request in ipairs(f.log) do
    H.eq("stackTrace", request.command)
  end
  off()
  stack:dispose()
  threads:dispose()
  stack:dispose()
  bridge:dispose()
end)
