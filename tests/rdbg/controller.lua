local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Controller = H.load("rdbg.controller")
  local Session = require("rdbg.session")

  -- Requiring is side-effect free; construction validates its collaborators.
  H.eq(false, pcall(Controller.new, { layout = {} }), "session required")
  H.eq(false, pcall(Controller.new, { session = {} }), "layout required")

  local fake = H.fake()
  local session = Session.new({ dap = fake.dap })

  -- Fake layout: records updates, places panels in real windows on demand.
  local layout = { listeners = {}, wins = {}, updates = {} }
  function layout:subscribe(fn)
    table.insert(self.listeners, fn)
    return function()
      self.listeners = {}
    end
  end
  function layout:update(ctx, change, scopes)
    table.insert(self.updates, { phase = ctx.phase, change = change, scopes = scopes })
  end
  function layout:win(id)
    return self.wins[id]
  end
  function layout:notify()
    for _, fn in ipairs(self.listeners) do
      fn()
    end
  end

  local log = {}
  local function panel(id, opts)
    opts = opts or {}
    local p = { id = id, renders = {}, attached = nil, disposed = false }
    function p:attach(win)
      table.insert(log, "attach " .. id)
      self.attached = win
    end
    function p:detach()
      table.insert(log, "detach " .. id)
      self.attached = nil
    end
    function p:render(ctx)
      table.insert(self.renders, ctx.phase)
    end
    function p:row() end
    function p:dispose()
      table.insert(log, "dispose " .. id)
      self.disposed = true
      if opts.dispose_error then
        error(opts.dispose_error)
      end
    end
    return p
  end

  local afters = {}
  local c = Controller.new({
    session = session,
    layout = layout,
    after = function(ctx, full, fresh)
      table.insert(afters, { phase = ctx.phase, full = full, fresh = vim.tbl_keys(fresh) })
    end,
  })

  -- add() validation: known, unique ids with the full panel interface.
  local stack, locals, output = panel("stack"), panel("locals"), panel("output")
  H.eq(stack, c:add(stack), "add returns panel")
  c:add(locals)
  c:add(output)
  local ok, err = pcall(c.add, c, panel("nope"))
  assert(not ok and err:find("unknown panel id nope", 1, true), err)
  ok, err = pcall(c.add, c, panel("stack"))
  assert(not ok and err:find("duplicate panel id stack", 1, true), err)
  local broken = panel("watch")
  broken.row = nil
  ok, err = pcall(c.add, c, broken)
  assert(not ok and err:find("lacks :row", 1, true), err)
  H.eq({ "stack", "locals", "output" }, c.order, "registration order")

  -- Nothing subscribes or flushes before start().
  H.eq(true, c:idle(), "idle before start")
  session:publish("data")
  layout:notify()
  H.eq(true, c:idle(), "no subscription before start")
  H.eq(0, c.stats.flushes, "no flush before start")

  -- No session: the first flush reads the idle state; hidden panels do not
  -- render, but output always collects.
  c:start()
  H.eq(false, c:idle(), "start schedules a flush")
  H.wait(function()
    return c:idle()
  end, "initial flush")
  H.eq(1, c.stats.flushes)
  H.eq({ { phase = "idle", change = "session" } }, layout.updates, "initial layout update")
  H.eq({}, stack.renders, "unplaced panel not rendered")
  H.eq({ "idle" }, output.renders, "output always renders")
  H.eq({ { phase = "idle", full = true, fresh = {} } }, afters)
  c:start() -- idempotent: no second subscription
  H.wait(function()
    return c:idle()
  end)
  H.eq(1, #layout.listeners, "single layout subscription")

  -- Running session: placements attach, render once, coalescing changes.
  local win = api.nvim_get_current_win()
  vim.cmd("split")
  local win2 = api.nvim_get_current_win()
  layout.wins.stack, layout.wins.locals = win, win2
  local s = fake:session()
  s.initialized = true
  s.threads = { [7] = { id = 7, name = "main" } }
  fake.dap.set_session(s)
  session:focus(s)
  session:publish("data")
  H.eq("running", session:context().phase)
  H.wait(function()
    return c:idle()
  end, "running flush")
  H.eq(2, c.stats.flushes, "session + data coalesced into one flush")
  H.eq({ phase = "running", change = "session" }, layout.updates[2], "highest-ranked change wins")
  H.eq({ "running" }, stack.renders)
  H.eq({ "running" }, locals.renders)
  H.eq(win, stack.attached)
  H.eq(win2, locals.attached)
  H.eq({ "attach stack", "attach locals" }, log)

  -- Stopped: every attached panel re-renders with the paused context.
  session:stop({ threadId = 7, reason = "breakpoint" }, 0)
  H.wait(function()
    return c:idle()
  end, "stop flush")
  H.eq({ phase = "paused", change = "stop" }, layout.updates[3])
  H.eq({ "running", "paused" }, stack.renders)
  H.eq({ "running", "paused" }, locals.renders)
  H.eq({ "idle", "running", "paused" }, output.renders)
  H.eq(2, c.stats.renders.stack)

  -- Layout-only change: moving a panel detaches before attaching, renders
  -- only the fresh placement and does not update the layout from the session.
  log = {}
  layout.wins.stack, layout.wins.locals = win2, win
  local updates = #layout.updates
  layout:notify()
  H.wait(function()
    return c:idle()
  end, "relayout")
  H.eq(updates, #layout.updates, "layout-only flush skips layout:update")
  H.eq({ "detach stack", "detach locals", "attach stack", "attach locals" }, log)
  H.eq({ "running", "paused", "paused" }, stack.renders)
  H.eq({ "idle", "running", "paused" }, output.renders, "hidden output not repainted on layout")
  local last = afters[#afters]
  table.sort(last.fresh)
  H.eq({ phase = "paused", full = false, fresh = { "locals", "stack" } }, last)

  -- Unplacing / invalid windows detach.
  log = {}
  layout.wins.stack, layout.wins.locals = nil, nil
  api.nvim_win_close(win2, true)
  layout:notify()
  H.wait(function()
    return c:idle()
  end, "invalid window")
  H.eq({ "detach stack", "detach locals" }, log)
  H.eq(nil, stack.attached)

  -- Resumed and terminated: phase transitions flow through the single path.
  log = {}
  layout.wins.stack = win
  session:running()
  H.wait(function()
    return c:idle()
  end)
  H.eq({ phase = "running", change = "phase" }, layout.updates[#layout.updates])
  H.eq("running", stack.renders[#stack.renders])
  H.eq({ "attach stack" }, log)
  session:finish("exited", 3)
  H.wait(function()
    return c:idle()
  end)
  H.eq({ phase = "exited", change = "phase" }, layout.updates[#layout.updates])
  H.eq("exited", stack.renders[#stack.renders])
  H.eq("exited", output.renders[#output.renders])
  H.eq("exited", afters[#afters].phase)
  fake.dap.set_session(nil)
  session:focus(nil)
  H.wait(function()
    return c:idle()
  end)
  H.eq("exited", session:context().phase, "exit survives session loss")

  -- Errors in a flush propagate but leave the controller usable.
  stack.render = function()
    error("boom")
  end
  ok, err = pcall(c.flush, c)
  H.eq(true, ok, "nothing pending: no render")
  c.full = true
  ok, err = pcall(c.flush, c)
  assert(not ok and err:find("boom", 1, true), tostring(err))
  H.eq(false, c.flushing, "flushing reset after error")
  stack.render = function(self, ctx)
    table.insert(self.renders, ctx.phase)
  end

  -- stop(): unsubscribes and drops pending work; panels stay intact.
  local flushes = c.stats.flushes
  session:publish("data")
  c:stop()
  vim.wait(20)
  H.eq(flushes, c.stats.flushes, "pending flush dropped by stop")
  session:publish("data")
  layout:notify()
  H.eq(true, c:idle(), "no refresh after stop")
  H.eq(0, #layout.listeners, "layout unsubscribed")
  H.eq(false, stack.disposed)

  -- dispose(): reverse order, aggregated errors, idempotent.
  local c2 = Controller.new({ session = session, layout = layout })
  local bad = panel("watch", { dispose_error = "nope" })
  c2:add(panel("stack"))
  c2:add(bad)
  log = {}
  ok, err = pcall(c2.dispose, c2)
  assert(not ok and err:find("dispose failed: watch:", 1, true), tostring(err))
  H.eq({ "dispose watch", "dispose stack" }, log)
  c2:dispose()
  H.eq({ "dispose watch", "dispose stack" }, log, "dispose idempotent")
  H.eq(false, pcall(c2.add, c2, panel("locals")), "add after dispose")
  c2:refresh("session")
  H.eq(true, c2:idle(), "refresh after dispose is a no-op")

  log = {}
  c:dispose()
  H.eq({ "dispose output", "dispose locals", "dispose stack" }, log)
  session:dispose()
end)
