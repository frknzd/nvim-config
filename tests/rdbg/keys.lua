local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

local function feed(keys)
  api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end

local function maps(buf, mode)
  local result = {}
  local list = buf and api.nvim_buf_get_keymap(buf, mode) or api.nvim_get_keymap(mode)
  for _, m in ipairs(list) do
    result[vim.fn.keytrans(m.lhsraw)] = m
  end
  return result
end

local function count(buf, mode)
  return #(buf and api.nvim_buf_get_keymap(buf, mode) or api.nvim_get_keymap(mode))
end

H.run(function()
  local Keys = H.load("rdbg.keys")
  local Actions = require("rdbg.actions")
  local Layout = require("rdbg.layout")
  local types = require("rdbg.types")
  vim.g.mapleader = " "

  ---------------------------------------------------------------- specs
  local contract = {}
  for _, id in ipairs(Actions.core_ids) do
    contract[id] = true
  end
  for _, id in ipairs(Keys.ids) do
    assert(not contract[id], "keys re-registers core id " .. id)
    contract[id] = true
  end
  for _, id in ipairs({
    "workspace.toggle",
    "workspace.hide",
    "view.next",
    "view.prev",
    "layout.move",
    "layout.zoom",
    "layout.reset",
    "palette",
    "help",
    "return_to_pc",
    "frame.up",
    "frame.down",
    "evaluate",
    "repl.toggle",
    "output.input",
    "row.open",
    "row.expand",
    "row.collapse",
    "row.set",
    "watch.add",
    "watch.edit",
    "watch.delete",
    "breakpoint.enable",
    "breakpoint.delete",
  }) do
    assert(contract[id], "contract id not owned: " .. id)
  end
  for _, view in ipairs(types.views) do
    assert(contract["view." .. view], "view." .. view)
  end

  local fake_layout = {
    visible = function()
      return false
    end,
  }
  local recorded = {}
  local fake_actions = {
    allow = true,
    dispatch = function(self, id, target)
      table.insert(recorded, id)
      if not self.allow then
        return false, "Program is running"
      end
      return true
    end,
  }
  local notes = {}
  local function notify(msg)
    table.insert(notes, msg)
  end
  local keys = Keys.new({ actions = fake_actions, layout = fake_layout, register = false, notify = notify })
  local specs = keys:specs()
  local seen, by_lhs = {}, {}
  for _, spec in ipairs(specs) do
    local k = spec.mode .. " " .. spec[1]
    assert(not seen[k], "duplicate spec " .. k)
    seen[k] = true
    assert(contract[spec.id], "spec for unknown action " .. spec.id)
    assert(type(spec[2]) == "function" and spec.desc)
    by_lhs[k] = spec.id
    assert(not spec[1]:find("^<leader>dp$"), "<leader>dp is LazyVim's profiler group")
    assert(spec[1]:upper() ~= "<C-P>", "Ctrl-P is not taken")
    assert(not spec[1]:find("^<leader>d[gpPlwsaB]"), "unrelated LazyVim leader map overridden: " .. spec[1])
  end
  local expected = {
    ["n <F5>"] = "continue",
    ["n <S-F5>"] = "terminate",
    ["n <F17>"] = "terminate",
    ["n <F9>"] = "breakpoint.toggle",
    ["n <F10>"] = "step_over",
    ["n <F11>"] = "step_into",
    ["n <S-F11>"] = "step_out",
    ["n <F23>"] = "step_out",
    ["n <C-F10>"] = "run_to_cursor",
    ["n <F34>"] = "run_to_cursor",
    ["n <leader>du"] = "workspace.toggle",
    ["n <leader>de"] = "evaluate",
    ["x <leader>de"] = "evaluate",
    ["n <leader>dr"] = "repl.toggle",
    ["n <leader>dD"] = "breakpoint.clear",
    ["n <leader>dt"] = "terminate",
    ["n <leader>do"] = "step_out",
    ["n <leader>dC"] = "run_to_cursor",
    ["n <leader>dm"] = "palette",
    -- LazyVim dap.core: dj = dap.down() (toward callee), dk = dap.up() (caller).
    ["n <leader>dj"] = "frame.down",
    ["n <leader>dk"] = "frame.up",
  }
  for k, id in pairs(expected) do
    H.eq(id, by_lhs[k], "spec " .. k)
  end
  local display = Keys.display()
  H.eq("<F10>", display.step_over[1])
  H.eq("<F11>", display.step_into[1])
  H.eq({ "<S-F5>", "<leader>dt" }, display.terminate, "display keys")
  H.eq({ "<Tab>" }, display["view.next"])

  ------------------------------------------- install, dispatch, restore
  local user_f5 = function() end
  vim.keymap.set("n", "<F5>", user_f5, { desc = "user F5" })
  vim.keymap.set("n", "<leader>du", "<cmd>echo 'old du'<CR>", { desc = "dap-view" })
  local before_n, before_x = count(nil, "n"), count(nil, "x")
  keys:install()
  keys:install() -- idempotent
  H.eq(before_n + #vim.tbl_filter(function(s)
    return s.mode == "n"
  end, specs) - 2, count(nil, "n"), "global n maps")
  local buf0 = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf0, 0, -1, false, { "let total = a + b;" })
  for k, id in pairs(expected) do
    local mode, lhs = k:match("^(%a) (.+)$")
    if mode == "n" then
      recorded = {}
      feed(lhs)
      H.eq({ id }, recorded, "dispatch " .. lhs)
    end
  end
  -- Visual evaluation captures the selection and leaves Visual mode.
  recorded = {}
  local captured
  fake_actions.dispatch = function(_, id)
    table.insert(recorded, id)
    captured = keys.expression
    return true
  end
  api.nvim_win_set_cursor(0, { 1, 12 })
  feed("v4l<leader>de")
  H.eq({ "evaluate" }, recorded)
  H.eq("a + b", captured, "visual expression")
  H.eq("n", api.nvim_get_mode().mode, "visual mode left")
  assert(keys.expression == nil)
  -- Disabled actions explain why instead of silently doing nothing.
  fake_actions.dispatch = function(_, id)
    table.insert(recorded, id)
    return false, "Program is running"
  end
  feed("<F10>")
  H.eq("Program is running", notes[#notes], "reason surfaced")
  keys:dispose()
  keys:dispose()
  H.eq(before_n, count(nil, "n"), "global n restored")
  H.eq(before_x, count(nil, "x"), "global x restored")
  H.eq(user_f5, maps(nil, "n")["<F5>"].callback, "user F5 restored")
  H.eq("dap-view", maps(nil, "n")["<Space>du"].desc, "original du restored")
  -- A second session must not duplicate or lose maps.
  for _ = 1, 2 do
    local again = Keys.new({ actions = fake_actions, layout = fake_layout, register = false, notify = notify })
    again:install()
    H.eq(before_n + #vim.tbl_filter(function(s)
      return s.mode == "n"
    end, specs) - 2, count(nil, "n"), "no duplicate maps across sessions")
    again:dispose()
  end
  H.eq(before_n, count(nil, "n"))
  H.eq(user_f5, maps(nil, "n")["<F5>"].callback)
  vim.keymap.del("n", "<F5>")
  vim.keymap.del("n", "<leader>du")

  ------------------------------------------------- tool-local mappings
  recorded = {}
  fake_actions.dispatch = function(_, id)
    table.insert(recorded, id)
    return true
  end
  local moves = {}
  keys = Keys.new({
    actions = fake_actions,
    layout = fake_layout,
    register = false,
    notify = notify,
    navigate = function(dir)
      table.insert(moves, dir)
    end,
  })
  local function scratch(name)
    local b = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(b, 0, -1, false, { name, "two", "three" })
    return b
  end
  local source = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(source, H.state .. "/main.rs")
  local asmdoc = function() end
  local asm = scratch("asm")
  vim.keymap.set("n", "K", asmdoc, { buffer = asm, desc = "Instruction Docs" })
  local locals = scratch("locals")
  local user_q = function() end
  vim.keymap.set("n", "q", user_q, { buffer = locals })
  local watch, bps, stack = scratch("watch"), scratch("bps"), scratch("stack")
  local log, repl = scratch("log"), scratch("repl")
  local term = api.nvim_create_buf(false, true)
  api.nvim_buf_call(term, function()
    vim.fn.jobstart({ "cat" }, { term = true })
  end)

  local pre = {}
  for _, b in ipairs({ watch, bps, stack, log, repl, term }) do
    pre[b] = {}
    for _, mode in ipairs({ "n", "i", "t" }) do
      pre[b][mode] = count(b, mode) -- terminals have native [[ ]]
    end
  end
  assert(not keys:attach(source, "source"), "Source never gets tool maps")
  H.eq(0, count(source, "n"), "no source maps")
  assert(keys:attach(asm, "assembly"))
  assert(keys:attach(locals, "locals"))
  assert(keys:attach(watch, "watch"))
  assert(keys:attach(bps, "breakpoints"))
  assert(keys:attach(stack, "stack"))
  assert(keys:attach(log, "output"))
  assert(keys:attach(term, "output"))
  assert(keys:attach(repl, "repl"))
  local n_locals = count(locals, "n")
  assert(keys:attach(locals, "locals"))
  H.eq(n_locals, count(locals, "n"), "re-attach does not duplicate")

  local a = maps(asm, "n")
  H.eq(asmdoc, a.K.callback, "asm K preserved")
  for _, motion in ipairs({ "h", "j", "k", "l", "w", "b", "<CR>", "s", "d", "i" }) do
    assert(not a[motion], "assembly keeps native " .. motion)
  end
  for _, b in ipairs({ locals, watch, bps, stack, log, repl }) do
    local m = maps(b, "n")
    for _, motion in ipairs({ "j", "k", "w", "b", "gg", "G", "/", "K" }) do
      assert(not m[motion], "native motion mapped: " .. motion)
    end
  end
  assert(maps(log, "n").i, "log i -> output.input")
  assert(not maps(term, "n").i, "terminal keeps native i")
  assert(maps(term, "t")["<C-H>"], "terminal-mode navigation")
  assert(not maps(term, "t")["<Esc>"] and not maps(term, "t")["<C-\\><C-N>"], "terminal escape retained")
  assert(maps(repl, "i")["<C-L>"], "REPL insert navigation")
  assert(not maps(locals, "i")["<C-H>"], "no insert maps on tables")

  local win = api.nvim_get_current_win()
  local function press(buf, lhs)
    api.nvim_win_set_buf(win, buf)
    recorded = {}
    feed(lhs)
    return recorded[1]
  end
  local cases = {
    { asm, "<Tab>", "view.next" },
    { asm, "<S-Tab>", "view.prev" },
    { asm, "q", "workspace.hide" },
    { asm, "g?", "help" },
    { locals, "<CR>", "row.open" },
    { locals, "l", "row.expand" },
    { locals, "h", "row.collapse" },
    { locals, "s", "row.set" },
    { locals, "y", "row.yank" },
    { locals, "q", "workspace.hide" },
    { watch, "i", "watch.add" },
    { watch, "e", "watch.edit" },
    { watch, "d", "watch.delete" },
    { watch, "l", "row.expand" },
    { bps, "<CR>", "row.open" },
    { bps, "t", "breakpoint.enable" },
    { bps, "d", "breakpoint.delete" },
    { stack, "<CR>", "row.open" },
    { stack, "<Tab>", "view.next" },
    { log, "i", "output.input" },
    { repl, "q", "workspace.hide" },
  }
  for _, c in ipairs(cases) do
    H.eq(c[3], press(c[1], c[2]), "local " .. c[2])
  end
  -- Native motions still move in tool buffers.
  api.nvim_win_set_buf(win, stack)
  api.nvim_win_set_cursor(win, { 1, 0 })
  recorded = {}
  feed("jj")
  H.eq(3, api.nvim_win_get_cursor(win)[1], "native j")
  feed("k")
  H.eq(2, api.nvim_win_get_cursor(win)[1], "native k")
  api.nvim_win_set_buf(win, asm)
  api.nvim_win_set_cursor(win, { 1, 0 })
  feed("l")
  H.eq(1, api.nvim_win_get_cursor(win)[2], "assembly native l")
  H.eq({}, recorded, "motions dispatch nothing")
  -- Ctrl-hjkl through config.navigate in normal, REPL insert and terminal.
  api.nvim_win_set_buf(win, locals)
  feed("<C-l>")
  H.eq({ "l" }, moves, "normal navigate")
  api.nvim_win_set_buf(win, repl)
  feed("i<C-h>")
  H.wait(function()
    return #moves == 2
  end, "insert navigate")
  H.eq("h", moves[2])
  H.eq("n", api.nvim_get_mode().mode, "insert stopped")
  -- Detach restores user buffer maps; source buffer untouched.
  keys:detach(locals)
  H.eq(user_q, maps(locals, "n").q.callback, "user q restored")
  H.eq(1, count(locals, "n"))
  -- Attaching a buffer to a different view replaces, never stacks.
  assert(keys:attach(stack, "breakpoints"))
  assert(maps(stack, "n").t, "re-attached as breakpoints")
  keys:dispose()
  H.eq(asmdoc, maps(asm, "n").K.callback, "asm K after teardown")
  H.eq(1, count(asm, "n"), "only asmdoc remains")
  for _, b in ipairs({ watch, bps, stack, log, repl, term }) do
    for _, mode in ipairs({ "n", "i", "t" }) do
      H.eq(pre[b][mode], count(b, mode), "buffer maps removed " .. mode)
    end
  end
  assert(not keys:attach(watch, "watch"), "disposed keys attach nothing")
  vim.fn.jobstop(vim.bo[term].channel)

  --------------------------- real registry: payloads and unsupported states
  local calls = {}
  local dap = { listeners = { before = { event_stopped = {} }, after = {} } }
  local s = { stopped_thread_id = 7, capabilities = {} }
  local focused
  function dap.session()
    return focused
  end
  for _, name in ipairs({ "continue", "terminate", "step_over", "step_into", "step_out" }) do
    dap[name] = function(opts)
      table.insert(calls, { name, vim.deepcopy(opts) })
    end
  end
  function dap.goto_()
    error("goto_ must never be used")
  end
  -- Pinned dap.run_to_cursor: removes all breakpoints, sets a temporary one
  -- and restores the originals on the next stop.
  local bp_list = {}
  function dap.run_to_cursor()
    table.insert(calls, { "run_to_cursor", { buf = api.nvim_get_current_buf(), line = api.nvim_win_get_cursor(0)[1] } })
    local saved = vim.deepcopy(bp_list)
    bp_list = { temp = true }
    dap.listeners.before.event_stopped["dap.run_to_cursor"] = function()
      bp_list = saved
      return true
    end
  end
  local state = { phase = "idle", generation = 0, stop_id = 0, capabilities = {} }
  local session = { requests = {} }
  function session:context()
    local ctx = vim.deepcopy(state)
    ctx.session = state.session
    return ctx
  end
  function session:request(ctx, command, args, cb)
    table.insert(self.requests, { command, args, cb })
    return function() end
  end
  function session:return_to_pc()
    self.returned = true
    return true
  end
  local function pause(caps)
    focused = s
    s.stopped_thread_id = 7
    s.capabilities = caps or {}
    state.session, state.phase = s, "paused"
    state.frame = { id = 1, line = 2 }
    state.stopped_frame = state.frame
    state.capabilities = s.capabilities
  end

  vim.cmd("silent! only")
  local editing = api.nvim_get_current_win()
  local wins = {}
  for _, view in ipairs({ "source", "assembly", "locals" }) do
    vim.cmd("vsplit")
    wins[view] = api.nvim_get_current_win()
  end
  assert(editing ~= wins.source and editing ~= wins.assembly and editing ~= wins.locals)
  api.nvim_buf_set_lines(source, 0, -1, false, { "fn main() {", "  let x = 1;", "  x", "}" })
  api.nvim_win_set_buf(wins.source, source)
  local asm_buf, loc_buf = scratch("0x10: nop"), scratch("x = 1")
  api.nvim_win_set_buf(wins.assembly, asm_buf)
  api.nvim_win_set_buf(wins.locals, loc_buf)
  local layout = { shown = {} }
  function layout:win(view)
    return wins[view]
  end
  function layout:view(w)
    for view, x in pairs(wins) do
      if x == w then
        return view
      end
    end
  end
  function layout:active()
    return self:view(api.nvim_get_current_win())
  end
  function layout:visible()
    return true
  end
  function layout:views()
    return { "assembly" }
  end
  function layout:pane()
    return "asm"
  end
  local toggled = {}
  local panels = {
    assembly = {
      row = function(_, line)
        return { id = "0x10", address = "0x10", data = { kind = "instruction" }, line = line }
      end,
    },
    locals = {
      row = function(_, line)
        return { id = "x", line = line, data = { evaluateName = "x" } }
      end,
    },
    breakpoints = {
      toggle_source = function(_, buf, line)
        table.insert(toggled, { "source", buf, line })
        return true
      end,
      toggle_instruction = function(_, address)
        table.insert(toggled, { "instruction", address })
        return true
      end,
      clear = function()
        table.insert(toggled, { "clear" })
        return true
      end,
    },
  }
  local registry = Actions.new({ session = session, layout = layout, panels = panels, dap = dap })
  notes = {}
  keys = Keys.new({ actions = registry, layout = layout, session = session, panels = panels, notify = notify })
  keys:install()
  for _, action in ipairs(registry:list()) do
    assert(contract[action.id], "unexpected action " .. action.id)
    contract[action.id] = "registered"
  end
  for id, v in pairs(contract) do
    H.eq("registered", v, "registered " .. id)
  end
  -- Every registered action has at least one keyboard route; the rest are
  -- reached through the palette (<leader>dm), itself a global key.
  local routed = {}
  for _, spec in ipairs(keys:specs()) do
    routed[spec.id] = true
  end
  for _, view in ipairs(types.views) do
    for _, k in ipairs(Keys.tool_keys(view, false)) do
      routed[k[3]] = true
    end
  end
  assert(routed.palette)

  local function at(view, line)
    api.nvim_set_current_win(view and wins[view] or editing)
    if line then
      api.nvim_win_set_cursor(0, { line, 0 })
    end
  end
  local function step(key, view)
    calls, notes = {}, {}
    at(view, view == "source" and 2 or 1)
    feed(key)
    return calls[1], notes[1]
  end

  -- Idle: F5 starts, steps explain.
  H.eq({ "continue" }, step("<F5>", "source"))
  local call, note = step("<F10>", "source")
  H.eq(nil, call)
  H.eq("No debug session", note)

  pause()
  H.eq({ "step_over", { granularity = "statement" } }, step("<F10>", "source"), "source F10")
  H.eq({ "step_into", { granularity = "statement" } }, step("<F11>", "source"), "source F11")
  H.eq({ "step_out", { granularity = "statement" } }, step("<S-F11>", "source"), "source S-F11")
  H.eq({ "step_out", { granularity = "statement" } }, step("<F23>", "source"), "F23 alias")
  H.eq({ "step_over", { granularity = "statement" } }, step("<leader>dO", "source"), "leader dO")
  -- Assembly without granularity support: refuse, never fall back.
  call, note = step("<F10>", "assembly")
  H.eq(nil, call, "no silent granularity change")
  H.eq("Adapter does not support instruction stepping", note)
  call, note = step("<F11>", "assembly")
  H.eq(nil, call)
  pause({ supportsSteppingGranularity = true, supportsInstructionBreakpoints = true })
  H.eq({ "step_over", { granularity = "instruction" } }, step("<F10>", "assembly"), "asm F10")
  H.eq({ "step_into", { granularity = "instruction" } }, step("<F11>", "assembly"), "asm F11")
  H.eq({ "step_out", { granularity = "statement" } }, step("<S-F11>", "assembly"), "asm step out")
  H.eq({ "step_over", { granularity = "statement" } }, step("<F10>", "locals"), "tool pane steps source")
  H.eq({ "terminate" }, step("<S-F5>", "assembly"))
  H.eq({ "terminate" }, step("<F17>", "assembly"))
  H.eq({ "continue" }, step("<F5>", "locals"))
  -- Running: double step refused.
  s.stopped_thread_id = nil
  call, note = step("<F10>", "source")
  H.eq(nil, call)
  H.eq("Program is running", note)
  s.stopped_thread_id = 7

  -- F9: source line / instruction / refusal on scratch rows.
  toggled = {}
  step("<F9>", "source")
  step("<F9>", "assembly")
  call, note = step("<F9>", "locals")
  H.eq({ { "source", source, 2 }, { "instruction", "0x10" } }, toggled, "F9 contextual")
  H.eq("Breakpoints need a source line or instruction", note)

  -- Run to cursor: Source only, scratch row numbers are not source lines.
  bp_list = { { buf = source, line = 3 } }
  call, note = step("<C-F10>", "locals")
  H.eq(nil, call, "no run_to_cursor from scratch rows")
  H.eq("Place the cursor on a source line", note)
  call, note = step("<C-F10>", "assembly")
  H.eq(nil, call)
  H.eq("Run to cursor is only available in Source", note)
  at("source", 3)
  api.nvim_win_set_cursor(0, { 3, 2 })
  calls = {}
  feed("<F34>")
  H.eq({ { "run_to_cursor", { buf = source, line = 3 } } }, calls, "C-F10 alias via dap.run_to_cursor")
  H.eq({ 3, 2 }, api.nvim_win_get_cursor(0), "cursor kept")
  -- While pending, breakpoint edits are refused so originals survive.
  toggled = {}
  call, note = step("<F9>", "source")
  H.eq({}, toggled)
  H.eq("Run to cursor is using temporary breakpoints", note)
  call, note = step("<leader>dD", "source")
  H.eq({}, toggled)
  call, note = step("<C-F10>", "source")
  H.eq(nil, call)
  H.eq("Run to cursor is already pending", note)
  dap.listeners.before.event_stopped["dap.run_to_cursor"]()
  dap.listeners.before.event_stopped["dap.run_to_cursor"] = nil
  H.eq({ { buf = source, line = 3 } }, bp_list, "breakpoints restored")
  step("<leader>dD", "source")
  H.eq({ { "clear" } }, toggled)

  -- Evaluate: normal (cexpr), row expression, visual selection; never goto_.
  at("source", 2)
  api.nvim_win_set_cursor(0, { 2, 6 })
  feed("<leader>de")
  H.eq({ expression = "x", frameId = 1, context = "hover" }, session.requests[1][2], "eval cexpr")
  at("locals", 1)
  feed("<leader>de")
  H.eq("x", session.requests[2][2].expression, "eval row")
  at("source", 2)
  api.nvim_win_set_cursor(0, { 2, 2 })
  feed("v8l<leader>de")
  H.eq("let x = 1", session.requests[3][2].expression, "eval visual")
  H.eq("n", api.nvim_get_mode().mode)
  at("source", 2)
  session.requests[1][3](nil, { result = "1", type = "i32" })
  local floats = vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative ~= ""
  end, api.nvim_list_wins())
  H.eq(1, #floats, "eval float")
  H.eq({ "x = 1", ": i32" }, api.nvim_buf_get_lines(api.nvim_win_get_buf(floats[1]), 0, -1, false))
  api.nvim_win_close(floats[1], true)
  state.phase = "running"
  notes = {}
  feed("<leader>de")
  H.eq("Pause to evaluate", notes[1])
  H.eq(3, #session.requests)
  state.phase = "paused"

  -- Return to PC.
  feed("<leader>d.")
  assert(session.returned, "return to pc")
  -- Palette without controls explains.
  notes = {}
  feed("<leader>dm")
  H.eq("Commands are unavailable", notes[1])
  keys:dispose()
  registry:dispose()
  vim.cmd("silent! only")

  ------------------- real layout: compact and moved views, keyboard only
  local function screen(c, l)
    vim.o.columns, vim.o.lines = c, l
  end
  local real = Layout.new()
  local opened = {}
  local controls = {
    palette = function()
      table.insert(opened, "palette")
    end,
    help = function()
      table.insert(opened, "help")
    end,
  }
  registry = Actions.new({ session = session, layout = real, panels = {}, dap = dap })
  notes = {}
  keys = Keys.new({
    actions = registry,
    layout = real,
    session = session,
    controls = function()
      return controls
    end,
    notify = notify,
  })
  keys:install()
  local buffers = { source = source }
  for _, view in ipairs(types.views) do
    buffers[view] = buffers[view] or scratch(view)
  end
  local unsubscribe = real:subscribe(function()
    for view, b in pairs(buffers) do
      local w = real:win(view)
      if w and api.nvim_win_get_buf(w) ~= b then
        api.nvim_win_set_buf(w, b)
      end
    end
    keys:reconcile()
  end)
  local function counts()
    local result = {}
    for view, b in pairs(buffers) do
      result[view] = count(b, "n")
    end
    return result
  end

  for _, size in ipairs({ { 80, 24 }, { 200, 50 } }) do
    screen(size[1], size[2])
    real:show()
    -- Every view reachable from every view via palette (+ view.<id>).
    for _, from in ipairs(types.views) do
      real:show_view(from)
      H.eq(from, real:active())
      opened = {}
      feed("<leader>dm")
      H.eq({ "palette" }, opened, "palette from " .. from)
      for _, to in ipairs({ "source", "locals", "repl" }) do
        local ok, why = registry:dispatch("view." .. to)
        assert(
          ok,
          ("%s -> %s: %s (win %s)"):format(from, to, tostring(why), tostring(real:view(api.nvim_get_current_win())))
        )
        H.eq(to, real:active())
        real:show_view(from)
      end
    end
    -- Tab cycles tool panes; Source keeps native Tab.
    real:show_view("locals")
    local pane = real:pane("locals")
    local group = real:views(pane)
    feed("<Tab>")
    H.eq(group[2], real:active(), "Tab cycles " .. pane)
    feed("<S-Tab>")
    H.eq("locals", real:active(), "S-Tab cycles back")
    opened = {}
    feed("g?")
    H.eq({ "help" }, opened)
    real:show_view("source")
    H.eq(0, count(source, "n"), "no Source maps")
    -- Move Watch next to Source: same buffer, still keyboard-driven.
    local code = real:pane("source")
    real:show_view("watch")
    local picker = require("rdbg.controls").new({ actions = registry, layout = real, session = session })
    local menu = picker:palette()
    menu:filter("layout.move")
    assert(menu:confirm())
    H.eq("move_pane", menu.mode)
    menu:filter(code)
    assert(menu:confirm())
    picker:dispose()
    H.eq("watch", real:active())
    H.eq(code, real:pane("watch"))
    feed("<Tab>")
    assert(real:active() ~= "watch", "Tab from moved Watch")
    assert(real:pane(real:active()) == code)
    real:show_view("watch")
    feed("q")
    assert(not real:visible(), "q hides")
    feed("<leader>du")
    assert(real:visible(), "<leader>du restores")
    H.eq("watch", real:active(), "same view restored")
    local stable = counts()
    real:reset()
    real:show_view("stack")
    real:show_view("assembly")
    H.eq(stable, counts(), "no duplicate tool maps")
    real:hide()
  end
  unsubscribe()
  keys:dispose()
  for view, b in pairs(buffers) do
    H.eq(0, count(b, "n"), "teardown " .. view)
  end
  real:dispose()
  registry:dispose()

  ------------ <leader>dj/dk: inspected frame through the real session bridge
  do
    local Session = require("rdbg.session")
    local Stack = require("rdbg.stack")
    local f, mix = H.fake(), H.mix()
    local native = f:session()
    local bridge = Session.new({ dap = f.dap })
    vim.cmd("silent! only")
    local here = api.nvim_get_current_win()
    vim.cmd("vsplit")
    local stack_win = api.nvim_get_current_win()
    api.nvim_set_current_win(here)
    local fl = { active = "stack" }
    function fl:win(view)
      return view == "stack" and stack_win or nil
    end
    function fl:view(w)
      return w == stack_win and "stack" or nil
    end
    function fl:active()
      return self:view(api.nvim_get_current_win())
    end
    function fl:visible()
      return true
    end
    local panel
    panel = Stack.new({
      id = "stack",
      session = bridge,
      layout = fl,
      refresh = function()
        panel:render(bridge:context())
      end,
    })
    panel:attach(stack_win)
    local function render()
      panel:render(bridge:context())
    end
    local function marker(n)
      local l = api.nvim_buf_get_lines(api.nvim_win_get_buf(stack_win), n - 1, n, false)[1] or ""
      return vim.trim(l):sub(1, 3)
    end
    local reg = Actions.new({ session = bridge, layout = fl, panels = { stack = panel }, dap = f.dap })
    notes = {}
    local fk = Keys.new({ actions = reg, layout = fl, session = bridge, panels = { stack = panel }, notify = notify })
    fk:install()
    local function press(lhs)
      notes = {}
      api.nvim_set_current_win(here)
      feed(lhs)
      render()
      return bridge:context().frame and bridge:context().frame.id, notes[1]
    end

    -- Idle: both refused with a reason, nothing sent.
    local id, why = press("<leader>dk")
    H.eq(nil, id)
    H.eq("No stopped frame", why, "dk idle")
    id, why = press("<leader>dj")
    H.eq("No stopped frame", why, "dj idle")

    f.dap.set_session(native)
    native.event_stopped = function()
      native.stopped_thread_id = 7
      native.threads[7] = { id = 7, name = "main", stopped = true }
      native:request("stackTrace", { threadId = 7, startFrame = 0 }, function(_, body)
        native.threads[7].frames = body.stackFrames
        native.current_frame = body.stackFrames[1]
      end)
    end
    f:expect("stackTrace")
    f:event(native, "stopped", mix.stopped)
    f:deliver()
    -- Stopped, stack not yet known.
    id, why = press("<leader>dk")
    H.eq("Waiting for stack", why, "dk before stack")
    mix.stackTrace.totalFrames = 3
    f:reply(#f.log, mix.stackTrace)
    f:deliver()
    render()
    local exec = native.current_frame
    H.eq(11, exec.id)
    H.eq(11, bridge:context().frame.id)
    H.eq("➜", marker(2))

    -- Innermost: dj refused, selection unchanged.
    id, why = press("<leader>dj")
    H.eq(11, id)
    H.eq("Already at innermost frame", why, "dj at top")
    -- dk walks toward the caller, like dap.up().
    id, why = press("<leader>dk")
    H.eq({ 12, nil }, { id, why }, "dk -> caller")
    H.eq("➜", marker(2))
    H.eq("◆", marker(3), "Call Stack marks inspected frame")
    id = press("<leader>dk")
    H.eq(13, id, "dk -> outermost")
    id, why = press("<leader>dk")
    H.eq(13, id)
    H.eq("Already at outermost frame", why, "dk at bottom")
    -- dj walks back toward the callee, like dap.down().
    id = press("<leader>dj")
    H.eq(12, id, "dj -> callee")
    H.eq("◆", marker(3))
    -- Execution never moved: native current_frame, stopped frame, PC marker.
    assert(native.current_frame == exec, "native current_frame unchanged")
    H.eq(11, bridge:context().stopped_frame.id)
    H.eq("➜", marker(2))
    H.eq(1, #f.log, "no protocol requests for frame selection")
    H.eq(true, select(1, reg:status("frame.up")))
    H.eq(true, select(1, reg:status("frame.down")))

    -- Frames paged into the Call Stack panel are reachable too.
    local page = panel.pages[7]
    page.extra = { { id = 14, name = "extra", instructionPointerReference = "0x1" } }
    press("<leader>dk")
    id, why = press("<leader>dk")
    H.eq({ 14, nil }, { id, why }, "dk into paged frame")
    H.eq("◆", marker(6))
    id = press("<leader>dj")
    H.eq(13, id)

    -- Running: refused, selection untouched.
    native.threads[7].stopped = false
    id, why = press("<leader>dj")
    H.eq("Thread is not stopped", why, "dj running")
    native.threads[7].stopped = true

    -- Selected frame vanished from the known stack.
    bridge.stacks[7] = { { id = 99, name = "other" } }
    page.extra = {}
    id, why = press("<leader>dk")
    H.eq("Frame is no longer available", why)
    fk:dispose()
    reg:dispose()
    panel:dispose()
    bridge:dispose()
  end
end)
print("ok rdbg.keys")
