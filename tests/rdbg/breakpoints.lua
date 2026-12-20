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
  local notes = {}
  local panel = Breakpoints.new({
    notify = function(msg)
      table.insert(notes, msg)
    end,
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
  local wo = vim.wo[layout.breakpoints]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = true, true, "yes", "1"
  panel:attach(layout.breakpoints)
  H.eq({ false, false, "no", "0", "" }, { wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn, wo.statuscolumn })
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
  assert(panel:open(panel:row(2)))
  H.eq({ src, 2 }, jumped)
  dap.clear_breakpoints()
  draw()
  assert(not panel:row(2))
  api.nvim_win_call(layout.source, function()
    api.nvim_win_set_cursor(0, { 2, 0 })
    dap.set_breakpoint("x > 0", "3", "{x}")
  end)
  local before = bp.get()
  local loc = vim.fn.fnamemodify(H.state .. "/test.rs", ":~:.") .. ":2"
  local function cols(...)
    local widths, out = { vim.fn.strdisplaywidth(loc), 9, 9, 3 }, {}
    for i, v in ipairs({ ... }) do
      out[i] = v .. string.rep(" ", widths[i] - vim.fn.strdisplaywidth(v))
    end
    return (table.concat(out, "  "):gsub("%s+$", ""))
  end
  local function shown()
    draw()
    return api.nvim_buf_get_lines(panel.buf, 0, -1, false)
  end
  -- Long paths keep their file:line tail when setting columns are shown.
  local cap = math.max(16, math.floor((api.nvim_win_get_width(panel.win) - 4) * 0.5))
  if #loc > cap then
    loc = "…" .. loc:sub(-(cap - 1))
  end
  H.eq({ "    " .. cols("Location", "Condition", "Hit Count", "Log"), "☑ ● " .. cols(loc, "x > 0", "3", "{x}") }, shown())
  local function hl(line)
    local result = {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(panel.buf, panel.ns, { line - 1, 0 }, { line - 1, -1 }, { details = true })) do
      local text = api.nvim_buf_get_lines(panel.buf, line - 1, line, false)[1]
      result[#result + 1] = { m[4].hl_group, text:sub(m[3] + 1, m[4].end_col) }
    end
    return result
  end
  H.eq({ { "RdbgHeader", shown()[1] } }, hl(1))
  H.eq({ { "RdbgBreakpointEnabled", "●" } }, hl(2))
  H.eq({ row = 2, col = 0 }, { row = panel:row(2).line, col = panel:row(2).checkbox_col })
  H.eq(#"☑", panel:row(2).checkbox_end)
  assert(panel:enable(panel:row(2)))
  H.eq({}, entries)
  H.eq("☐ ○ " .. cols(loc, "x > 0", "3", "{x}"), shown()[2], "disabled keeps settings")
  H.eq({ { "RdbgBreakpointDisabled", "○" } }, hl(2))
  assert(panel:enable(panel:row(2)))
  H.eq(before, entries, "conditional round trip")
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = function() end
  dap.clear_breakpoints()
  assert(draw():find("x > 0", 1, true))
  assert(not panel:clear())
  assert(not panel:delete(panel:row(2)))
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = nil
  entries = before

  -- Source breakpoint settings editor (vim.ui.select field, vim.ui.input value).
  entries = {}
  local answers, asked, held = {}, {}, nil
  local ui_select, ui_input = vim.ui.select, vim.ui.input
  local function answer(kind, opts, cb, items)
    local a = table.remove(answers, 1)
    table.insert(asked, { kind = kind, opts = opts, items = items })
    assert(a ~= nil, "unexpected " .. kind)
    if a == "hold" then
      held = cb
      return
    end
    if kind == "select" then
      for _, item in ipairs(items) do
        if item.key == a then
          return cb(item, 1)
        end
      end
      return cb(nil)
    end
    cb(a ~= false and a or nil)
  end
  vim.ui.select = function(items, opts, cb)
    answer("select", opts, cb, items)
  end
  vim.ui.input = function(opts, cb)
    answer("input", opts, cb)
  end
  local function edit(...)
    answers, asked = { ... }, {}
    local ok, reason = panel:edit_source(src, 2)
    H.eq({}, answers, "all prompts consumed")
    return ok, reason
  end
  local function bp2()
    return entries[src] and entries[src][1]
  end
  local ok, why = edit()
  assert(not ok and why:find("does not support"), "no capability after initialization")
  s.capabilities.supportsConditionalBreakpoints = true
  s.capabilities.supportsHitConditionalBreakpoints = true
  s.capabilities.supportsLogPoints = true
  assert(edit("condition", "x > 1"))
  H.eq({ buf = src, line = 2, condition = "x > 1" }, bp2(), "create with condition")
  H.eq("", asked[2].opts.default)
  H.eq("☑ ● " .. cols(loc, "x > 1"), shown()[2], "empty setting cells stay blank")
  H.eq("    " .. cols("Location", "Condition", "Hit Count", "Log"), shown()[1], "VS: setting columns always shown")
  assert(edit("hitCondition", "5"))
  H.eq("Condition: x > 1", asked[1].opts.format_item(asked[1].items[1]), "current values listed")
  assert(edit("logMessage", "v={x}"))
  assert(edit("condition", "x > 2"))
  H.eq({ buf = src, line = 2, condition = "x > 2", hitCondition = "5", logMessage = "v={x}" }, bp2(), "update")
  local full = vim.deepcopy(entries)
  assert(edit("condition", false))
  H.eq("x > 2", asked[2].opts.default, "input prefilled")
  H.eq(full, entries, "input cancel preserves original")
  assert(edit(false))
  H.eq(full, entries, "select cancel preserves original")
  H.eq(nil, panel.prompt)
  assert(edit("condition", ""))
  assert(edit("hitCondition", "  "))
  H.eq({ buf = src, line = 2, logMessage = "v={x}" }, bp2(), "clear fields, keep breakpoint")
  assert(edit("logMessage", ""))
  H.eq({ buf = src, line = 2 }, bp2(), "clear last field")
  assert(edit("condition", "y"))
  assert(edit("logMessage", "log"))
  -- Disabled breakpoints keep and edit their settings without re-enabling.
  draw()
  assert(panel:enable(panel:row(2)))
  H.eq({}, entries)
  answers = { "hitCondition", "3" }
  assert(panel:edit(panel:row(2)))
  H.eq({}, entries, "disabled stays disabled")
  H.eq("☐ ○ " .. cols(loc, "y", "3", "log"), shown()[2])
  answers = { "condition", false }
  assert(panel:edit(panel:row(2)))
  H.eq("☐ ○ " .. cols(loc, "y", "3", "log"), shown()[2], "cancel keeps disabled settings")
  assert(panel:enable(panel:row(2)))
  H.eq({ buf = src, line = 2, condition = "y", hitCondition = "3", logMessage = "log" }, bp2(), "re-enable restores")
  -- Adapter-aware fields: unsupported values are preserved, not offered.
  s.capabilities.supportsHitConditionalBreakpoints = nil
  s.capabilities.supportsLogPoints = false
  assert(edit("z"))
  H.eq("input", asked[1].kind, "single supported field skips the chooser")
  H.eq({ buf = src, line = 2, condition = "z", hitCondition = "3", logMessage = "log" }, bp2())
  s.capabilities.supportsLogPoints = true
  assert(edit("hold"))
  H.eq({ "condition", "logMessage" }, vim.tbl_map(function(f)
    return f.key
  end, asked[1].items))
  held(nil)
  -- Run to cursor owns the source breakpoints: refuse, including late prompts.
  full = vim.deepcopy(entries)
  answers = { "condition", "hold" }
  assert(panel:edit_source(src, 2))
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = function() end
  assert(not panel:editable_fields())
  assert(not panel:edit_source(src, 2))
  held("late")
  H.eq(full, entries, "temporary breakpoints untouched")
  assert(notes[#notes]:find("Run to cursor"))
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = nil
  -- A breakpoint deleted while prompting is not resurrected.
  answers = { "condition", "hold" }
  assert(panel:edit_source(src, 2))
  dap.clear_breakpoints()
  held("again")
  H.eq({}, entries)
  assert(notes[#notes]:find("no longer exists"))
  -- Registry action from Source or a Breakpoints row; instruction rows refused.
  function layout:view(win)
    for _, id in ipairs({ "source", "assembly", "breakpoints" }) do
      if self[id] == win then
        return id
      end
    end
  end
  local registry = H.load("rdbg.actions").new({ session = session, layout = layout, dap = dap, core = false })
  registry.panels.breakpoints = panel
  H.load("rdbg.keys").new({ actions = registry, layout = layout, session = session, panels = registry.panels })
  answers = { "condition", "a" }
  assert(registry:dispatch("breakpoint.edit", { win = layout.source, line = 2 }))
  H.eq({ buf = src, line = 2, condition = "a" }, bp2(), "action from source")
  draw()
  answers = { "logMessage", "m" }
  assert(registry:dispatch("breakpoint.edit", { win = layout.breakpoints, line = 2 }))
  H.eq({}, answers)
  H.eq({ buf = src, line = 2, condition = "a", logMessage = "m" }, bp2(), "action from Breakpoints row")
  -- Clicking the checkbox toggles; elsewhere on the row opens; header is inert.
  function layout:visible()
    return false -- no mouse maps or footers; click() is exercised directly
  end
  local controls = H.load("rdbg.controls").new({ actions = registry, layout = layout, panels = registry.panels })
  draw()
  assert(controls:click({ win = layout.breakpoints, line = 2, col = 0 }))
  H.eq({}, entries, "checkbox click disables")
  draw()
  assert(controls:click({ win = layout.breakpoints, line = 2, col = #"☐" - 1 }))
  H.eq({ buf = src, line = 2, condition = "a", logMessage = "m" }, bp2(), "checkbox click re-enables")
  draw()
  jumped = nil
  assert(controls:click({ win = layout.breakpoints, line = 2, col = #"☑ ● " + 1 }))
  H.eq({ src, 2 }, jumped, "location click opens")
  assert(not controls:click({ win = layout.breakpoints, line = 1, col = 0 }))
  controls:dispose()
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = function() end
  ok, why = registry:dispatch("breakpoint.edit", { win = layout.source, line = 2 })
  assert(not ok and why:find("Run to cursor"))
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = nil
  s.capabilities.supportsConditionalBreakpoints = nil
  s.capabilities.supportsHitConditionalBreakpoints = nil
  s.capabilities.supportsLogPoints = nil
  ok, why = registry:dispatch("breakpoint.edit", { win = layout.source, line = 2 })
  assert(not ok and why:find("does not support"))
  vim.ui.select, vim.ui.input = ui_select, ui_input
  entries = before

  expect(a)
  assert(panel:toggle_instruction(a))
  assert(panel:toggle_instruction(b))
  H.eq(2, #fake.log, "serialized writes")
  assert(draw():find("☑ ◌ " .. a, 1, true))
  expect(a, b)
  reject(2)
  reply(3, yes, { verified = false, message = "unknown instruction" })
  local rejected = shown()[4]
  assert(vim.startswith(rejected, "☑  " .. b) and vim.endswith(rejected, b .. "  unknown instruction"), rejected)
  H.eq({ { "RdbgBreakpointRejected", "" }, { "RdbgDim", "unknown instruction" } }, hl(4))
  H.eq(2, #api.nvim_buf_get_extmarks(asm.buf, panel.ns, 0, -1, {}))
  assert(not panel:edit(panel:row(3)), "instruction rows have no source settings")
  assert(panel:open(panel:row(3)))
  H.eq(asm:line_for_address(a), api.nvim_win_get_cursor(layout.assembly)[1])
  asm:detach()
  api.nvim_win_set_buf(layout.assembly, src)
  assert(panel:open(panel:row(4)))
  asm:attach(layout.assembly)
  panel:decorate()
  H.eq(asm:line_for_address(b), api.nvim_win_get_cursor(layout.assembly)[1], "jump after layout reconciliation")
  expect(a)
  assert(panel:delete(panel:row(4)))
  reject(4)
  assert(draw():find("denied"))
  H.eq(b, panel:row(4).address, "rejected removal rolled back")
  expect(a)
  assert(panel:delete(panel:row(4)))
  reply(5, yes)
  draw()
  assert(not panel:row(4))
  H.eq(before, entries, "instruction changes preserve source")
  fake:event(s, "breakpoint", { reason = "changed", breakpoint = { id = 8, verified = false, message = "relocated" } })
  fake:deliver()
  assert(draw():find("☑  " .. a .. "  relocated", 1, true))
  expect()
  assert(panel:enable(panel:row(3)))
  reply(6)
  assert(draw():find("☐ ○ " .. a, 1, true))
  expect(a)
  assert(panel:enable(panel:row(3)))
  reply(7, yes)
  assert(panel:enable(panel:row(2)))
  draw()
  H.eq(a, panel:row(3).address, "source change preserves instruction")
  expect()
  assert(panel:clear())
  reply(8)
  draw()
  assert(not panel:row(2))
  H.eq(1, #api.nvim_buf_get_extmarks(src, -1, 0, -1, {}))
  assert(panel:toggle_source(src, 2))
  draw()
  assert(panel:enable(panel:row(2)))
  api.nvim_buf_set_lines(src, 0, 0, false, { "// shifted" })
  draw()
  H.eq(3, panel:row(2).location.line, "disabled anchor follows edits")
  assert(panel:delete(panel:row(2)))
  draw()
  assert(not panel:row(2))
  expect(a)
  assert(panel:toggle_instruction(a))
  draw()
  local old = panel:row(2)
  local other = fake:session()
  dap.set_session(other)
  draw()
  assert(not panel:row(2))
  dap.set_session(s)
  draw()
  H.eq(a, panel:row(2).address)
  fake:expect("restart")
  s:request("restart", {})
  reply(10)
  reply(9, yes)
  draw()
  assert(not panel:row(2), "discard previous run and late response")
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
