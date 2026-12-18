-- Exception stops: stopped-event text, optional exceptionInfo, stale replies.
local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api
H.run(function()
  local Session = H.load("rdbg.session")
  local Layout = H.load("rdbg.layout")
  local f = H.fake()
  local dap = f.dap
  local s = f:session()
  s.initialized = true
  dap.set_session(s)
  local bridge = Session.new({ dap = dap })
  local changes = {}
  bridge:subscribe(function(_, change)
    table.insert(changes, change)
  end)
  local function ctx()
    return bridge:context()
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
  local function deliver()
    f:deliver()
    flush()
  end
  s.threads[7] = { id = 7, stopped = true }
  s.event_stopped = function(_, body)
    s.stopped_thread_id = body.threadId
    s.threads[7].stopped = true
  end
  -- Returns the log index of the exceptionInfo request when one is expected.
  local function stop(body, expect_info)
    if expect_info then
      f:expect("exceptionInfo", { threadId = 7 })
    end
    local before = #f.log
    f:event(s, "stopped", vim.tbl_extend("force", { threadId = 7 }, body))
    deliver()
    H.eq(expect_info and before + 1 or before, #f.log, "exceptionInfo requests")
    return #f.log
  end
  local info = {
    exceptionId = "E1",
    description = "description",
    breakMode = "always",
    details = {
      typeName = "ValueError",
      message = "bad\nvalue",
      innerException = { { typeName = "IOError", message = "disk" }, { message = "ignored sibling" } },
    },
  }

  -- Unsupported adapter: never request, degrade to stopped-event text.
  stop({ reason = "exception", text = "TypeError", description = "boom" }, false)
  H.eq({ type = "TypeError", message = "boom" }, ctx().exception)
  H.eq("exception", ctx().reason)
  stop({ reason = "exception" }, false)
  H.eq(nil, ctx().exception, "no information: reason only")
  stop({ reason = "breakpoint", text = "ignored" }, false)
  H.eq(nil, ctx().exception)

  s.capabilities.supportsExceptionInfoRequest = true
  stop({ reason = "breakpoint" }, false)
  -- Supported: request once; selection changes keep the reply.
  local req = stop({ reason = "exception", text = "TypeError", description = "Paused on exception" }, true)
  H.eq({ type = "TypeError", message = "Paused on exception" }, ctx().exception)
  assert(bridge:select_frame(7, { id = 3, name = "caller" }))
  changes = {}
  f:reply(req, vim.deepcopy(info))
  deliver()
  H.eq({ "data" }, changes)
  H.eq({ type = "ValueError", message = "bad value", details = "caused by IOError: disk" }, ctx().exception)
  H.eq(3, ctx().frame.id)

  -- Error replies keep the stopped-event fallback.
  req = stop({ reason = "exception", text = "TypeError" }, true)
  f:reply(req, nil, { message = "nope" })
  deliver()
  H.eq({ type = "TypeError" }, ctx().exception)

  -- Missing details fall back to exceptionId/description.
  req = stop({ reason = "exception" }, true)
  f:reply(req, { exceptionId = "SIGSEGV", description = "invalid address" })
  deliver()
  H.eq({ type = "SIGSEGV", message = "invalid address" }, ctx().exception)

  -- Resume discards a late reply.
  req = stop({ reason = "exception", text = "Old" }, true)
  f:event(s, "continued", { threadId = 7 })
  deliver()
  H.eq("running", ctx().phase)
  H.eq(nil, ctx().exception)
  changes = {}
  f:reply(req, vim.deepcopy(info))
  deliver()
  H.eq({}, changes, "late reply after resume")
  H.eq(nil, ctx().exception)

  -- A new stop discards the previous stop's reply.
  local old = stop({ reason = "exception", text = "Old" }, true)
  local new = stop({ reason = "exception", text = "New" }, true)
  f:reply(old, vim.deepcopy(info))
  f:reply(new, { exceptionId = "Fresh" })
  f:deliver()
  deliver()
  H.eq({ type = "Fresh" }, ctx().exception)

  -- Reply scheduled before the thread resumes is rechecked after scheduling.
  req = stop({ reason = "exception", text = "Old" }, true)
  f:reply(req, vim.deepcopy(info))
  f:deliver()
  s.threads[7].stopped = false
  flush()
  H.eq({ type = "Old" }, ctx().exception)

  -- Don't ask about a thread that is no longer stopped.
  s.event_stopped = function(_, body)
    s.stopped_thread_id = body.threadId
    s.threads[7].stopped = false
  end
  stop({ reason = "exception", text = "Gone" }, false)
  H.eq({ type = "Gone" }, ctx().exception)

  -- Winbar: type, message and details; degrade to reason when narrow.
  vim.o.columns, vim.o.lines = 200, 50
  local layout = Layout.new()
  local paused = {
    phase = "paused",
    session = {},
    session_id = 9,
    reason = "exception",
    exception = { type = "ValueError", message = "bad value", details = "caused by IOError: disk" },
    frame = { name = "fn", source = { path = "/src/a.rs" }, line = 4 },
  }
  layout:update(paused, "stop")
  layout:show()
  local function bar()
    local win = layout:win("source")
    return api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  end
  assert(
    bar():find("paused: exception ValueError: bad value (caused by IOError: disk) #9", 1, true),
    bar()
  )
  api.nvim_win_set_width(layout:win("source"), 40)
  layout:update(paused, "data")
  assert(bar():find("paused: exception", 1, true), bar())
  assert(not bar():find("IOError", 1, true), bar())
  layout:dispose()
  bridge:dispose()
end)
