local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Breakpoints = H.load("rdbg.breakpoints")
  local Assembly = H.load("rdbg.disassembly")
  local fake = H.fake()
  local dap, s = fake.dap, fake:session()
  dap.set_session(s)
  s.capabilities.supportsDisassembleRequest = true
  local mix = H.mix()
  local session = {}
  function session:context()
    local current = dap.session()
    return {
      session = current,
      session_id = current.id,
      capabilities = current.capabilities,
      phase = "paused",
      generation = 1,
      frame = mix.stackTrace.stackFrames[1],
    }
  end
  function session:request(ctx, command, args, cb)
    ctx.session:request(command, args, cb)
    return function() end
  end

  local src = api.nvim_get_current_buf()
  api.nvim_buf_set_name(src, H.state .. "/test.rs")
  api.nvim_buf_set_lines(src, 0, -1, false, { "fn main() {", "", "}" })
  local foreign = api.nvim_create_namespace("unrelated")
  api.nvim_buf_set_extmark(src, foreign, 1, 0, { virt_text = { { "hello" } } })
  local layout = { source = api.nvim_get_current_win() }
  for _, id in ipairs({ "assembly", "breakpoints" }) do
    vim.cmd("vsplit")
    layout[id] = api.nvim_get_current_win()
  end
  function layout:win(id)
    return self[id]
  end
  function layout:show_view(id)
    api.nvim_set_current_win(self[id])
  end

  -- Exercise the pinned source API shape offline, including its current-buffer
  -- and current-cursor semantics. No plugin checkout needed for this suite.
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
  local function refresh() end
  local asm = Assembly.new({ session = session, layout = layout, refresh = refresh })
  asm:attach(layout.assembly)
  fake:expect("disassemble")
  asm:render(session:context())
  fake:reply(1, mix.disassemble)
  fake:deliver()
  local jumped
  local panel = Breakpoints.new({
    session = session,
    layout = layout,
    refresh = refresh,
    dap = dap,
    breakpoints = bp,
    assembly = asm,
    jump_source = function(buf, line)
      jumped = { buf, line }
      return true
    end,
  })
  panel:attach(layout.breakpoints)
  local function draw()
    panel:render(session:context())
    panel:decorate()
    return table.concat(api.nvim_buf_get_lines(panel.buf, 0, -1, false), "\n")
  end
  local function expect(...)
    local args = { breakpoints = {} }
    for _, ref in ipairs({ ... }) do
      table.insert(args.breakpoints, { instructionReference = ref })
    end
    fake:expect("setInstructionBreakpoints", args)
  end
  local function reply(i, ...)
    fake:reply(i, { breakpoints = { ... } })
    fake:deliver()
  end
  local function reject(i)
    fake:reply(i, nil, { message = "denied" })
    fake:deliver()
  end
  local yes = { verified = true, id = 8 }
  local a, b = "0X0000FFFF800000001004", "0xffff800000001006"
  assert(not panel:toggle_instruction(a))
  s.capabilities.supportsInstructionBreakpoints = true
  assert(not panel:toggle_instruction(nil))
  assert(panel:toggle_source(src, 2))
  H.eq(2, entries[src][1].line, "blank source row")
  H.eq(1, api.nvim_win_get_cursor(layout.source)[1], "cursor restored")
  H.eq(1, #api.nvim_buf_get_extmarks(src, -1, 0, -1, {}), "no cloned marks")
  assert(draw():find("test.rs:2", 1, true))
  assert(panel:open(panel:row(1)))
  H.eq({ src, 2 }, jumped)
  dap.clear_breakpoints()
  draw()
  assert(not panel:row(1))
  api.nvim_win_call(layout.source, function()
    api.nvim_win_set_cursor(0, { 2, 0 })
    dap.set_breakpoint("x > 0", "3", "{x}")
  end)
  local before = bp.get()
  assert(draw():find("x > 0", 1, true))
  assert(panel:enable(panel:row(1)))
  H.eq({}, entries)
  assert(draw():find("disabled"))
  assert(panel:enable(panel:row(1)))
  H.eq(before, entries, "conditional round trip")
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = function() end
  dap.clear_breakpoints()
  assert(draw():find("x > 0", 1, true))
  assert(not panel:clear())
  assert(not panel:delete(panel:row(1)))
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = nil
  entries = before

  expect(a)
  assert(panel:toggle_instruction(a))
  assert(panel:toggle_instruction(b))
  H.eq(2, #fake.log, "serialized writes")
  assert(draw():find("pending"))
  expect(a, b)
  reject(2)
  reply(3, yes, { verified = false, message = "unknown instruction" })
  assert(draw():find("unverified.*unknown instruction"))
  H.eq(2, #api.nvim_buf_get_extmarks(asm.buf, panel.ns, 0, -1, {}))
  assert(panel:open(panel:row(2)))
  H.eq(asm:line_for_address(a), api.nvim_win_get_cursor(layout.assembly)[1])
  asm:detach()
  api.nvim_win_set_buf(layout.assembly, src)
  assert(panel:open(panel:row(3)))
  asm:attach(layout.assembly)
  panel:decorate()
  H.eq(asm:line_for_address(b), api.nvim_win_get_cursor(layout.assembly)[1], "jump after layout reconciliation")
  expect(a)
  assert(panel:delete(panel:row(3)))
  reject(4)
  assert(draw():find("denied"))
  H.eq(b, panel:row(3).address, "rejected removal rolled back")
  expect(a)
  assert(panel:delete(panel:row(3)))
  reply(5, yes)
  draw()
  assert(not panel:row(3))
  H.eq(before, entries, "instruction changes preserve source")
  fake:event(s, "breakpoint", { reason = "changed", breakpoint = { id = 8, verified = false, message = "relocated" } })
  fake:deliver()
  assert(draw():find("unverified.*relocated"))
  expect()
  assert(panel:enable(panel:row(2)))
  reply(6)
  assert(draw():find("disabled"))
  expect(a)
  assert(panel:enable(panel:row(2)))
  reply(7, yes)
  assert(panel:enable(panel:row(1)))
  draw()
  H.eq(a, panel:row(2).address, "source change preserves instruction")
  expect()
  assert(panel:clear())
  reply(8)
  draw()
  assert(not panel:row(1))
  H.eq(1, #api.nvim_buf_get_extmarks(src, -1, 0, -1, {}))
  assert(panel:toggle_source(src, 2))
  draw()
  assert(panel:enable(panel:row(1)))
  api.nvim_buf_set_lines(src, 0, 0, false, { "// shifted" })
  draw()
  H.eq(3, panel:row(1).location.line, "disabled anchor follows edits")
  assert(panel:delete(panel:row(1)))
  draw()
  assert(not panel:row(1))
  expect(a)
  assert(panel:toggle_instruction(a))
  draw()
  local old = panel:row(1)
  local other = fake:session()
  dap.set_session(other)
  draw()
  assert(not panel:row(1))
  dap.set_session(s)
  draw()
  H.eq(a, panel:row(1).address)
  fake:expect("restart")
  s:request("restart", {})
  reply(10)
  reply(9, yes)
  draw()
  assert(not panel:row(1), "discard previous run and late response")
  H.eq(0, #api.nvim_buf_get_extmarks(asm.buf, panel.ns, 0, -1, {}))
  expect(a)
  assert(panel:toggle_instruction(a))
  assert(not panel:delete(old), "reject row from previous run")
  panel:dispose()
  panel:dispose()
  reply(11, yes)
  asm:dispose()
  H.eq({}, dap.listeners.after.setBreakpoints)
end)
