local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Sync = H.load("rdbg.sync")
  local api = vim.api
  local path = "/tmp/rdbg-sync/main.rs"

  -- Two real windows showing scratch buffers stand in for the Source and
  -- Assembly panels; every collaborator is a minimal fake.
  local function scratch(n)
    local buf = api.nvim_create_buf(false, true)
    local lines = {}
    for i = 1, n do
      lines[i] = "line " .. i
    end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    return buf
  end
  local sbuf, abuf = scratch(20), scratch(10)
  local swin = api.nvim_get_current_win()
  api.nvim_win_set_buf(swin, sbuf)
  vim.cmd("vsplit")
  local awin = api.nvim_get_current_win()
  api.nvim_win_set_buf(awin, abuf)

  local layout = { view = "source", wins = { source = swin, assembly = awin } }
  function layout:win(id)
    return self.wins[id]
  end
  function layout:active()
    return self.view
  end

  local ctx = { phase = "paused", frame = { id = 11 }, generation = 1 }
  local session = { pc_ok = true, returns = 0 }
  function session:context()
    return ctx
  end
  function session:return_to_pc()
    self.returns = self.returns + 1
    return self.pc_ok
  end

  local source = { id = "source", layout = layout, win = swin, buf = sbuf, path = path, generation = 1 }
  source.jumps, source.renders, source.jump_ok = {}, {}, true
  function source:row(line)
    if line > 0 and line <= api.nvim_buf_line_count(self.buf) then
      return { location = { path = self.path, line = line } }
    end
  end
  function source:jump(loc)
    table.insert(self.jumps, loc)
    if self.jump_ok then
      api.nvim_win_set_cursor(self.win, { loc.line, 0 })
    end
    return self.jump_ok
  end
  function source:render(c, centered)
    table.insert(self.renders, { c = c, centered = centered })
  end

  local function model(pc)
    local at8, at9 = { path = path, line = 8 }, { path = path, line = 9 }
    return {
      -- line 99 is out of range for the 20-line source buffer
      sources = { [path] = { [8] = { 2, 6 }, [9] = { 4 }, [99] = { 7 } } },
      rows = { [2] = { location = at8 }, [3] = {}, [4] = { location = at9 }, [6] = { location = at8 } },
      pc = pc,
    }
  end
  local asm = { id = "assembly", layout = layout, win = awin, buf = abuf, model = model(2), completed = { 1 } }
  asm.groups = 0
  function asm:row(line)
    return self.model.rows[line]
  end
  function asm:lines_for(p, line)
    local file = self.model.sources[p]
    return file and file[line] or {}
  end
  function asm:pc_line()
    return self.model.pc
  end
  function asm:line_groups(loc)
    self.groups = self.groups + 1
    return "RdbgTestRow", "RdbgTestNum" .. loc.line
  end

  local refreshes = 0
  local before = #api.nvim_get_autocmds({ event = "CursorMoved" })
  local sync = Sync.new({
    session = session,
    layout = layout,
    source = source,
    assembly = asm,
    refresh = function()
      refreshes = refreshes + 1
    end,
  })

  -- Sync.new wires collaborators and registers one CursorMoved autocmd.
  H.eq(session, sync.session, "session")
  H.eq(true, sync.layout == layout and sync.source == source and sync.assembly == asm, "panels")
  H.eq(before + 1, #api.nvim_get_autocmds({ event = "CursorMoved" }), "autocmd")
  H.eq(api.nvim_create_namespace("rdbg.browse"), sync.ns, "ns")
  H.eq({}, sync.last, "last")

  local function marks(buf)
    local rows = {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(buf, sync.ns, 0, -1, { details = true })) do
      H.eq("RdbgSource", m[4].line_hl_group, "sync group")
      table.insert(rows, m[2] + 1)
    end
    table.sort(rows)
    return rows
  end
  local function swatches()
    local out = {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(sbuf, sync.swatch_ns, 0, -1, { details = true })) do
      out[m[2] + 1] = m[4].number_hl_group
    end
    return out
  end
  local function cursor(win)
    return api.nvim_win_get_cursor(win)[1]
  end
  local function move(view, line)
    layout.view = view
    api.nvim_win_set_cursor(view == "source" and swin or awin, { line, 0 })
    sync:moved()
  end

  -- Not paused: no epoch, nothing followed; swatches still tint visible lines.
  ctx = { phase = "running", generation = 1 }
  sync:render(ctx)
  H.eq(nil, sync.epoch, "no epoch while running")
  H.eq({}, marks(sbuf), "no source marks")
  H.eq({ [8] = "RdbgTestNum8", [9] = "RdbgTestNum9" }, swatches(), "swatches skip out-of-range line 99")
  local groups = asm.groups
  sync:render(ctx)
  H.eq(groups, asm.groups, "swatches cached for same window/buffer/model")
  -- moved() without an epoch is ignored.
  move("source", 8)
  H.eq(nil, sync.intent, "moved ignored without epoch")

  -- Paused: the first render records both cursor rows.
  ctx = { phase = "paused", frame = { id = 11 }, generation = 1 }
  api.nvim_win_set_cursor(swin, { 1, 0 })
  api.nvim_win_set_cursor(awin, { 1, 0 })
  sync:render(ctx)
  H.eq(1, sync.epoch, "epoch")
  H.eq({ source = 1, assembly = 1 }, sync.last, "last rows")

  -- Source -> Assembly: follow the PC row when it maps to the line.
  move("source", 8)
  H.eq({ from = "source", loc = { path = path, line = 8 } }, sync.intent, "source intent")
  H.eq(2, cursor(awin), "assembly follows PC row")
  H.eq({ 8 }, marks(sbuf), "source line marked")
  H.eq({ 2, 6 }, marks(abuf), "every matching instruction marked")
  H.eq({ source = 8, assembly = 2 }, sync.last, "last after follow")
  H.eq(false, sync.busy, "not busy")

  -- Same position again is not a new intent.
  local intent = sync.intent
  sync:moved()
  H.eq(true, intent == sync.intent, "same line ignored")

  -- Without the PC among the matches, follow the nearest row.
  asm.model = model(nil)
  sync:render(ctx) -- paging: new model, cursor kept, highlights refreshed
  H.eq(2, cursor(awin), "paging keeps assembly cursor")
  H.eq({ 2, 6 }, marks(abuf), "paging re-highlights")
  api.nvim_win_set_cursor(awin, { 5, 0 })
  sync.last.assembly = 5
  move("source", 9)
  H.eq(4, cursor(awin), "single row followed")
  api.nvim_win_set_cursor(awin, { 5, 0 })
  move("source", 8)
  H.eq(6, cursor(awin), "nearest of 2/6 from 5")
  H.eq({ 8 }, marks(sbuf), "source line 8 marked")

  -- A source line without instructions: assembly untouched, marks cleared.
  move("source", 3)
  H.eq({ from = "source", loc = { path = path, line = 3 } }, sync.intent, "unmapped intent")
  H.eq(6, cursor(awin), "assembly stays put")
  H.eq({}, marks(sbuf), "unmapped: no source mark")
  H.eq({}, marks(abuf), "unmapped: no assembly marks")

  -- Assembly -> Source: jump the source window and mark the line.
  move("assembly", 4)
  H.eq({ path = path, line = 9 }, source.jumps[#source.jumps], "source jump")
  H.eq(9, cursor(swin), "source cursor followed")
  H.eq({ 9 }, marks(sbuf), "jumped line marked")
  H.eq({ 4 }, marks(abuf), "assembly row marked")
  H.eq(4, cursor(awin), "assembly cursor not moved by own intent")

  -- A failed jump (e.g. unreadable file) leaves the source unmarked.
  source.jump_ok = false
  move("assembly", 2)
  H.eq({ path = path, line = 8 }, source.jumps[#source.jumps], "jump attempted")
  H.eq(9, cursor(swin), "source untouched")
  H.eq({}, marks(sbuf), "no mark after failed jump")
  H.eq({ 2, 6 }, marks(abuf), "assembly still marked")
  source.jump_ok = true

  -- A row without a location clears the intent and the marks.
  move("assembly", 3)
  H.eq(nil, sync.intent, "locationless row")
  H.eq({}, marks(abuf), "cleared")

  -- moved() guards: each leaves the intent untouched.
  move("source", 8)
  intent = sync.intent
  local function guarded(label, setup, teardown)
    setup()
    local before_last = vim.deepcopy(sync.last)
    sync:moved()
    H.eq(true, sync.intent == intent, label)
    teardown()
    sync.last = before_last
  end
  guarded("busy", function()
    sync.busy = true
    api.nvim_win_set_cursor(swin, { 9, 0 })
  end, function()
    sync.busy = false
  end)
  guarded("other view", function()
    layout.view = "stack"
  end, function()
    layout.view = "source"
  end)
  guarded("layout not settled", function()
    function layout:settled()
      return false
    end
    layout.view = "source"
    api.nvim_win_set_cursor(swin, { 9, 0 })
  end, function()
    layout.settled = nil
  end)
  guarded("panel window not in layout", function()
    layout.wins.source = nil
  end, function()
    layout.wins.source = swin
  end)
  guarded("panel window shows another buffer", function()
    source.buf = abuf
  end, function()
    source.buf = sbuf
  end)
  guarded("generation moved on", function()
    ctx = { phase = "paused", frame = { id = 11 }, generation = 2 }
  end, function()
    ctx = { phase = "paused", frame = { id = 11 }, generation = 1 }
  end)
  guarded("no longer paused", function()
    ctx = { phase = "running", generation = 1 }
  end, function()
    ctx = { phase = "paused", frame = { id = 11 }, generation = 1 }
  end)
  api.nvim_win_set_cursor(swin, { 8, 0 })
  sync.last.source = 8

  -- Assembly not ready for this epoch (disassemble pending): the intent is
  -- kept and applied once the reply completes.
  ctx = { phase = "paused", frame = { id = 11 }, generation = 2 }
  source.generation, asm.completed = 2, { 1 }
  sync:render(ctx)
  H.eq(nil, sync.intent, "epoch change drops intent")
  H.eq({}, marks(sbuf), "epoch change clears marks")
  asm.model = model(4)
  api.nvim_win_set_cursor(awin, { 1, 0 })
  move("source", 9)
  H.eq({ from = "source", loc = { path = path, line = 9 } }, sync.intent, "intent while pending")
  H.eq(1, cursor(awin), "not followed while pending")
  H.eq({}, marks(sbuf), "no marks while pending")
  asm.completed = { 2 }
  sync:render(ctx)
  H.eq(4, cursor(awin), "followed once ready")
  H.eq({ 9 }, marks(sbuf), "source marked once ready")
  H.eq({ 4 }, marks(abuf), "assembly marked once ready")

  -- Stale Source panel (rendered for an older generation): only assembly.
  source.generation = 1
  sync:render(ctx)
  H.eq({}, marks(sbuf), "stale source not marked")
  H.eq({ 4 }, marks(abuf), "assembly still marked")
  source.generation = 2

  -- The source buffer shrank: its row vanishes, assembly still follows.
  sync:render(ctx)
  H.eq({ 9 }, marks(sbuf), "restored")
  api.nvim_buf_set_lines(sbuf, 5, -1, false, {})
  sync.source_win = nil -- force a reconcile with the same intent
  sync:render(ctx)
  H.eq({}, marks(sbuf), "shrunk source not marked")
  H.eq({ 4 }, marks(abuf), "assembly marked")
  asm.model = model(4)
  sync:render(ctx)
  H.eq({}, swatches(), "swatches skip lines past the shrunk buffer")
  api.nvim_buf_set_lines(sbuf, 0, -1, false, vim.split(("x\n"):rep(19) .. "x", "\n"))

  sync:render(ctx)
  H.eq({ [8] = "RdbgTestNum8", [9] = "RdbgTestNum9" }, swatches(), "restored lines regain swatches with the same model")

  -- Marked buffers that were wiped do not break clearing.
  local gone = scratch(3)
  sync.marked[gone] = true
  api.nvim_buf_delete(gone, { force = true })
  sync.source_win = nil
  sync:render(ctx)
  H.eq(nil, sync.marked[gone], "wiped buffer dropped")

  -- return_to_pc: no stopped frame.
  session.pc_ok = false
  H.eq({ false, "No stopped frame" }, { sync:return_to_pc() }, "no frame")
  H.eq(0, refreshes, "no refresh")
  session.pc_ok = true

  -- return_to_pc: centers both panels on the PC, assembly once it is ready.
  ctx = { phase = "paused", frame = { id = 11 }, generation = 3 }
  source.generation, asm.completed = 3, { 2 }
  H.eq({ true }, { sync:return_to_pc() }, "returned")
  H.eq(1, refreshes, "refresh requested")
  H.eq(nil, sync.intent, "intent dropped")
  H.eq(3, sync.reset, "reset epoch")
  local renders = #source.renders
  sync:render(ctx)
  H.eq(renders + 1, #source.renders, "source re-rendered")
  H.eq(true, source.renders[#source.renders].centered, "source centered")
  H.eq(3, sync.reset, "reset kept until assembly centered")
  H.eq(true, sync.center_asm, "assembly pending")
  api.nvim_win_set_cursor(awin, { 1, 0 })
  asm.completed = { 3 }
  sync:render(ctx)
  H.eq(4, cursor(awin), "assembly centered on PC")
  H.eq(nil, sync.reset, "reset done")
  H.eq(renders + 1, #source.renders, "source centered once")

  -- A browsing move cancels a pending reset.
  sync:return_to_pc()
  H.eq(2, refreshes, "second refresh")
  H.eq(3, sync.reset, "reset pending")
  move("source", sync.last.source == 7 and 8 or 7)
  H.eq(nil, sync.reset, "move cancels reset")
  H.eq("source", sync.intent.from, "move wins over reset")

  -- Swatches: a missing path in the model clears them; losing the source
  -- window clears them too.
  sync:render(ctx)
  H.eq({ [8] = "RdbgTestNum8", [9] = "RdbgTestNum9" }, swatches(), "swatches")
  asm.model = { sources = {}, rows = {}, pc = nil }
  sync:render(ctx)
  H.eq({}, swatches(), "no mapping for path")
  asm.model = model(4)
  sync:render(ctx)
  H.eq(2, vim.tbl_count(swatches()), "swatches back")
  layout.wins.source = nil
  sync:render(ctx)
  H.eq({}, swatches(), "swatches cleared without source window")
  layout.wins.source = swin
  sync:render(ctx)
  move("source", 8)
  H.eq({ 8 }, marks(sbuf), "marked before dispose")
  H.eq(2, vim.tbl_count(swatches()), "swatches before dispose")

  -- dispose: clears marks and swatches, removes the autocmd, idempotent.
  sync:dispose()
  H.eq({}, marks(sbuf), "dispose clears source marks")
  H.eq({}, marks(abuf), "dispose clears assembly marks")
  H.eq({}, swatches(), "dispose clears swatches")
  H.eq(before, #api.nvim_get_autocmds({ event = "CursorMoved" }), "autocmd removed")
  sync:dispose()
  sync:render(ctx)
  H.eq({}, marks(abuf), "render after dispose is a no-op")
  H.eq({ false, "No stopped frame" }, { sync:return_to_pc() }, "disposed return_to_pc")
  H.eq(2, refreshes, "no refresh after dispose")
end)
