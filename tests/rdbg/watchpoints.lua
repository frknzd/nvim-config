-- Data breakpoints: Locals/Watch rows -> dataBreakpointInfo -> Breakpoints
-- setDataBreakpoints, through the shared action registry.
local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Session = H.load("rdbg.session")
  local Variables = H.load("rdbg.variables")
  local Breakpoints = H.load("rdbg.breakpoints")
  local Actions = H.load("rdbg.actions")
  local Keys = H.load("rdbg.keys")
  local api = vim.api
  local fake, mix = H.fake(), H.mix()
  local s = fake:session()
  fake.dap.set_session(s)
  local session = Session.new({ dap = fake.dap })
  s.stopped_thread_id = 7
  local frames = mix.stackTrace.stackFrames
  local function stop()
    s.threads[7] = { stopped = true, frames = frames }
    s.current_frame = frames[1]
    session:stop(mix.stopped, s.seq)
  end
  local function settle()
    local done
    vim.schedule(function()
      done = true
    end)
    H.wait(function()
      return done
    end)
    assert(not fake.failure, fake.failure)
  end
  -- Replies to session:request are scheduled; breakpoint writes are not.
  local function reply(body, err, index)
    fake:reply(index or #fake.log, body, err)
    fake:deliver()
    settle()
  end
  local choices, choose
  local original_select = vim.ui.select
  vim.ui.select = function(items, _, cb)
    choices, choose = items, cb
  end

  -- Source breakpoints must survive every data breakpoint change.
  local src = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(src, H.state .. "/main.rs")
  api.nvim_buf_set_lines(src, 0, -1, false, { "fn main() {", "}" })
  local entries = { [src] = { { buf = src, line = 2 } } }
  local before = vim.deepcopy(entries)
  local bp = {
    get = function()
      return vim.deepcopy(entries)
    end,
  }
  function fake.dap.clear_breakpoints()
    entries = {}
  end

  local wins = { locals = api.nvim_get_current_win() }
  for _, id in ipairs({ "watch", "breakpoints" }) do
    vim.cmd("split")
    wins[id] = api.nvim_get_current_win()
  end
  local layout = {}
  function layout:win(id)
    return wins[id]
  end
  function layout:view(win)
    for id, w in pairs(wins) do
      if w == win then
        return id
      end
    end
  end
  local provider = {}
  local function refresh() end
  local locals = Variables.new({ id = "locals", session = session, provider = provider, refresh = refresh })
  local watch = Variables.new({
    id = "watch",
    session = session,
    provider = provider,
    refresh = refresh,
    load = function(_, _, publish)
      publish({ Variables.node("count", { result = "3", variablesReference = 0 }), { name = "bad", error = "nope" } })
    end,
  })
  local infos = {}
  local panel = Breakpoints.new({
    session = session,
    layout = layout,
    refresh = refresh,
    dap = fake.dap,
    breakpoints = bp,
    jump_source = function() end,
    notify = function(msg, level)
      table.insert(infos, { msg, level })
    end,
  })
  local panels = { locals = locals, watch = watch, breakpoints = panel }
  local registry = Actions.new({ session = session, layout = layout, panels = panels, dap = fake.dap })
  local notes = {}
  local keys = Keys.new({
    actions = registry,
    layout = layout,
    session = session,
    panels = panels,
    notify = function(msg)
      table.insert(notes, msg)
    end,
  })
  local function bound(view)
    return vim.tbl_contains(Keys.tool_keys(view), function(k)
      return vim.deep_equal(k, { "n", "B", "breakpoint.data" })
    end, { predicate = true })
  end
  assert(bound("locals") and bound("watch") and not bound("registers"))

  stop()
  locals:attach(wins.locals)
  watch:attach(wins.watch)
  panel:attach(wins.breakpoints)
  fake:expect("scopes", { frameId = 11 })
  locals:render(session:context())
  fake:expect("variables", { variablesReference = 21 })
  reply(mix.scopes)
  reply(mix.variables[21])
  locals:render(session:context())
  watch:render(session:context())
  local function draw()
    panel:render(session:context())
    return table.concat(api.nvim_buf_get_lines(panel.buf, 0, -1, false), "\n")
  end
  local function dispatch(view, line)
    return registry:dispatch("breakpoint.data", { win = wins[view], line = line })
  end
  local function status(view, line)
    return registry:status("breakpoint.data", { win = wins[view], line = line })
  end
  H.eq("x", locals:row(2).node.name)

  -- Capability gates every row, and the action is limited to Locals/Watch.
  local ok, why = status("locals", 2)
  assert(not ok and why:find("does not support"), why)
  s.capabilities.supportsDataBreakpoints = true
  stop()
  fake:expect("scopes", { frameId = 11 })
  locals:render(session:context())
  fake:expect("variables", { variablesReference = 21 })
  reply(mix.scopes)
  reply(mix.variables[21])
  locals:render(session:context())
  watch:render(session:context())
  assert(status("locals", 2))
  assert(status("watch", 2))
  ok, why = status("watch", 3)
  assert(not ok and why:find("current value"), "error rows are unsupported")
  ok, why = status("breakpoints", 1)
  assert(not ok)

  -- Adapter refusal (dataId = null) is reported on the row.
  fake:expect("dataBreakpointInfo", { variablesReference = 21, name = "x" })
  assert(dispatch("locals", 2))
  reply({ dataId = nil, description = "x lives in a register" })
  locals:render(session:context())
  H.eq("x lives in a register", locals:row(2).node.error)
  fake:expect("dataBreakpointInfo", { variablesReference = 21, name = "pair" })
  assert(dispatch("locals", 3))
  reply(nil, { message = "busy" })
  H.eq("busy", locals:row(3).node.error)

  -- Only the access types the adapter reports are offered; cancel adds nothing.
  fake:expect("dataBreakpointInfo", { variablesReference = 21, name = "pair" })
  assert(dispatch("locals", 3))
  reply({ dataId = "0x2000", description = "pair (8 bytes)", accessTypes = { "write", "readWrite" } })
  H.eq({ "write", "readWrite" }, choices)
  choose(nil)
  H.eq(7, #fake.log, "cancel sends nothing")
  fake:expect("dataBreakpointInfo", { variablesReference = 21, name = "pair" })
  assert(dispatch("locals", 3))
  reply({ dataId = "0x2000", description = "pair (8 bytes)", accessTypes = { "write", "readWrite" } })
  fake:expect("setDataBreakpoints", { breakpoints = { { dataId = "0x2000", accessType = "readWrite" } } })
  choose("readWrite")
  assert(draw():find("☑ ◌ read/write pair", 1, true))
  fake:reply(#fake.log, { breakpoints = { { id = 5, verified = true } } })
  fake:deliver()
  local text = draw()
  assert(text:find("☑ ● read/write pair · pair (8 bytes)", 1, true), text)
  assert(text:find("main.rs:2", 1, true), "source row kept")

  -- Watch roots use the expression in the selected frame; one type is implicit.
  fake:expect("dataBreakpointInfo", { name = "count", frameId = 11 })
  assert(dispatch("watch", 2))
  fake:expect("setDataBreakpoints", {
    breakpoints = { { dataId = "0x2000", accessType = "readWrite" }, { dataId = "g:count", accessType = "write" } },
  })
  reply({ dataId = "g:count", description = "count", accessTypes = { "write" }, canPersist = true })
  fake:reply(#fake.log, {
    breakpoints = { { id = 5, verified = true }, { id = 6, verified = false, message = "too many watchpoints" } },
  })
  fake:deliver()
  text = draw()
  assert(text:find("☑  write count  too many watchpoints", 1, true), text)
  assert(panel:open(panel:row(4)))
  H.eq(
    "Data breakpoint: count\nBreak on: write\nTarget: count\nStatus: unverified - too many watchpoints",
    infos[#infos][1]
  )
  -- Duplicates are refused (and reported) without a write.
  fake:expect("dataBreakpointInfo", { name = "count", frameId = 11 })
  assert(dispatch("watch", 2))
  reply({ dataId = "g:count", description = "count", accessTypes = { "write" } })
  watch:render(session:context())
  H.eq("Data breakpoint already exists", watch:row(2).node.error)
  fake:event(s, "breakpoint", { reason = "changed", breakpoint = { id = 6, verified = true } })
  fake:deliver()
  assert(draw():find("☑ ● write count", 1, true))

  -- Disable, re-enable and delete without touching other breakpoints.
  local row = panel:row(3)
  H.eq(true, row.watchpoint)
  fake:expect("setDataBreakpoints", { breakpoints = { { dataId = "g:count", accessType = "write" } } })
  assert(panel:enable(row))
  fake:reply(#fake.log, { breakpoints = { { id = 6, verified = true } } })
  fake:deliver()
  assert(draw():find("☐ ○ read/write pair", 1, true))
  fake:expect("setDataBreakpoints", {
    breakpoints = { { dataId = "0x2000", accessType = "readWrite" }, { dataId = "g:count", accessType = "write" } },
  })
  assert(panel:enable(panel:row(3)))
  fake:reply(#fake.log, { breakpoints = { { id = 5, verified = true }, { id = 6, verified = true } } })
  fake:deliver()
  -- A rejected write rolls back to the acknowledged list and says so.
  fake:expect("setDataBreakpoints", { breakpoints = { { dataId = "0x2000", accessType = "readWrite" } } })
  assert(panel:delete(panel:row(4)))
  fake:reply(#fake.log, nil, { message = "denied" })
  fake:deliver()
  text = draw()
  assert(text:find("Data breakpoint update failed: denied", 1, true), text)
  H.eq("g:count", panel:row(4).data.dataId, "rolled back")
  fake:expect("setDataBreakpoints", { breakpoints = { { dataId = "0x2000", accessType = "readWrite" } } })
  assert(panel:delete(panel:row(4)))
  fake:reply(#fake.log, { breakpoints = { { id = 5, verified = true } } })
  fake:deliver()
  draw()
  assert(not panel:row(4))
  -- Open shows the full target and access the narrow rail may clip.
  assert(panel:open(panel:row(3)))
  H.eq(vim.log.levels.INFO, infos[#infos][2])
  H.eq("Data breakpoint: pair\nBreak on: read/write\nTarget: pair (8 bytes)\nStatus: enabled", infos[#infos][1])
  H.eq(before, entries, "source breakpoints untouched")

  -- Data IDs belong to their session: a reply from another run is refused,
  -- and stale info replies are dropped when the selection changes.
  local ok2, reason = panel:add_data({ session = {}, dataId = "0x9", description = "old" })
  assert(not ok2 and reason:find("expired"), reason)
  fake:expect("dataBreakpointInfo", { variablesReference = 21, name = "x" })
  assert(dispatch("locals", 2))
  assert(session:select_frame(7, frames[2]))
  reply({ dataId = "0x1", description = "x" })
  H.eq(1, #panel.data_runs[s].items, "stale info dropped")

  -- Clear removes data breakpoints together with every other kind.
  fake:expect("setDataBreakpoints", { breakpoints = {} })
  assert(panel:clear())
  fake:reply(#fake.log, { breakpoints = {} })
  fake:deliver()
  draw()
  assert(not panel:row(2))
  H.eq({}, entries)

  -- Restart invalidates every dataId of the run: rows vanish, nothing is resent.
  fake:expect("setDataBreakpoints", { breakpoints = { { dataId = "0x3", accessType = "write" } } })
  ok, why = panel:add_data({ session = s, dataId = "0x3", accessType = "write", description = "x" })
  assert(ok, why)
  fake:reply(#fake.log, { breakpoints = { { id = 9, verified = true } } })
  fake:deliver()
  assert(draw():find("☑ ● write x", 1, true))
  -- Long Unicode names are clipped by display cells so access and state stay
  -- in view; the full name and description remain one <CR> away.
  local long = "größe_日本語_変数名_とても長い名前"
  fake:expect("setDataBreakpoints", {
    breakpoints = { { dataId = "0x3", accessType = "write" }, { dataId = "0x4", accessType = "read" } },
  })
  ok, why =
    panel:add_data({ session = s, dataId = "0x4", accessType = "read", name = long, description = "4 bytes at 0x4" })
  assert(ok, why)
  fake:reply(#fake.log, { breakpoints = { { id = 9, verified = true }, { id = 10, verified = true } } })
  fake:deliver()
  vim.o.columns = 200 -- room for the full label beside the always-shown setting columns
  draw()
  local line = vim.trim(api.nvim_buf_get_lines(panel.buf, 2, 3, false)[1])
  local shown = line:match("^☑ ● read (.-) · 4 bytes at 0x4$")
  assert(shown and shown:find("…$") and vim.fn.strdisplaywidth(shown) <= 24, line)
  H.eq(1, vim.fn.stridx(long, (shown:gsub("…$", ""))) + 1, "clipped at a character boundary")
  assert(panel:open(panel:row(3)))
  assert(infos[#infos][1]:find("Data breakpoint: " .. long .. "\nBreak on: read\nTarget: 4 bytes at 0x4", 1, true))
  fake:expect("restart")
  s:request("restart", {})
  fake:reply(#fake.log, {})
  fake:deliver()
  assert(not draw():find("write x", 1, true), "restart drops data breakpoints")
  H.eq({}, notes)

  keys:dispose()
  registry:dispose()
  panel:dispose()
  locals:dispose()
  watch:dispose()
  session:dispose()
  vim.ui.select = original_select
end)
