-- Direct coverage for lua/rdbg/disassembly.lua branches asm.lua does not reach.
local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local asm = H.load("rdbg.disassembly")
  local fake = H.fake()
  local dap = fake:session()
  local cancelled, refreshes = 0, 0
  local session = {}
  function session:request(_, command, args, cb)
    dap:request(command, args, cb) -- deliberately deliver even if cancelled
    return function()
      cancelled = cancelled + 1
    end
  end
  local origin = api.nvim_get_current_win()
  vim.cmd("vsplit")
  local win = api.nvim_get_current_win()
  api.nvim_set_current_win(origin)
  local owner = win
  local panel = asm.new({
    layout = {
      win = function()
        return owner
      end,
    },
    session = session,
    refresh = function()
      refreshes = refreshes + 1
    end,
  })

  -- Sources: one only on disk (never opened), one over the 2 MiB read limit.
  vim.fn.mkdir(H.state, "p")
  local root = assert(vim.uv.fs_realpath(H.state))
  local disk = root .. "/disk.c"
  local big = root .. "/big.c"
  local content = {}
  for i = 1, 120 do
    content[i] = "// " .. i
  end
  content[3] = "\tint c = a + b;\t"
  content[100] = "return c;"
  vim.fn.writefile(content, disk)
  vim.fn.writefile({ string.rep("x", 2 * 1024 * 1024 + 1) }, big)
  H.eq(-1, vim.fn.bufnr(disk), "disk source is not loaded")

  local buf
  local function lines()
    return api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  local function marks()
    return api.nvim_buf_get_extmarks(buf, panel.ns, 0, -1, { details = true })
  end
  local function rows()
    local result, headers = {}, {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(buf, panel.row_ns, 0, -1, { details = true })) do
      if m[4].virt_lines then
        table.insert(headers, { m[2] + 1, m[4].virt_lines[1][1][1] })
      else
        result[m[2] + 1] = m[4]
      end
    end
    return result, headers
  end
  local function markers()
    local result = {}
    for _, m in ipairs(marks()) do
      if m[4].virt_text and m[4].virt_text[1][2] ~= "RdbgError" then
        table.insert(result, { m[2] + 1, m[4].line_hl_group, m[4].virt_text[1][1] })
      end
    end
    return result
  end
  local function notices()
    local result = {}
    for _, m in ipairs(marks()) do
      if m[4].virt_text and m[4].virt_text[1][2] == "RdbgError" then
        table.insert(result, { m[2] + 1, m[4].virt_text[1][1] })
      end
    end
    return result
  end
  local generation = 0
  local function context(pc, stopped, overrides)
    generation = generation + 1
    return vim.tbl_extend("force", {
      generation = generation,
      session_id = 1,
      phase = "paused",
      root = root,
      capabilities = { supportsDisassembleRequest = true },
      frame = { instructionPointerReference = pc },
      stopped_frame = stopped and { instructionPointerReference = stopped } or nil,
    }, overrides or {})
  end
  local function request(ctx)
    fake:expect("disassemble", {
      memoryReference = ctx.frame.instructionPointerReference,
      instructionOffset = -32,
      instructionCount = 64,
      resolveSymbols = true,
    })
    panel:render(ctx)
    return #fake.log
  end
  local function page(ctx, before, edge)
    fake:expect("disassemble", {
      memoryReference = edge,
      instructionOffset = before and -64 or 1,
      instructionCount = before and 65 or 64,
      resolveSymbols = true,
    })
    assert(panel:page(ctx, before and -1 or 1))
    return #fake.log
  end
  local function reply(n, body, err)
    fake:reply(n, body, err)
    fake:deliver()
  end
  local function refuses(ctx, reason)
    H.eq({ false, reason }, { panel:page(ctx, 1) }, "page: " .. reason)
    H.eq({ nil, reason }, { panel:source_run(ctx, 1, 1) }, "source_run: " .. reason)
  end

  -- can_page guards before anything is loaded (nothing is requested).
  panel:attach(win)
  buf = api.nvim_win_get_buf(win)
  H.eq(false, vim.wo[win].number)
  H.eq(false, vim.wo[win].relativenumber)
  refuses(context("0x20", nil, { phase = "running" }), "Pause before loading instructions")
  refuses(context("0x20", nil, { frame = false }), "Pause before loading instructions")
  refuses(context("0x20"), "No current disassembly")

  -- Not the layout's assembly window: render must not request.
  owner = origin
  panel:render(context("0x20", "0x24"))
  owner = win

  -- Initial fetch: address keys, decode filtering, sparse sources, disk reads.
  local ctx = context("0x20", "0x24")
  local first = request(ctx)
  refuses(ctx, "Disassembly request pending")
  panel:render(ctx) -- same epoch while pending: no second request
  reply(first, {
    instructions = {
      { address = "10", instruction = "nop", symbol = "f" }, -- unprefixed hex
      { address = "0x0000000000000014", instruction = " mov\tx0,\rx1 ", instructionBytes = "aa\tbb", symbol = "f" },
      { address = "0x14", instruction = "dup" }, -- same key within one reply
      42, -- malformed entry
      { address = "0x18", instruction = "<invalid>" },
      { address = "0x20", instruction = "a", location = { path = "disk.c" }, line = 3, symbol = "f" },
      { address = "0x24", instruction = "b", symbol = "f" }, -- inherits disk.c:3
      { address = "0x28", instruction = "   " }, -- blank op resets inherited source
      { address = "0x2c", instruction = "c", line = 4 },
      { address = "0x30", instruction = "d", location = { path = "disk.c" }, line = 100, symbol = "g" },
      { address = "0x34", instruction = "e", location = { path = big }, line = 1 },
      { address = "0x38", instruction = "f", location = { path = "disk.c" }, line = 0 },
    },
  })
  H.eq({
    " 10:\t\tnop",
    " 0x0000000000000014:\taa bb\tmov x0, x1",
    ";  <unavailable>",
    "; 0x18 <unavailable>",
    "; disk.c:3  int c = a + b;",
    " 0x20:\t\ta",
    " 0x24:\t\tb",
    "; 0x28 <unavailable>",
    " 0x2c:\t\tc",
    "; disk.c:100  return c;",
    " 0x30:\t\td",
    "; big.c:1  <source unavailable>",
    " 0x34:\t\te",
    " 0x38:\t\tf",
  }, lines())
  H.eq(1, refreshes)
  H.eq(1, panel:line_for_address("0x10"))
  H.eq(1, panel:line_for_address("0X0010"))
  H.eq(2, panel:line_for_address("0x14"))
  H.eq(2, panel:line_for_address("14"))
  H.eq(nil, panel:line_for_address("0x18"), "unavailable rows have no address")
  H.eq(nil, panel:line_for_address(""))
  H.eq(nil, panel:line_for_address(nil))
  H.eq(nil, panel:line_for_address(0x10), "numbers are never addresses")
  H.eq("invalid", panel:row(3).data.kind)
  H.eq("invalid", panel:row(4).data.kind)
  H.eq("source", panel:row(5).data.kind)
  H.eq({ path = disk, line = 3 }, panel:row(7).location)
  H.eq(nil, panel:row(9).location, "no inheritance across an unavailable row")
  H.eq(nil, panel:row(14).location, "line 0 has no source")
  H.eq({ 6, 7 }, panel:lines_for(disk, 3))
  H.eq({ 11 }, panel:lines_for(disk, 100))
  H.eq({ 13 }, panel:lines_for(big, 1))
  H.eq({}, panel:lines_for(disk, 4))
  -- PC and selection markers, gutter padding with mixed label widths.
  H.eq(7, panel:pc_line())
  H.eq(6, panel:selected_line())
  H.eq({ 6, 0 }, api.nvim_win_get_cursor(win))
  H.eq({ { 6, "RdbgSelected", "^" }, { 7, "RdbgPC", "->" } }, markers())
  local row, headers = rows()
  H.eq({ { 1, "f:" }, { 5, "f:" }, { 10, "g:" } }, headers, "unknown instructions break a symbol run")
  H.eq({ "   ", "L3" }, { row[6].virt_text[1][1], row[6].virt_text[2][1] }, "selected marker width")
  H.eq({ "  ", "L3" }, { row[7].virt_text[1][1], row[7].virt_text[2][1] }, "PC marker width")
  H.eq({ "  ", "L100" }, { row[11].virt_text[1][1], row[11].virt_text[2][1] })
  H.eq({ "    ", "L1" }, { row[13].virt_text[1][1], row[13].virt_text[2][1] })
  H.eq(nil, row[9])
  H.eq({ row[6].hl_group, row[6].number_hl_group }, { panel:line_groups(panel:row(6).location) })
  H.eq(row[6].hl_group, row[5].hl_group)

  -- Paging errors: string errors, rejected backwards pages, one reused notice.
  reply(page(ctx, false, "0x38"), nil, "timeout")
  H.eq({ { 14, "timeout" } }, notices())
  H.eq(2, refreshes)
  reply(page(ctx, true, "10"), { instructions = { { address = "0x50", instruction = "z" } } })
  H.eq({ { 1, "No more instructions" } }, notices(), "notice moves, never duplicates")
  reply(page(ctx, true, "10"), {
    instructions = { { address = "0x10", instruction = "nop" }, { address = "bogus", presentationHint = "invalid" } },
  })
  H.eq({ { 1, "No more instructions" } }, notices(), "only the overlap returned")
  H.eq(14, #lines())

  -- Forward page: unavailable padding trimmed at the join, holes kept, opaque refs accepted.
  reply(page(ctx, false, "0x38"), {
    instructions = {
      { address = "0x38", instruction = "f" },
      { address = "0x3c", instruction = "<invalid>" },
      { address = "0x40", instruction = "g" },
      { address = "0x44", presentationHint = "invalid" },
      { address = "lib+0x48", instruction = "h", location = { path = "disk.c" }, line = 100 },
      { address = "0x4c", instruction = "<invalid>" },
    },
  })
  H.eq({}, notices(), "redisplay clears the notice")
  H.eq({ " 0x40:\t\tg", "; 0x44 <unavailable>", "; disk.c:100  return c;", " lib+0x48:\t\th" }, {
    unpack(lines(), 15),
  })
  H.eq(18, panel:line_for_address("lib+0x48"))
  H.eq({ 11, 18 }, panel:lines_for(disk, 100))
  H.eq(7, panel:pc_line(), "PC kept across pages")

  -- Backward page while the cursor rests on a source header: stay on that header.
  api.nvim_win_set_cursor(win, { 5, 0 })
  reply(page(ctx, true, "10"), {
    instructions = {
      { address = "0xc", instruction = "x", location = { path = "disk.c" }, line = 3 },
      { address = "0x10", instruction = "nop" },
    },
  })
  H.eq({ "; disk.c:3  int c = a + b;", " 0xc:\t\tx", " 10:\t\tnop" }, { unpack(lines(), 1, 3) })
  H.eq({ 7, 0 }, api.nvim_win_get_cursor(win))
  H.eq("source", panel:row(7).data.kind)
  H.eq(9, panel:pc_line())
  H.eq(8, panel:selected_line())
  H.eq({ 2, 8, 9 }, panel:lines_for(disk, 3))
  local before = #fake.log
  H.eq({ 13 }, { panel:source_run(ctx, 7, 1) }, "forwards from a header")
  H.eq({ 2 }, { panel:source_run(ctx, 7, -1) }, "backwards from a header")
  H.eq({ 2 }, { panel:source_run(ctx, 8, -1) }, "backwards from an instruction passes its own header")
  H.eq(before, #fake.log, "source runs never request")

  -- Replies after losing the window (still pending) are dropped silently.
  local orphan = page(ctx, false, "lib+0x48")
  owner = origin
  local snapshot = lines()
  reply(orphan, { instructions = { { address = "0x50", instruction = "z" } } })
  H.eq(snapshot, lines())
  H.eq(nil, panel.paging)
  owner = win
  local refreshed = refreshes
  local orphaned = request(context("0x20", "0x24"))
  owner = origin
  reply(orphaned, { instructions = { { address = "0x20", instruction = "a" } } })
  H.eq(snapshot, lines())
  H.eq(refreshed, refreshes)
  owner = win

  -- New adapter session: reset immediately and cancel the in-flight request.
  local cancels = cancelled
  local stale = request(context("0x20", "0x24"))
  ctx = context("0x80", nil, { session_id = 2 })
  local fresh = request(ctx)
  H.eq(cancels + 1, cancelled)
  H.eq({ "; Waiting for a paused frame" }, lines())
  H.eq(nil, panel:row(1))
  reply(stale, { instructions = { { address = "0x20", instruction = "a" } } })
  H.eq({ "; Waiting for a paused frame" }, lines())
  reply(fresh, nil, "boom")
  H.eq({ "; Disassembly failed: boom (retry on next stop)" }, lines())
  refuses(ctx, "No current disassembly")
  -- Without a stopped frame only the selection is marked.
  ctx = context("0x80", nil, { session_id = 2, root = false })
  reply(request(ctx), {
    instructions = {
      { address = "0x7c", instruction = "nop", location = { path = "disk.c" }, line = 3 },
      { address = "0x80", instruction = "ret", location = { path = disk }, line = 3 },
    },
  })
  H.eq(nil, panel:row(1).location, "relative path without a root")
  H.eq({ path = disk, line = 3 }, panel:row(3).location)
  H.eq(nil, panel:pc_line())
  H.eq(3, panel:selected_line())
  H.eq({ { 3, "RdbgSelected", "^" } }, markers())
  -- Only-unavailable reply: rows render but paging has nothing to anchor on.
  ctx = context("0x90", "0x90", { session_id = 2 })
  reply(request(ctx), { instructions = { { address = "0x90", instruction = "<unknown>" } } })
  H.eq({ "; 0x90 <unavailable>" }, lines())
  refuses(ctx, "No current disassembly")
  -- Idle snapshot without a session id also resets.
  panel:render({ phase = "idle" })
  H.eq({ "; Waiting for a paused frame" }, lines())
  H.eq(nil, panel.run)

  -- attach: same window is a no-op; a wiped buffer is recreated empty.
  panel:attach(win)
  H.eq(buf, api.nvim_win_get_buf(win))
  api.nvim_win_set_buf(win, api.nvim_create_buf(false, true))
  api.nvim_buf_delete(buf, { force = true })
  panel:attach(win)
  local recreated = api.nvim_win_get_buf(win)
  assert(recreated ~= buf)
  buf = recreated
  H.eq("dap-disassembly", vim.bo[buf].filetype)
  H.eq(false, vim.bo[buf].modifiable)
  H.eq(nil, panel:row(1))
  ctx = context("0x20", "0x20")
  reply(request(ctx), { instructions = { { address = "0x20", instruction = "a" } } })
  H.eq({ " 0x20:\t\ta" }, lines())

  -- dispose: cancels paging, deletes the buffer, and refuses later attaches.
  cancels = cancelled
  local disposed = page(ctx, false, "0x20")
  panel:dispose()
  H.eq(cancels + 1, cancelled)
  assert(not api.nvim_buf_is_valid(buf))
  reply(disposed, { instructions = { { address = "0x24", instruction = "b" } } })
  local shown = api.nvim_win_get_buf(origin)
  panel:attach(origin)
  H.eq(nil, panel.win)
  H.eq(shown, api.nvim_win_get_buf(origin), "disposed panels never attach")
  print("rdbg disassembly: ok")
end)
