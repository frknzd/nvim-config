local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Source = H.load("rdbg.source")
  local Sync = H.load("rdbg.sync")
  local Layout = H.load("rdbg.layout")
  local Assembly = H.load("rdbg.disassembly")
  local Session = H.load("rdbg.session")
  vim.o.columns, vim.o.lines, vim.o.hidden = 200, 50, false
  vim.fn.mkdir(H.state, "p")
  local root = assert(vim.uv.fs_realpath(H.state))
  local file, other = root .. "/main.rs", root .. "/other/main.rs"
  vim.fn.mkdir(root .. "/other", "p")
  local lines = { "one", "two", "three", "four", "five", "six" }
  vim.fn.writefile(lines, file)
  vim.fn.writefile(lines, other)
  vim.cmd.edit(vim.fn.fnameescape(file))
  local origin, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  api.nvim_win_set_cursor(origin, { 5, 2 })
  lines[1] = "unsaved"
  api.nvim_buf_set_lines(buf, 0, 1, false, { lines[1] })
  local ns = api.nvim_create_namespace("test.foreign")
  api.nvim_buf_set_extmark(buf, ns, 1, 0, { virt_text = { { "value" } }, sign_text = "!" })
  local function unchanged()
    H.eq({ 5, 2 }, api.nvim_win_get_cursor(origin))
    H.eq(lines, api.nvim_buf_get_lines(buf, 0, -1, false))
    H.eq(1, #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}))
    assert(vim.bo[buf].modified and vim.bo[buf].modifiable)
  end

  local f, layout = H.fake(), Layout.new()
  local dap = f:session()
  dap.capabilities.supportsDisassembleRequest = true
  local source, asm, sync, session
  local function refresh()
    local ctx = session:context()
    for _, panel in ipairs({ source, asm }) do
      if panel.win ~= layout:win(panel.id) then
        panel:detach()
      end
    end
    for _, panel in ipairs({ source, asm }) do
      local win = layout:win(panel.id)
      if win then
        panel:attach(win)
        panel:render(ctx)
      end
    end
    sync:render(ctx)
  end
  session = Session.new({
    dap = f.dap,
    switchbuf = function(...)
      source:switchbuf(...)
    end,
  })
  local opts = { layout = layout, session = session, refresh = refresh }
  source, asm = Source.new(opts), Assembly.new(opts)
  opts.source, opts.assembly = source, asm
  sync = Sync.new(opts)
  f.dap.set_session(dap)
  local top =
    { id = 1, name = "top", source = { path = file }, line = 2, column = 2, instructionPointerReference = "0x12" }
  local caller = { id = 2, name = "caller", source = top.source, line = 4, instructionPointerReference = "0x14" }
  local function stop(frame)
    dap.current_frame, dap.stopped_thread_id = frame, 7
    dap.threads[7] = { stopped = true, frames = { frame, caller } }
    session:stop({ threadId = 7, reason = "step" })
  end
  local function reply()
    f:reply(#f.log, {
      instructions = {
        { address = "0x10", instruction = "nop" },
        { address = "0x11", instruction = "nop", location = top.source, line = 2 },
        { address = "0x12", instruction = "nop" },
        { address = "0x13", instruction = "nop", line = 4 },
        { address = "0x14", instruction = "nop" },
        { address = "0x15", instruction = "nop", location = { path = other }, line = 3 },
        { address = "0x16", instruction = "ret", location = top.source, line = 6 },
        { address = "0x17", instruction = "ret", line = 99 },
        { address = "0x18", instruction = "nop", line = 2 },
      },
    })
    f:deliver()
    H.wait(function()
      return asm.completed and asm.completed[1] == session:context().generation
    end)
  end
  local function moved(panel, row)
    api.nvim_set_current_win(panel.win)
    api.nvim_win_set_cursor(panel.win, { row, 0 })
    api.nvim_exec_autocmds("CursorMoved", {})
    H.eq(panel.win, api.nvim_get_current_win())
  end
  local function highlights(buffer)
    local rows = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buffer, sync.ns, 0, -1, { details = true })) do
      H.eq("RdbgSource", mark[4].line_hl_group)
      table.insert(rows, mark[2] + 1)
    end
    return rows
  end
  local function pos(panel)
    return api.nvim_win_get_cursor(panel.win)[1]
  end
  layout:show()
  layout:show_view("locals")
  local tool = api.nvim_get_current_win()
  stop(top)
  f:expect("disassemble")
  f.dap.defaults.fallback.switchbuf(buf, 2, 2)
  H.eq(tool, api.nvim_get_current_win())
  H.eq(buf, api.nvim_win_get_buf(source.win))
  H.eq({ 2, 1 }, api.nvim_win_get_cursor(source.win))
  H.eq({ source.win }, api.nvim__ns_get(source.ns).wins)
  moved(source, 4) -- before the adapter reply
  reply()
  H.eq(6, pos(asm))
  H.eq({ 6, 7 }, highlights(asm.buf), "pending source intent applied to whole group")
  moved(source, 2)
  H.eq(4, pos(asm), "PC wins over other matches")
  H.eq({ 3, 4, 15 }, highlights(asm.buf), "include noncontiguous instructions")
  H.eq({ 2 }, highlights(buf))
  H.eq(vim.fn.sort({ source.win, asm.win }), vim.fn.sort(api.nvim__ns_get(sync.ns).wins))
  moved(asm, 14) -- second header for main.rs:2
  H.eq({ 3, 4, 15 }, highlights(asm.buf))
  H.eq({ 2 }, highlights(buf))
  moved(asm, 9)
  H.eq({}, highlights(buf), "old source buffer cleared")
  H.eq({ 9 }, highlights(asm.buf))
  H.eq(other, api.nvim_buf_get_name(source.buf))
  H.eq(3, pos(source))
  H.eq(1, #api.nvim_buf_get_extmarks(source.buf, sync.ns, 0, -1, {}))
  moved(asm, 13)
  H.eq(other, api.nvim_buf_get_name(source.buf), "out-of-range line does not switch file")
  moved(asm, 1)
  H.eq({}, highlights(asm.buf))
  H.eq({}, highlights(source.buf))
  H.eq(3, pos(source), "unmapped instruction")
  moved(asm, 11)
  H.eq(buf, source.buf)
  moved(source, 4)
  H.eq(7, pos(asm), "nearest match")
  moved(source, 5)
  H.eq(7, pos(asm), "unmapped source line")
  H.eq({}, highlights(asm.buf))
  H.eq({}, highlights(buf))
  moved(asm, 3)
  local done
  vim.schedule(function()
    moved(source, 2)
    moved(asm, 3)
    done = true
  end)
  H.wait(function()
    return done
  end)
  H.eq(3, pos(asm), "late events do not bounce back to PC")
  api.nvim_set_current_win(origin)
  api.nvim_exec_autocmds("CursorMoved", {})
  H.eq(3, pos(asm))
  H.eq(2, pos(source))
  api.nvim_set_current_win(asm.win)
  H.eq(1, #f.log)
  unchanged()

  assert(session:select_frame(7, caller))
  f:expect("disassemble")
  refresh()
  reply()
  f.dap.defaults.fallback.switchbuf(buf, 2, 2) -- a late top-frame jump must not override inspection
  H.eq(4, pos(source))
  H.eq(7, pos(asm))
  H.eq(2, #api.nvim_buf_get_extmarks(buf, source.ns, 0, -1, {}))
  f:expect("disassemble")
  assert(sync:return_to_pc())
  reply()
  H.eq(2, pos(source))
  H.eq(4, pos(asm))
  moved(asm, 9)
  assert(sync:return_to_pc()) -- no selection event when already on top
  H.eq(buf, source.buf)
  H.eq(4, pos(asm))

  vim.o.columns, vim.o.lines = 80, 24
  layout:reflow()
  layout:show_view("source")
  refresh()
  local code = source.win
  moved(source, 6)
  layout:show_view("assembly")
  refresh()
  H.eq(code, asm.win)
  H.eq(11, pos(asm))
  moved(asm, 9)
  layout:show_view("source")
  refresh()
  H.eq(other, api.nvim_buf_get_name(source.buf))
  H.eq(3, pos(source))
  vim.o.columns, vim.o.lines = 200, 50
  layout:reflow()
  layout:move("source", "navigation")
  refresh()
  moved(asm, 4)
  H.eq(layout:win("source"), source.win)
  H.eq(buf, source.buf)
  H.eq(2, pos(source))

  stop({
    id = 3,
    name = "unknown",
    source = { path = root .. "/missing.rs" },
    line = 1,
    instructionPointerReference = "0x10",
  })
  f:expect("disassemble")
  refresh()
  reply()
  H.eq("nofile", vim.bo[source.buf].buftype)
  H.eq(1, pos(asm))
  stop({ id = 4, name = "no source", line = 0, instructionPointerReference = "0x10" })
  f:expect("disassemble")
  refresh()
  reply()
  H.eq("nofile", vim.bo[source.buf].buftype)
  moved(asm, 9)
  H.eq(other, api.nvim_buf_get_name(source.buf))
  layout:hide()
  refresh()
  stop(top)
  f.dap.defaults.fallback.switchbuf(buf, 2, 2)
  refresh()
  H.eq(origin, api.nvim_get_current_win())
  unchanged()
  layout:show()
  f:expect("disassemble")
  refresh()
  reply()
  H.eq(buf, source.buf)
  H.eq(2, pos(source))
  moved(source, 4)
  sync:dispose()
  H.eq({}, highlights(buf))
  H.eq({}, highlights(asm.buf))
  source:dispose()
  asm:dispose()
  layout:dispose()
  session:dispose()
  H.eq({}, api.nvim_buf_get_extmarks(buf, source.ns, 0, -1, {}))
  unchanged()
end)
