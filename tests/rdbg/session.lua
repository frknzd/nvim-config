local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  H.load("rdbg.adapter")
  local Session = H.load("rdbg.session")
  local f, mix = H.fake(), H.mix()
  local dap, a, b = f.dap, f:session(), f:session()
  local win = vim.api.nvim_get_current_win()
  local defaults = dap.defaults.fallback
  defaults.switchbuf, defaults.terminal_win_cmd = "usetab", "split"
  local unrelated = function() end
  dap.listeners.after.event_stopped.other = unrelated
  dap.listeners.on_session.other = unrelated
  a.on_close.other = unrelated
  local routes, opts = {}, { dap = dap }
  opts.switchbuf = function(...)
    table.insert(routes, { ... })
  end
  opts.terminal_win_cmd = function()
    return 42, 12
  end
  local function event(s, name, body)
    f:event(s, name, body or {})
    f:deliver()
  end
  local function reply(i, body, err)
    f:reply(i, body, err)
    f:deliver()
  end
  local function flush()
    local done
    vim.schedule(function()
      done = true
    end)
    H.wait(function()
      return done
    end)
  end
  local function send(s, name, args, cb)
    f:expect(name, args)
    s:request(name, args, cb)
    return #f.log
  end
  -- Model the native handler, including request metadata and the nested
  -- requests issued between before/after listeners on the same response.
  local function stop(s)
    s.message_requests = {}
    s.threads[7] = { id = 7, stopped = true }
    s.event_stopped = function()
      s.stopped_thread_id = 7
      send(s, "stackTrace", { threadId = 7, startFrame = 0 }, function(_, body)
        s.threads[7].frames = body.stackFrames
        s.current_frame = body.stackFrames[1]
        defaults.switchbuf(123, 8, 3)
        local frame = s.current_frame
        local args = { frameId = frame.id }
        s.message_requests[s.seq] = args
        s:request("scopes", args, function(_, scopes)
          frame.scopes = scopes.scopes
          local variables = { variablesReference = 21 }
          s.message_requests[s.seq] = variables
          s:request("variables", variables, function(_, vars)
            frame.scopes[1].variables = vars.variables
          end)
        end)
      end)
    end
    event(s, "stopped", mix.stopped)
    return #f.log
  end
  local function stack(i, frames)
    f:expect("scopes", { frameId = frames.stackFrames[1].id })
    reply(i, frames)
    return #f.log
  end

  local old = Session.new(opts)
  H.eq("idle", old:context().phase)
  dap.set_session(a)
  local bridge = Session.new(opts)
  old:dispose()
  local function ctx()
    return bridge:context()
  end
  H.eq("starting", ctx().phase)
  H.eq({ 42, 12 }, { defaults.terminal_win_cmd(a.config) })
  local hidden, hidden_win = defaults.terminal_win_cmd(b.config)
  assert(vim.api.nvim_buf_is_valid(hidden) and not hidden_win)
  vim.api.nvim_buf_delete(hidden, { force = true })
  local changes = {}
  local off = bridge:subscribe(function(c, change)
    table.insert(changes, change)
    c.capabilities.bad = true
  end)
  event(a, "initialized")
  H.eq("running", ctx().phase)
  local first = stop(a)
  H.eq(1, ctx().stop_id)
  H.eq(nil, ctx().frame)
  H.eq("breakpoint", ctx().reason)
  local scopes = stack(first, mix.stackTrace)
  H.eq({ "phase", "stop", "selection" }, changes)
  H.eq({ { 123, 8, 3 } }, routes)
  H.eq(nil, ctx().capabilities.bad)
  local copy = ctx()
  copy.frame.name = "spoof"
  H.eq("mix", ctx().frame.name)
  assert(ctx().session == a)
  local native
  bridge:request(ctx(), "scopes", { frameId = 11 }, function(_, body)
    native = body
  end)
  f:expect("variables", { variablesReference = 21 })
  reply(scopes, mix.scopes)
  flush()
  H.eq(mix.scopes, native)
  local value
  bridge:request(ctx(), "variables", { variablesReference = 21 }, function(_, body)
    value = body
  end)
  reply(#f.log, mix.variables[21])
  flush()
  H.eq(mix.variables[21], value)
  H.eq(mix.variables[21].variables, ctx().frame.scopes[1].variables)

  local writes = 0
  local function stale()
    writes = writes + 1
  end
  local function read()
    f:expect("evaluate")
    local cancel = bridge:request(ctx(), "evaluate", {}, stale)
    return #f.log, cancel
  end
  local cancelled, cancel = read()
  reply(cancelled, {})
  cancel()
  local stale_ctx, delayed = ctx(), read()
  reply(delayed, {})
  changes = {}
  assert(bridge:select_frame(7, mix.stackTrace.stackFrames[2]))
  assert(bridge:select_frame(7, ctx().frame))
  H.eq({ "selection" }, changes)
  H.eq(11, ctx().stopped_frame.id)
  H.eq(12, ctx().frame.id)
  H.eq(11, a.current_frame.id)
  f:expect("scopes", { frameId = 12 })
  local scopes_received = 0
  for _ = 1, 2 do
    bridge:request(ctx(), "scopes", { frameId = 12 }, function()
      scopes_received = scopes_received + 1
    end)
  end
  reply(#f.log, { scopes = {} })
  flush()
  H.eq(2, scopes_received)
  bridge:request(stale_ctx, "evaluate", {}, stale)
  local before_step = read()
  local clearing = read()
  reply(clearing, {})
  a.threads[7].stopped = false
  flush()
  H.eq(0, writes)
  reply(send(a, "next", { threadId = 7 }), {})
  H.eq("running", ctx().phase)
  reply(before_step, {})
  bridge:request(ctx(), "evaluate", {}, stale)
  local second = stop(a)
  H.eq(nil, ctx().frame)
  local next_stack = H.mix().stackTrace
  next_stack.stackFrames[2].id = 77
  stack(second, next_stack)
  H.eq(77, ctx().frame.id, "retain unique caller, not id")
  H.eq(2, ctx().stop_id)
  local late_step = send(a, "stepIn", { threadId = 7 })
  local third = stop(a)
  reply(late_step, {})
  H.eq("paused", ctx().phase)
  local different = H.mix().stackTrace
  different.stackFrames[2].id, different.stackFrames[2].name = 77, "other"
  stack(third, different)
  H.eq(11, ctx().frame.id, "recycled caller id")
  a.threads[8] = { stopped = false }
  assert(not bridge:select_thread(8))
  a.threads[8].stopped = true
  f:expect("stackTrace", { threadId = 8, startFrame = 0 })
  changes = {}
  assert(bridge:select_thread(8))
  assert(bridge:select_thread(8))
  reply(#f.log, { stackFrames = { { id = 11, name = "background" } } })
  flush()
  H.eq({ "selection" }, changes)
  H.eq(8, ctx().thread_id)
  H.eq(7, a.stopped_thread_id)
  assert(bridge:return_to_pc())
  H.eq(7, ctx().thread_id)
  assert(bridge:select_thread(8))
  a.threads[8] = nil
  event(a, "thread", { reason = "exited", threadId = 8 })
  H.eq(7, ctx().thread_id)
  local outgoing = read()
  local stale_stack = stop(a)
  -- Simulate dap.sessions changing focus in an after-event listener.
  dap.listeners.after.event_stopped.auto = function(s)
    dap.set_session(s)
  end
  local b_stack = stop(b)
  dap.listeners.after.event_stopped.auto = nil
  H.eq(nil, a.on_close["rdbg.session"])
  H.eq(1, ctx().stop_id)
  H.eq("breakpoint", ctx().reason)
  stack(b_stack, H.mix().stackTrace)
  local route_count = #routes
  stack(stale_stack, H.mix().stackTrace)
  H.eq(route_count, #routes)
  reply(outgoing, {})
  event(a, "exited", { exitCode = 4 })
  a:close()
  flush()
  H.eq(0, writes)
  assert(ctx().session == b)
  H.eq("paused", ctx().phase)
  local failed
  f:expect("evaluate")
  bridge:request(ctx(), "evaluate", {}, function(err)
    failed = err.message
  end)
  reply(#f.log, nil, { message = "unavailable" })
  flush()
  H.eq("unavailable", failed)
  local late = read()
  event(b, "continued")
  H.eq("running", ctx().phase)
  event(b, "exited", { exitCode = 0 })
  event(b, "exited", { exitCode = 2 })
  event(b, "terminated")
  H.eq(0, ctx().exit_code)
  H.eq("exited", ctx().phase)
  reply(send(b, "restart", {}), {})
  H.eq(0, ctx().stop_id)
  H.eq(nil, ctx().exit_code)
  reply(late, {})
  stack(stop(b), H.mix().stackTrace)
  reply(read(), {})
  b:close()
  flush()
  H.eq("disconnected", ctx().phase)
  local c = f:session()
  dap.set_session(c)
  reply(send(c, "launch", {}), nil, { message = "adapter failed" })
  c:close()
  flush()
  H.eq("error", ctx().phase)
  H.eq("adapter failed", ctx().reason)
  dap.set_session(nil)
  H.eq("error", ctx().phase)
  -- js-debug focuses a startDebugging child with no cwd of its own.
  local launch, child, d = f:session(), f:session(), f:session()
  local root = assert(vim.uv.fs_realpath("tests"))
  launch.config.cwd = root
  dap.set_session(launch)
  child.parent, child.config.cwd = launch, nil
  dap.set_session(child)
  H.eq(root, ctx().root, "child inherits launch root")
  launch.config.cwd = nil -- the launch root is already fixed
  d.parent = child
  dap.set_session(d)
  H.eq(root, ctx().root, "nested target cannot override launch root")
  stack(stop(d), H.mix().stackTrace)
  off()
  off()
  local last = read()
  reply(last, {})
  bridge:dispose()
  bridge:dispose()
  flush()
  H.eq(0, writes)
  H.eq("usetab", defaults.switchbuf)
  H.eq("split", defaults.terminal_win_cmd)
  H.eq({ other = unrelated }, dap.listeners.on_session)
  H.eq({}, d.on_close)
  for _, side in ipairs({ "before", "after" }) do
    for name, listeners in pairs(dap.listeners[side]) do
      local keep = side == "after" and name == "event_stopped"
      H.eq(keep and { other = unrelated } or {}, listeners, side .. "." .. name)
    end
  end
  H.eq(win, vim.api.nvim_get_current_win())
end)
