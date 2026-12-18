local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Actions = H.load("rdbg.actions")
  local Breakpoints = require("rdbg.breakpoints")
  local Assembly = require("rdbg.disassembly")
  local types = require("rdbg.types")
  local fake = H.fake()
  local dap, s = fake.dap, fake:session()
  local mix = H.mix()

  -- Pinned dap cfa2d58f public execution API shape; record exact payloads.
  local calls = {}
  local function record(name)
    return function(opts)
      table.insert(calls, { name, vim.deepcopy(opts) })
    end
  end
  for _, name in ipairs({ "continue", "terminate", "step_over", "step_into", "step_out" }) do
    dap[name] = record(name)
  end
  function dap.run_to_cursor()
    -- Native reads current buffer and cursor line.
    table.insert(calls, { "run_to_cursor", { buf = api.nvim_get_current_buf(), line = api.nvim_win_get_cursor(0)[1] } })
  end
  local entries = {}
  local bp = {
    get = function()
      return vim.deepcopy(entries)
    end,
  }
  function dap.clear_breakpoints()
    entries = {}
  end
  function dap.set_breakpoint(condition, hit, log)
    local buf, line = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1]
    entries[buf] = { { buf = buf, line = line, condition = condition, hitCondition = hit, logMessage = log } }
  end
  function dap.toggle_breakpoint()
    local buf = api.nvim_get_current_buf()
    if entries[buf] then
      entries[buf] = nil
    else
      dap.set_breakpoint()
    end
  end

  local state = { phase = "idle", generation = 0, stop_id = 0, capabilities = {} }
  local session = {}
  function session:context()
    local ctx = vim.deepcopy(state)
    ctx.session = state.session
    return ctx
  end
  function session:request(ctx, command, args, cb)
    ctx.session:request(command, args, cb)
    return function() end
  end
  local function pause()
    dap.set_session(s)
    s.stopped_thread_id = 7
    s.threads[7] = { id = 7, stopped = true }
    state.session, state.session_id, state.phase = s, s.id, "paused"
    state.frame, state.stopped_frame = mix.stackTrace.stackFrames[1], mix.stackTrace.stackFrames[1]
    state.capabilities = s.capabilities
  end

  -- Windows: editing (outside debug), source, assembly, locals, breakpoints.
  local editing = api.nvim_get_current_win()
  local edit_buf = api.nvim_get_current_buf()
  api.nvim_buf_set_name(edit_buf, H.state .. "/lib.rs")
  api.nvim_buf_set_lines(edit_buf, 0, -1, false, { "pub fn lib() {}", "" })
  local wins = {}
  for _, view in ipairs({ "source", "assembly", "locals", "breakpoints" }) do
    vim.cmd("vsplit")
    wins[view] = api.nvim_get_current_win()
  end
  local src = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(src, H.state .. "/main.rs")
  api.nvim_buf_set_lines(src, 0, -1, false, { "fn main() {", "  let x = 1;", "  x", "}" })
  api.nvim_win_set_buf(wins.source, src)
  local layout = { shown = {} }
  function layout:win(view)
    return wins[view]
  end
  function layout:view(win)
    for view, w in pairs(wins) do
      if w == win then
        return view
      end
    end
  end
  function layout:active()
    return self:view(api.nvim_get_current_win())
  end
  function layout:show_view(view)
    table.insert(self.shown, view)
  end

  local refresh = function() end
  local asm = Assembly.new({ session = session, layout = layout, refresh = refresh })
  asm:attach(wins.assembly)
  local locals = {
    rows = { { id = "x", line = 1 }, { id = "pair", line = 2, expandable = true } },
    opened = {},
  }
  function locals:row(line)
    return self.rows[line]
  end
  function locals:expand(row)
    table.insert(self.opened, row.id)
    return true
  end
  local panels = { assembly = asm, locals = locals }
  panels.breakpoints = Breakpoints.new({
    session = session,
    layout = layout,
    refresh = refresh,
    dap = dap,
    breakpoints = bp,
    assembly = asm,
    jump_source = function() end,
  })

  local registry = Actions.new({ session = session, layout = layout, panels = panels, dap = dap })
  local function focus(view, line, col)
    local win = view and wins[view] or editing
    api.nvim_set_current_win(win)
    if line then
      api.nvim_win_set_cursor(win, { line, col or 0 })
    end
  end
  local function fails(reason, id, target)
    local n = #calls
    local ok, why = registry:dispatch(id, target)
    assert(not ok, id .. " should be rejected")
    H.eq(reason, why, id .. " reason")
    H.eq(n, #calls, id .. " executed nothing")
  end

  -- Registry: order, duplicate rejection, validation.
  local ids = vim.tbl_map(function(a)
    return a.id
  end, registry:list())
  H.eq(Actions.core_ids, ids, "core order")
  H.eq({ "<F9>" }, registry:get("breakpoint.toggle").keys)
  local ok, err = pcall(registry.register, registry, { id = "continue", label = "x", run = function() end })
  assert(not ok and err:find("duplicate action id continue", 1, true), err)
  assert(not pcall(registry.register, registry, { id = "", label = "x", run = function() end }))
  assert(not pcall(registry.register, registry, { id = "bad", label = "x", run = function() end, needs = "x" }))
  registry:list()[1].label = "mutated"
  H.eq("Start / Continue", registry:list()[1].label, "list returns copies")

  -- Integration example for .13/.14: view.<id>, row handlers, keys, mouse, labels.
  for _, view in ipairs(types.views) do
    registry:register({
      id = "view." .. view,
      label = "Show " .. view,
      inactive = true,
      run = function()
        layout:show_view(view)
      end,
    })
  end
  registry:register(Actions.row_action({
    id = "row.expand",
    label = "Expand",
    views = { "locals", "watch", "registers" },
    method = "expand",
  }))
  ids = vim.tbl_map(function(a)
    return a.id
  end, registry:list())
  H.eq("view.source", ids[#Actions.core_ids + 1], "stable append order")
  H.eq("row.expand", ids[#ids])
  H.eq(
    ids,
    vim.tbl_map(function(a)
      return a.id
    end, registry:list()),
    "stable list"
  )
  fails("Unknown action: nope", "nope")

  -- Label click on inactive tab: locals label in the window currently showing breakpoints.
  assert(registry:dispatch("view.locals", { win = wins.breakpoints, view = "locals" }))
  H.eq({ "locals" }, layout.shown)
  -- Mouse on an inactive view must not reach row handlers.
  fails("View is not visible", "row.expand", { win = wins.breakpoints, view = "locals" })
  fails("View is no longer shown in that window", "row.expand", { win = wins.breakpoints, view = "locals", line = 2 })
  -- Mouse on active view row, then keyboard from focus.
  assert(registry:dispatch("row.expand", { win = wins.locals, line = 2, col = 0 }))
  focus("locals", 1)
  assert(registry:dispatch("row.expand"))
  H.eq({ "pair", "x" }, locals.opened)
  fails("Expand is not available in this view", "row.expand", { win = wins.source, line = 1 })
  -- Stale row: palette captured target, then the row under it changed.
  focus("locals", 2)
  local captured = registry:target()
  H.eq("pair", captured.row.id)
  locals.rows[2] = { id = "other", line = 2 }
  fails("Selection changed; try again", "row.expand", captured)
  locals.rows[2] = { id = "pair", line = 2 }
  assert(registry:dispatch("row.expand", captured))
  fails("Line is no longer available", "row.expand", { win = wins.locals, line = 99 })
  local closed = api.nvim_open_win(api.nvim_create_buf(false, true), false, { split = "below" })
  api.nvim_win_close(closed, true)
  fails("Window is no longer available", "row.expand", { win = closed, line = 1 })
  fails("Window content changed", "breakpoint.toggle", { win = wins.source, buf = edit_buf })
  -- Moved view: Locals now lives in the navigation window; focus resolves by view.
  local nav, home = wins.breakpoints, wins.locals
  wins.locals, wins.breakpoints = nav, nil
  focus("locals", 1)
  assert(registry:dispatch("row.expand"))
  H.eq("x", locals.opened[#locals.opened], "moved view")
  fails("View is no longer shown in that window", "row.expand", { win = home, view = "locals", line = 1 })
  wins.locals, wins.breakpoints = home, nav

  -- Idle: F5 starts, everything else explains and does nothing.
  focus("source", 2)
  H.eq({ true }, { registry:status("continue") })
  assert(registry:dispatch("continue"))
  H.eq({ "continue", nil }, calls[#calls])
  fails("No debug session", "step_over")
  fails("No debug session", "terminate")
  fails("No debug session", "pause")
  fails("No debug session", "run_to_cursor")
  fails("Select an instruction", "breakpoint.toggle", { win = wins.assembly, line = 1 })

  -- Pause requires a running session that is still focused at dispatch.
  dap.set_session(s)
  state.session, state.session_id, state.phase = s, s.id, "starting"
  fails("Debug session is starting", "pause")
  for _, phase in ipairs({ "paused", "exited", "disconnected", "error" }) do
    state.phase = phase
    fails("Program is not running", "pause")
  end
  state.phase = "running"
  dap.pause = record("pause")
  assert(registry:status("pause"))
  dap.set_session(fake:session())
  fails("No debug session", "pause")
  dap.set_session(s)
  s.stopped_thread_id = 7
  fails("Program is not running", "pause")
  s.stopped_thread_id = nil
  dap.pause = function()
    error("interrupt failed", 0)
  end
  fails("Pause failed: interrupt failed", "pause")
  dap.pause = record("pause")
  local before_pause = #calls
  assert(registry:dispatch("pause"))
  H.eq(before_pause + 1, #calls)
  H.eq({ "pause" }, calls[#calls])
  H.eq("running", state.phase)

  H.eq({ false, "Program is running" }, { registry:status("continue") })
  fails("Program is running", "continue")
  fails("Program is running", "step_into")
  assert(registry:dispatch("terminate"))
  H.eq({ "terminate", nil }, calls[#calls])

  -- Paused: contextual source steps carry explicit statement granularity.
  pause()
  focus("source", 2)
  assert(registry:dispatch("step_over"))
  H.eq({ "step_over", { granularity = "statement" } }, calls[#calls])
  assert(registry:dispatch("step_into", { view = "locals" }))
  H.eq({ "step_into", { granularity = "statement" } }, calls[#calls])
  focus(nil, 1)
  assert(registry:dispatch("step_over"))
  H.eq({ "step_over", { granularity = "statement" } }, calls[#calls], "editing tab")
  -- Assembly without capability: refuse, no source fallback.
  focus("assembly")
  fails("Adapter does not support instruction stepping", "step_over")
  fails("Adapter does not support instruction stepping", "step_into")
  s.capabilities.supportsSteppingGranularity = true
  assert(registry:dispatch("step_over"))
  H.eq({ "step_over", { granularity = "instruction" } }, calls[#calls])
  assert(registry:dispatch("step_into"))
  H.eq({ "step_into", { granularity = "instruction" } }, calls[#calls])
  assert(registry:dispatch("step_out"))
  H.eq({ "step_out", { granularity = "statement" } }, calls[#calls])
  fails("View is not visible", "step_over", { win = wins.source, view = "assembly" })
  -- Pinned _step clears stopped_thread_id; a second step before stop is refused.
  s.stopped_thread_id = nil
  fails("Program is running", "step_over")
  s.stopped_thread_id = 7
  -- Another focused dap session makes our snapshot stale.
  local other = fake:session()
  dap.set_session(other)
  fails("No debug session", "step_over")
  dap.set_session(s)

  -- Run to cursor: native only for source, at the target line, cursor restored.
  focus("source", 1)
  assert(registry:dispatch("run_to_cursor", { win = wins.source, line = 3, col = 2 }))
  H.eq({ "run_to_cursor", { buf = src, line = 3 } }, calls[#calls])
  H.eq({ 1, 0 }, api.nvim_win_get_cursor(wins.source), "cursor restored")
  focus(nil, 2)
  assert(registry:dispatch("run_to_cursor"))
  H.eq({ "run_to_cursor", { buf = edit_buf, line = 2 } }, calls[#calls], "editing buffer")
  fails("Run to cursor is only available in Source", "run_to_cursor", { win = wins.assembly, line = 1 })
  fails("Place the cursor on a source line", "run_to_cursor", { win = wins.locals, line = 1 })
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = function() end
  fails("Run to cursor is already pending", "run_to_cursor", { win = wins.source, line = 3 })
  fails("Run to cursor is using temporary breakpoints", "breakpoint.toggle", { win = wins.source, line = 2 })
  fails("Run to cursor is using temporary breakpoints", "breakpoint.clear")
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = nil

  -- F9 source: real breakpoints panel toggles native breakpoint at the target line.
  assert(registry:dispatch("breakpoint.toggle", { win = wins.source, line = 2 }))
  H.eq(2, entries[src][1].line, "source breakpoint line")
  H.eq({ 1, 0 }, api.nvim_win_get_cursor(wins.source))
  focus(nil, 1)
  assert(registry:dispatch("breakpoint.toggle"))
  H.eq(1, entries[edit_buf][1].line, "editing tab breakpoint")
  -- Scratch tool rows are never treated as source lines.
  fails("Breakpoints need a source line or instruction", "breakpoint.toggle", { win = wins.locals, line = 1 })
  local scratch = api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(editing, scratch)
  focus(nil)
  fails("Breakpoints need a source line or instruction", "breakpoint.toggle")
  api.nvim_win_set_buf(editing, edit_buf)

  -- F9 assembly: setInstructionBreakpoints with the exact adapter address.
  s.capabilities.supportsDisassembleRequest = true
  fake:expect("disassemble")
  asm:render(session:context())
  fake:reply(1, mix.disassemble)
  fake:deliver()
  local pc = mix.stackTrace.stackFrames[1].instructionPointerReference
  local line = asm:line_for_address(pc)
  H.eq("source", asm:row(line - 1).data.kind)
  -- A mapped instruction still never becomes a source run-to-cursor target.
  fails("Run to cursor is only available in Source", "run_to_cursor", { win = wins.assembly, line = line })
  fails("Adapter does not support instruction breakpoints", "breakpoint.toggle", { win = wins.assembly, line = line })
  s.capabilities.supportsInstructionBreakpoints = true
  fails("Select an instruction", "breakpoint.toggle", { win = wins.assembly, line = line - 1 })
  H.eq(1, #fake.log, "no request for source header row")
  fake:expect("setInstructionBreakpoints", { breakpoints = { { instructionReference = pc } } })
  assert(registry:dispatch("breakpoint.toggle", { win = wins.assembly, line = line }))
  fake:reply(2, { breakpoints = { { verified = true } } })
  fake:deliver()
  H.eq(2, entries[src][1].line, "source untouched by instruction toggle")

  -- Clear goes through the panel (instruction + native).
  fake:expect("setInstructionBreakpoints", { breakpoints = {} })
  assert(registry:dispatch("breakpoint.clear"))
  fake:reply(3, { breakpoints = {} })
  fake:deliver()
  H.eq({}, entries, "cleared")

  -- Handler errors and false results become reasons; disposed registry refuses.
  registry:register({
    id = "boom",
    label = "Boom",
    run = function()
      error("kaput")
    end,
  })
  local fine, why = registry:dispatch("boom")
  assert(not fine and why:find("Boom failed: .*kaput"), why)
  registry:register({
    id = "nope2",
    label = "Nope",
    run = function()
      return false, "denied"
    end,
  })
  H.eq({ false, "denied" }, { registry:dispatch("nope2") })
  registry:register({
    id = "off",
    label = "Off",
    enabled = function()
      return false
    end,
    run = error,
  })
  H.eq({ false, "Off is unavailable" }, { registry:dispatch("off") })
  panels.breakpoints:dispose()
  asm:dispose()
  registry:dispose()
  H.eq({ false, "Debugger workspace closed" }, { registry:dispatch("continue") })
end)
print("ok rdbg.actions")
