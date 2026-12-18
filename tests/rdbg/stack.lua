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
  local function markers(a, b)
    H.eq(a, line(1):sub(1, 3))
    H.eq(b, line(2):sub(1, 3))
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
  H.eq(nil, line(2), "waiting state must not snapshot itself")
  mix.stackTrace.totalFrames = 40
  reply(mix.stackTrace)
  render()
  markers("->^", "   ")
  assert(line(1):find("mix main.rs:8", 1, true))
  assert(line(3):find("[no source]", 1, true))
  local off = bridge:subscribe(function(_, change)
    if change == "selection" then
      selections = selections + 1
    end
  end)
  api.nvim_win_call(win, function()
    vim.cmd("normal! j")
  end)
  render()
  H.eq(2, api.nvim_win_get_cursor(win)[1])
  H.eq(11, bridge:context().frame.id)
  H.eq(0, selections)
  H.eq(1, #f.log)
  assert(open(2))
  H.eq(1, selections)
  H.eq(12, bridge:context().frame.id)
  render()
  markers("-> ", "  ^")
  assert(bridge:return_to_pc())
  render()
  markers("->^", "   ")
  H.eq(2, selections)
  H.eq(2, api.nvim_win_get_cursor(win)[1], "cursor independent of inspection")

  local function request_page(start)
    f:expect("stackTrace", { threadId = 7, startFrame = start, levels = 32 })
    assert(open(start + 1))
    assert(not open(start + 1))
    render()
  end
  request_page(3)
  reply(nil, { message = "Read failed" })
  assert(line(4):find("Read failed", 1, true))
  request_page(3)
  local frames = {}
  for i = 1, 32 do
    frames[i] = { id = 13 + i, name = "caller", instructionPointerReference = "0xff00000000000001" }
  end
  reply({ stackFrames = frames, totalFrames = 40 })
  H.eq("0xff00000000000001", stack:row(35).address)
  assert(line(35):find("caller 0xff00000000000001", 1, true))
  assert(open(35))
  render()
  H.eq(45, bridge:context().frame.id)
  H.eq("  ^", line(35):sub(1, 3))
  H.eq(3, selections)
  request_page(35)
  show(threads)
  reply({ stackFrames = { { id = 46, name = "late" } } })
  H.eq(2, refreshes, "detached page cancelled")
  markers("->^", "   ")
  api.nvim_win_set_cursor(win, { 2, 0 })
  native.threads[2] = { id = 2, stopped = false }
  render()
  H.eq(3, api.nvim_win_get_cursor(win)[1], "worker follows insertion")
  assert(not open(1))
  native.threads[2] = nil
  render()
  H.eq(2, api.nvim_win_get_cursor(win)[1])
  local function select_worker()
    f:expect("stackTrace", { threadId = 8, startFrame = 0 })
    assert(open(2))
    assert(open(2))
  end
  local worker = { stackFrames = { { id = 91, name = "worker" } } }
  select_worker()
  assert(open(1))
  reply(worker)
  H.eq(4, selections, "late worker cannot override newer selection")
  H.eq(7, bridge:context().thread_id)
  render()
  select_worker()
  reply(worker)
  H.eq(5, selections)
  render()
  markers("-> ", "  ^")
  show(stack)
  H.eq("  ^", line(1):sub(1, 3))
  assert(line(1):find("worker", 1, true))
  show(threads)
  native.threads[8] = nil
  assert(not open(2))
  event("thread", { threadId = 8, reason = "exited" })
  render()
  H.eq(nil, threads:row(2))
  H.eq(6, selections)
  show(stack)
  markers("->^", "   ")
  local old = stack:row(2)
  table.remove(native.threads[7].frames, 2)
  assert(not stack:open(old), "vanished frame")
  render()
  H.eq(13, stack:row(2).data.frame_id)
  local previous = stack:row(1)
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
  assert(not open(2))
  reply(H.mix().stackTrace)
  render()
  assert(not stack:open(previous))
  assert(stack:row(1).id ~= previous.id)
  H.eq(nil, stack:row(4), "new stack does not inherit old pages")
  H.eq(7, selections)
  markers("->^", "   ")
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
  assert(line(2):find("mix", 1, true))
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
