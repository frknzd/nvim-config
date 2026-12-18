-- nvim --headless --clean -l tests/rdbg/compose.lua
-- Full workspace through rdbg.setup with an injected fake dap: real session,
-- layout, panels, actions, keys and controls. Every DAP request is expected.
local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

local function feed(keys)
  api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end

local function set(list)
  local result = {}
  for _, v in ipairs(list) do
    result[v] = true
  end
  return result
end

-- Global state that setup may touch and teardown must restore.
local function snapshot(dap, buf)
  local s = { maps = {}, autocmds = {}, listeners = {}, wins = api.nvim_list_wins(), tabs = #api.nvim_list_tabpages() }
  for _, mode in ipairs({ "n", "x", "i", "t" }) do
    for _, m in ipairs(api.nvim_get_keymap(mode)) do
      table.insert(s.maps, mode .. m.lhs .. "=" .. (m.desc or m.rhs or ""))
    end
    for _, m in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
      table.insert(s.maps, "buf" .. mode .. m.lhs .. "=" .. (m.desc or m.rhs or ""))
    end
  end
  table.sort(s.maps)
  for _, a in ipairs(api.nvim_get_autocmds({})) do
    local where = a.buflocal and ("buf" .. a.buffer) or (a.group_name or "")
    -- Runtime side effects of opening windows and the .rs file, not ours.
    if where == "matchparen" or vim.startswith(where, "rust.vim") then
      goto continue
    end
    table.insert(s.autocmds, ("%s %s %s %s"):format(where, a.event, a.pattern or "", a.desc or a.command or ""))
    ::continue::
  end
  table.sort(s.autocmds)
  for _, when in ipairs({ "before", "after" }) do
    for event, list in pairs(dap.listeners[when]) do
      for key in pairs(list) do
        table.insert(s.listeners, when .. "." .. event .. "." .. tostring(key))
      end
    end
  end
  for key in pairs(dap.listeners.on_session) do
    table.insert(s.listeners, "on_session." .. tostring(key))
  end
  table.sort(s.listeners)
  s.defaults = vim.deepcopy(rawget(dap.defaults, "fallback"))
  return s
end

-- Compare snapshots, reporting only what differs.
local function same(expected, actual, label)
  local diff = {}
  for key, list in pairs(expected) do
    if key == "maps" or key == "autocmds" or key == "listeners" then
      local count = {}
      for _, v in ipairs(list) do
        count[v] = (count[v] or 0) + 1
      end
      for _, v in ipairs(actual[key]) do
        count[v] = (count[v] or 0) - 1
      end
      for v, n in pairs(count) do
        if n ~= 0 then
          table.insert(diff, ("%s %+d %s"):format(key, -n, v))
        end
      end
    elseif not vim.deep_equal(list, actual[key]) then
      table.insert(diff, key .. ": " .. vim.inspect(list) .. " ~= " .. vim.inspect(actual[key]))
    end
  end
  if #diff > 0 then
    table.sort(diff)
    error(label .. ":\n" .. table.concat(diff, "\n"), 2)
  end
end

H.run(function()
  local rdbg = H.load("rdbg")
  vim.o.columns, vim.o.lines = 200, 50
  vim.g.mapleader = " "
  local root = assert(vim.uv.fs_realpath("."))
  local file = H.state .. "/main.rs"
  vim.fn.mkdir(H.state, "p")
  local text = {}
  for i = 1, 20 do
    text[i] = ("let line_%02d = %d;"):format(i, i)
  end
  vim.fn.writefile(text, file)
  file = assert(vim.uv.fs_realpath(file))

  -- The user's editing context: a modified buffer with its own maps.
  vim.cmd.edit(vim.fn.fnameescape(H.state .. "/notes.txt"))
  local origin, user = api.nvim_get_current_win(), api.nvim_get_current_buf()
  api.nvim_buf_set_lines(user, 0, -1, false, { "unsaved", "notes" })
  api.nvim_win_set_cursor(origin, { 2, 1 })
  vim.keymap.set("n", "q", "<Nop>", { buffer = user, desc = "user q" })
  vim.keymap.set("n", "<F5>", "<Nop>", { desc = "user F5" })
  vim.wo[origin].statusline = "user status"
  local chrome = function()
    return {
      vim.wo[origin].statusline,
      vim.wo[origin].winbar,
      vim.o.laststatus,
      vim.o.showtabline,
      vim.o.statusline,
      vim.o.mouse,
      api.nvim_win_get_buf(origin),
      api.nvim_win_get_cursor(origin),
    }
  end
  local editor = chrome()

  local f = H.fake()
  local dap = f.dap
  dap.defaults.fallback.switchbuf, dap.defaults.fallback.terminal_win_cmd = "usetab", "split"
  local entries, bp = {}, {}
  function bp.get()
    return vim.deepcopy(entries)
  end
  function dap.set_breakpoint()
    local b, line = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1]
    entries[b] = { { buf = b, line = line } }
  end
  function dap.toggle_breakpoint()
    local b, line = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1]
    entries[b] = not entries[b] and { { buf = b, line = line } } or nil
  end
  function dap.clear_breakpoints()
    entries = {}
  end
  local repl = {}
  function repl.append()
    for _, b in ipairs(api.nvim_list_bufs()) do
      if vim.bo[b].filetype == "dap-repl" then
        return
      end
    end
    local b = api.nvim_create_buf(true, true)
    vim.bo[b].filetype = "dap-repl"
  end

  local current
  local function send(s, name, args, cb)
    f:expect(name, args)
    s:request(name, args, cb)
    return #f.log
  end
  local function reply(i, body, err)
    f:reply(i, body, err)
    f:deliver()
  end
  local function event(s, name, body)
    f:event(s, name, body or {})
    f:deliver()
  end
  local function last(command)
    for i = #f.log, 1, -1 do
      if f.log[i].command == command then
        return i
      end
    end
    error("no request " .. command)
  end
  local function step(command)
    return function(opts)
      local s = current
      s.threads[7].stopped, s.stopped_thread_id = false, nil
      send(s, command, { threadId = 7, granularity = opts and opts.granularity })
    end
  end
  dap.step_over, dap.step_into, dap.step_out = step("next"), step("stepIn"), step("stepOut")
  function dap.continue()
    local s = current
    s.threads[7].stopped, s.stopped_thread_id = false, nil
    send(s, "continue", { threadId = 7 })
  end
  function dap.pause()
    send(current, "pause", { threadId = 7 })
  end
  function dap.terminate()
    send(current, "terminate", {})
  end

  local function frames(line, x, base)
    local src = { name = "main.rs", path = file }
    return {
      stackFrames = {
        { id = base + 1, name = "mix", source = src, line = line, column = 1, instructionPointerReference = "0x1004" },
        { id = base + 2, name = "main", source = src, line = 16, column = 1, instructionPointerReference = "0x2008" },
        { id = base + 3, name = "_start", line = 0, column = 0, instructionPointerReference = "0x3000" },
      },
      totalFrames = 3,
      vars = {
        { name = "x", type = "i32", value = tostring(x), variablesReference = 0 },
        { name = "pair", type = "Pair", value = "Pair { .. }", variablesReference = 31 },
      },
    }
  end
  local scopes = {
    { name = "Local", presentationHint = "locals", variablesReference = 21, expensive = false },
    { name = "Registers", presentationHint = "registers", variablesReference = 22, expensive = false },
  }
  local function instructions(base, line)
    local src = { name = "main.rs", path = file }
    return {
      instructions = {
        { address = base:gsub("..$", "00"), instruction = "nop", location = src, line = line - 1 },
        { address = base, instruction = "add eax, ecx", location = src, line = line },
        { address = base:gsub("..$", "0c"), instruction = "ret", location = src, line = line + 1 },
      },
    }
  end
  local function disassemble(address)
    f:expect("disassemble", {
      memoryReference = address,
      instructionOffset = -32,
      instructionCount = 64,
      resolveSymbols = true,
    })
  end

  -- nvim-dap's native stop: stackTrace -> scopes -> variables, nested in callbacks.
  local function stop(s, body, reason)
    s.message_requests = s.message_requests or {}
    s.threads[7] = s.threads[7] or { id = 7, name = "main" }
    s.threads[7].stopped = true
    s.event_stopped = function()
      s.stopped_thread_id = 7
      send(s, "stackTrace", { threadId = 7, startFrame = 0 }, function(_, st)
        s.threads[7].frames = st.stackFrames
        s.current_frame = st.stackFrames[1]
        local frame = s.current_frame
        local args = { frameId = frame.id }
        s.message_requests[s.seq] = args
        f:expect("scopes", args)
        s:request("scopes", args, function(_, sc)
          frame.scopes = vim.deepcopy(sc.scopes)
          local v = { variablesReference = 21 }
          s.message_requests[s.seq] = v
          f:expect("variables", v)
          s:request("variables", v, function(_, vars)
            frame.scopes[1].variables = vars.variables
          end)
        end)
      end)
    end
    event(s, "stopped", { threadId = 7, reason = reason or "breakpoint", allThreadsStopped = true })
    local i = last("stackTrace")
    reply(i, body)
    reply(last("scopes"), { scopes = scopes })
    reply(last("variables"), { variables = body.vars })
  end

  local base = snapshot(dap, user)
  local wins_created = 0
  local h

  ------------------------------------------------------------ failed setup
  -- Adapter failure (dap without listeners) and a failing panel factory both
  -- leave nothing behind; setup can be retried.
  assert(not pcall(rdbg.setup, { dap = { defaults = {} } }))
  assert(rdbg.handle() == nil)
  local ok, err = pcall(rdbg.setup, {
    dap = dap,
    breakpoints = bp,
    repl = repl,
    install_keys = true,
    factories = {
      threads = function()
        error("boom")
      end,
    },
  })
  assert(not ok and tostring(err):find("boom"), err)
  same(base, snapshot(dap, user), "failed setup restored state")
  assert(rdbg.handle() == nil)
  H.eq(false, (rdbg.dispatch("continue")), "dispatch before setup")

  ------------------------------------------------------------ setup
  local notices = {}
  h = rdbg.setup({
    dap = dap,
    breakpoints = bp,
    repl = repl,
    install_keys = true,
    notify = function(msg)
      table.insert(notices, msg)
    end,
  })
  local again = snapshot(dap, user)
  assert(rdbg.setup({ dap = dap }) == h, "setup is idempotent")
  same(again, snapshot(dap, user), "second setup changed nothing")
  assert(h:settle())
  local panels, layout, session, controller = h.panels, h.layout, h.session, h.controller
  H.eq(#require("rdbg.types").views, vim.tbl_count(controller.panels))
  assert(not layout:visible() and #api.nvim_list_wins() == #base.wins, "no windows before launch")
  H.eq("WinBar", api.nvim_get_hl(0, { name = "RdbgTabActive" }).link)
  local au = api.nvim_create_autocmd("WinNew", {
    callback = function()
      wins_created = wins_created + 1
    end,
  })

  -- Duplicate panel ids are rejected by the controller.
  assert(not pcall(controller.add, controller, { id = "stack" }))
  assert(not pcall(controller.add, controller, { id = "nope" }))

  -- Burst of refreshes coalesces into one flush.
  local flushes = controller.stats.flushes
  for _ = 1, 5 do
    controller:refresh()
  end
  assert(h:settle())
  H.eq(flushes + 1, controller.stats.flushes, "coalesced refresh")

  local function lines(view)
    local win = assert(layout:win(view), view .. " not visible")
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
  end
  local function find_row(panel, name)
    local win = layout:win(panel.id)
    for i = 1, api.nvim_buf_line_count(api.nvim_win_get_buf(win)) do
      local r = panel:row(i)
      if r and r.node and r.node.name == name then
        return r
      end
    end
  end
  local function palette(...)
    local p = h.controls:palette()
    local results
    for _, query in ipairs({ ... }) do
      p:filter(query)
      results = { p:confirm() }
      assert(results[1], results[2])
    end
    return unpack(results)
  end
  local function winbar(view)
    return vim.wo[layout:win(view)].winbar
  end
  -- Every visible panel shows the same session state.
  local function consistent(label)
    assert(h:settle(), label)
    local ctx = session:context()
    for id, win in pairs(controller.attached) do
      H.eq(layout:win(id), win, label .. ": stale attachment " .. id)
    end
    for _, id in ipairs(require("rdbg.types").views) do
      if layout:win(id) then
        assert(controller.attached[id], label .. ": unattached " .. id)
      end
    end
    if ctx.phase ~= "paused" or not ctx.frame then
      return ctx
    end
    if layout:win("stack") then
      for i, line in ipairs(lines("stack")) do
        local r = panels.stack:row(i)
        local marker = vim.trim(line):sub(1, 3)
        local selected, pc = marker == "◆", marker == "➜"
        H.eq(selected, r.data.frame_id == ctx.frame.id and not pc, label .. ": stack selection")
        H.eq(pc, r.data.frame_id == ctx.stopped_frame.id, label .. ": stack pc")
      end
    end
    local swin = layout:win("source")
    if swin and ctx.frame.source then
      H.eq(file, api.nvim_buf_get_name(api.nvim_win_get_buf(swin)), label .. ": source file")
      H.eq(ctx.frame.line, api.nvim_win_get_cursor(swin)[1], label .. ": source line")
    end
    if layout:win("assembly") and panels.assembly.completed then
      local asm = panels.assembly
      H.eq(ctx.frame.instructionPointerReference, asm:row(asm:selected_line()).address, label .. ": asm selection")
    end
    if layout:win("locals") then
      H.eq(ctx.generation, panels.locals.tree.ctx.generation, label .. ": locals generation")
    end
    local code = (swin and "source") or (layout:win("assembly") and "assembly")
    if code then
      assert(winbar(code):find(ctx.phase, 1, true), label .. ": winbar " .. winbar(code))
    end
    return ctx
  end

  ------------------------------------------------------------ start
  local s = f:session()
  s.config.cwd = H.state
  current = s
  s.capabilities.supportsDisassembleRequest = true
  dap.set_session(s)
  assert(h:settle())
  assert(layout:visible(), "auto-show at launch")
  H.eq(5, #layout:panes())
  H.eq("starting", session:context().phase)
  local tab = api.nvim_get_current_tabpage()
  event(s, "initialized")
  consistent("running")
  H.eq("running", session:context().phase)
  local created = wins_created

  ------------------------------------------------------------ stop
  local stop1 = frames(8, 42, 10)
  stop(s, stop1)
  disassemble("0x1004")
  assert(h:settle())
  reply(last("disassemble"), instructions("0x1004", 8))
  local ctx = consistent("stop 1")
  H.eq({ "paused", 1, 11 }, { ctx.phase, ctx.stop_id, ctx.frame.id })
  H.eq("42", find_row(panels.locals, "x").node.value)
  assert(winbar("source"):find("paused: breakpoint", 1, true))
  H.eq(0, controller.stats.renders.registers, "hidden registers never rendered")
  assert(vim.tbl_contains(lines("assembly"), " 0x1004:\t\tadd eax, ecx"))

  -- Layout-only changes (focus) never repaint panels.
  local renders = vim.deepcopy(controller.stats.renders)
  local tick = api.nvim_buf_get_changedtick(panels.stack.buf)
  api.nvim_set_current_win(layout:win("stack"))
  api.nvim_set_current_win(layout:win("source"))
  assert(h:settle())
  H.eq(renders, controller.stats.renders, "focus changes do not render")
  H.eq(tick, api.nvim_buf_get_changedtick(panels.stack.buf))

  ------------------------------------------------------------ select
  -- Click the caller frame: frame-dependent views follow, no extra stack reads.
  disassemble("0x2008")
  f:expect("scopes", { frameId = 12 })
  local ok2, why = h.controls:click({ win = layout:win("stack"), line = 3, col = 4 })
  assert(ok2, why)
  assert(h:settle())
  reply(last("disassemble"), instructions("0x2008", 16))
  reply(last("scopes"), { scopes = { { name = "Local", presentationHint = "locals", variablesReference = 41 } } })
  f:expect("variables", { variablesReference = 41 })
  assert(h:settle())
  reply(last("variables"), { variables = { { name = "y", value = "7", variablesReference = 0 } } })
  ctx = consistent("select caller")
  H.eq(12, ctx.frame.id)
  assert(winbar("source"):find("inspecting", 1, true), winbar("source"))
  assert(find_row(panels.locals, "y"))

  -- Stale replies: select caller again, return to PC before replies arrive.
  disassemble("0x1004")
  assert(h:dispatch("return_to_pc"))
  assert(h:settle())
  reply(last("disassemble"), instructions("0x1004", 8))
  consistent("return to pc")
  disassemble("0x2008")
  f:expect("scopes", { frameId = 12 })
  assert(h:dispatch("row.open", { win = layout:win("stack"), line = 3 }))
  assert(h:settle())
  local stale_asm, stale_scopes = last("disassemble"), last("scopes")
  disassemble("0x1004")
  assert(h:dispatch("return_to_pc"))
  assert(h:settle())
  local fresh = last("disassemble")
  reply(stale_asm, instructions("0x2008", 16))
  reply(stale_scopes, { scopes = {} })
  assert(h:settle())
  reply(fresh, instructions("0x1004", 8))
  ctx = consistent("stale replies dropped")
  H.eq(11, ctx.frame.id)
  H.eq("42", find_row(panels.locals, "x").node.value)

  ------------------------------------------------------------ step
  assert(h:dispatch("step_over", { view = "source" }))
  H.eq({ threadId = 7, granularity = "statement" }, f.log[last("next")].args)
  reply(last("next"), {})
  consistent("running after step")
  assert(lines("stack")[1]:find("running", 1, true))
  -- Interrupt from a tool pane. A successful reply alone is not a stop.
  api.nvim_set_current_win(layout:win("locals"))
  H.eq("<F6> pause", h.controls:footer(10))
  feed("<F6>")
  reply(last("pause"), {})
  H.eq("running", session:context().phase)
  local stop2 = frames(9, 43, 10)
  stop(s, stop2, "pause")
  disassemble("0x1004")
  assert(h:settle())
  reply(last("disassemble"), instructions("0x1004", 9))
  ctx = consistent("stop 2")
  H.eq({ "paused", "pause", 2 }, { ctx.phase, ctx.reason, ctx.stop_id })
  H.eq("locals", layout:active(), "pause preserves tool focus")
  assert(not h.controls:footer(120):find("<F6>", 1, true))
  local x = find_row(panels.locals, "x")
  H.eq({ "43", true }, { x.node.value, x.changed }, "value diff across stops")
  H.eq(created, wins_created, "no windows created by stops")

  -- F9 in Source, then open the breakpoint row: routed back into Source.
  api.nvim_set_current_win(layout:win("source"))
  api.nvim_win_set_cursor(0, { 12, 0 })
  feed("<F9>")
  assert(h:dispatch("view.breakpoints"))
  assert(h:settle())
  assert(lines("breakpoints")[2]:find("main.rs:12", 1, true), lines("breakpoints")[2])
  api.nvim_win_set_cursor(layout:win("source"), { 3, 0 })
  assert(h:dispatch("row.open", { win = layout:win("breakpoints"), line = 2 }))
  H.eq("source", layout:active())
  H.eq(12, api.nvim_win_get_cursor(layout:win("source"))[1])
  feed("<F9>")
  assert(h:settle())
  H.eq({ "No breakpoints (F9 to add)" }, lines("breakpoints"))
  assert(h:dispatch("return_to_pc"))
  assert(h:dispatch("view.stack"))
  consistent("back to pc")

  ------------------------------------------------------------ palette, footer, click after move/zoom/resize
  api.nvim_set_current_win(layout:win("locals"))
  assert(h:settle())
  local footer = vim.wo[layout:win("locals")][0].statusline
  assert(footer ~= "", "focused pane footer")
  H.eq("", vim.wo[layout:win("stack")][0].statusline, "one footer only")
  palette("move view", "navigation")
  assert(h:settle())
  H.eq("navigation", layout:pane("locals"))
  consistent("after move")
  local pair = find_row(panels.locals, "pair")
  f:expect("variables", { variablesReference = 31 })
  assert(h.controls:click({ win = layout:win("locals"), line = pair.line, col = pair.disclosure }))
  reply(last("variables"), { variables = { { name = "left", value = "7", variablesReference = 0 } } })
  assert(h:settle())
  assert(find_row(panels.locals, "left"), "expanded in moved view")
  assert(vim.wo[layout:win("locals")][0].statusline ~= "", "footer follows moved view")

  local sizes = {}
  for _, pane in ipairs(layout:panes()) do
    sizes[pane] = api.nvim_win_get_width(layout.windows[pane])
  end
  palette("zoom")
  assert(h:settle())
  H.eq(1, #layout:panes())
  consistent("zoomed")
  H.eq({ locals = layout:win("locals") }, controller.attached, "only the zoomed view is attached")
  assert(
    h.controls:click({ win = layout:win("locals"), line = find_row(panels.locals, "pair").line, col = pair.disclosure })
  )
  assert(h:settle())
  assert(not find_row(panels.locals, "left"), "collapse in zoomed view")
  assert(h:dispatch("layout.zoom"))
  assert(h:settle())
  for _, pane in ipairs(layout:panes()) do
    H.eq(sizes[pane], api.nvim_win_get_width(layout.windows[pane]), "zoom restores " .. pane)
  end
  consistent("unzoomed")

  vim.o.columns, vim.o.lines = 120, 35
  api.nvim_exec_autocmds("VimResized", {})
  assert(h:settle())
  assert(h:settle())
  ctx = consistent("standard size")
  assert(not layout:win("assembly"), "standard folds assembly into code")
  -- Tab label click in the code pane swaps to the existing assembly (no refetch).
  assert(h.controls:click({ view = "assembly", win = layout:win("source") }))
  ctx = consistent("assembly via tab click")
  assert(layout:win("assembly") and not layout:win("source"))
  assert(vim.wo[layout:win("assembly")][0].statusline ~= "", "assembly footer")
  palette("show source")
  palette("reset layout")
  vim.o.columns, vim.o.lines = 200, 50
  api.nvim_exec_autocmds("VimResized", {})
  assert(h:settle())
  assert(h:settle())
  H.eq(5, #layout:panes())
  H.eq("inspector", layout:pane("locals"))
  consistent("wide again")

  ------------------------------------------------------------ hide, stop while hidden, show
  assert(h:dispatch("view.threads"))
  assert(h:settle())
  assert(h:dispatch("view.locals"))
  assert(h:settle())
  assert(rdbg.hide())
  assert(h:settle())
  assert(not layout:visible())
  H.eq(origin, api.nvim_get_current_win(), "hide returns to editing window")
  H.eq(editor, chrome(), "editor chrome while hidden")
  H.eq({}, controller.attached, "hidden: nothing attached")
  created = wins_created
  renders = vim.deepcopy(controller.stats.renders)
  feed("<F10>") -- global key from the editing window
  reply(last("next"), {})
  stop(s, frames(10, 44, 10), "step")
  assert(h:settle())
  H.eq(3, session:context().stop_id)
  H.eq(created, wins_created, "no windows while hidden")
  assert(not layout:visible())
  for id, n in pairs(renders) do
    if id ~= "output" then
      H.eq(n, controller.stats.renders[id], "hidden render " .. id)
    end
  end

  disassemble("0x1004")
  assert(rdbg.toggle())
  assert(h:settle())
  reply(last("disassemble"), instructions("0x1004", 10))
  ctx = consistent("shown after hidden stop")
  assert(layout:win("threads") and not layout:win("stack"), "navigation subview restored")
  H.eq("locals", layout:active(), "focus restored")
  H.eq("44", find_row(panels.locals, "x").node.value)

  ------------------------------------------------------------ exit, dismiss
  assert(h:dispatch("view.stack"))
  assert(h:dispatch("continue"))
  reply(last("continue"), {})
  event(s, "exited", { exitCode = 0 })
  event(s, "terminated")
  s:close()
  dap.set_session(nil)
  ctx = consistent("exited")
  H.eq({ "exited", 0 }, { ctx.phase, ctx.exit_code })
  assert(layout:visible(), "final snapshot stays visible")
  assert(winbar("source"):find("exited (0)", 1, true), winbar("source"))
  local final = lines("stack")
  assert(final[1]:find("exited 0", 1, true) and final[3]:find("mix", 1, true), final[1])
  assert(find_row(panels.locals, "x"), "final locals retained")
  assert(vim.tbl_contains(lines("assembly"), " 0x1004:\t\tadd eax, ecx"), "final assembly retained")
  H.eq(false, (h:dispatch("step_over", { view = "source" })), "stepping disabled after exit")

  api.nvim_set_current_win(layout:win("stack"))
  feed("q") -- dismiss from a tool pane
  assert(h:settle())
  assert(not layout:visible() and not api.nvim_tabpage_is_valid(tab))
  H.eq(editor, chrome(), "editor chrome restored on dismissal")
  H.eq(1, #api.nvim_list_tabpages())
  feed("q") -- the user's own buffer map still works
  H.eq("exited", session:context().phase, "final status retained after dismissal")

  ------------------------------------------------------------ restart, hidden exit
  local s2 = f:session()
  s2.config.cwd = H.state
  current = s2
  s2.capabilities.supportsDisassembleRequest = true
  dap.set_session(s2)
  assert(h:settle())
  assert(layout:visible(), "restart shows again")
  event(s2, "initialized")
  stop(s2, frames(5, 1, 50))
  disassemble("0x1004")
  assert(h:settle())
  reply(last("disassemble"), instructions("0x1004", 5))
  ctx = consistent("restart stop")
  H.eq({ 1, 51 }, { ctx.stop_id, ctx.frame.id })
  assert(not lines("stack")[1]:find("stale", 1, true), "no old snapshot")
  assert(rdbg.hide())
  assert(h:settle())
  created = wins_created
  event(s2, "exited", { exitCode = 3 })
  s2:close()
  dap.set_session(nil)
  assert(h:settle())
  assert(not layout:visible(), "hidden workspace never reopens on exit")
  H.eq(created, wins_created)
  H.eq({ "exited", 3 }, { session:context().phase, session:context().exit_code })
  assert(rdbg.toggle())
  consistent("final after hidden exit")
  assert(winbar("source"):find("exited (3)", 1, true))
  assert(rdbg.hide())

  ------------------------------------------------------------ failed launch, teardown
  local s3 = f:session()
  s3.config.cwd = H.state
  current = s3
  dap.set_session(s3)
  assert(h:settle())
  assert(layout:visible())
  send(s3, "launch", {})
  reply(last("launch"), nil, { message = "program not found" })
  s3:close()
  dap.set_session(nil)
  ctx = consistent("failed launch")
  H.eq({ "error", "program not found" }, { ctx.phase, ctx.reason })
  assert(winbar("source"):find("error", 1, true))
  api.nvim_del_autocmd(au)
  rdbg.teardown()
  rdbg.teardown()
  same(base, snapshot(dap, user), "teardown restored maps, autocmds, windows, dap hooks")
  H.eq(editor, chrome(), "editor chrome after teardown")
  H.eq(origin, api.nvim_get_current_win())
  H.eq({ "unsaved", "notes" }, api.nvim_buf_get_lines(user, 0, -1, false))
  assert(vim.bo[user].modified)
  H.eq(false, (h:dispatch("continue")))

  ------------------------------------------------------------ lazy key entrypoints
  local specs = rdbg.keys({ dap = dap, breakpoints = bp, repl = repl })
  assert(rdbg.handle() == nil, "specs do not set up")
  local lazy = {}
  for _, spec in ipairs(specs) do
    lazy[spec.mode .. spec[1]] = spec
  end
  assert(set(vim.tbl_keys(lazy))["n<leader>du"] and lazy["x<leader>de"])
  lazy["n<leader>du"][2]()
  h = assert(rdbg.handle(), "first press sets up")
  assert(h:settle())
  assert(h.layout:visible(), "lazy toggle shows the workspace")
  rdbg.teardown()
  same(base, snapshot(dap, user), "lazy setup torn down")
  H.eq({}, notices)
end)
print("ok rdbg.compose")
