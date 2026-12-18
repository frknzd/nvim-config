local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local asm = H.load("rdbg.disassembly")
  -- Exercise the real FileType warm-up and K lookup against an isolated cache.
  vim.env.XDG_CACHE_HOME = H.state
  local cache = vim.fs.joinpath(vim.fn.stdpath("cache"), "asmdoc")
  assert(vim.startswith(cache, H.state .. "/"))
  vim.fn.mkdir(cache, "p")
  vim.fn.writefile({ '{"ADDS":{"tooltip":"Add, setting flags"}}' }, cache .. "/aarch64.json")
  vim.system = function()
    error("unexpected external command")
  end
  local docs = H.load("asmdoc")
  local fake = H.fake()
  local dap = fake:session()
  local cancelled, refreshes, loads = 0, 0, 0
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
  local panel = asm.new({
    id = "assembly",
    layout = {
      win = function()
        return win
      end,
    },
    session = session,
    refresh = function()
      refreshes = refreshes + 1
    end,
  })
  vim.g.asmdoc_arch = "aarch64"
  local load = docs.load
  docs.load = function(...)
    loads = loads + 1
    return load(...)
  end
  local preview
  vim.lsp.util.open_floating_preview = function(lines)
    preview = lines
  end
  vim.notify = function() end
  docs.setup()
  vim.wo[win].list = true
  vim.wo[origin].list = true
  panel:attach(win)
  H.eq(false, vim.wo[win].list, "assembly tabs are separators, not listchars")
  H.eq(true, vim.wo[origin].list, "source whitespace display unchanged")
  local buf = api.nvim_win_get_buf(win)
  H.eq("dap-disassembly", vim.bo[buf].filetype)
  local function lines()
    return api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  local function marks()
    return api.nvim_buf_get_extmarks(buf, panel.ns, 0, -1, { details = true })
  end
  local root = assert(vim.uv.fs_realpath(H.state))
  local file = root .. "/main.rs"
  local src = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(src, file)
  api.nvim_buf_set_lines(
    src,
    0,
    -1,
    false,
    vim.list_extend(vim.split(string.rep("\n", 56), "\n"), { "\tadds\tfoo", "return" })
  )
  local pc = "0X00010000aaac"
  local frame = { name = "mix", instructionPointerReference = pc }
  local ctx = {
    generation = 1,
    session_id = 1,
    phase = "paused",
    root = root,
    capabilities = { supportsDisassembleRequest = true },
    frame = frame,
    stopped_frame = frame,
  }
  local function request()
    ctx.generation = ctx.generation + 1
    fake:expect("disassemble", {
      memoryReference = ctx.frame.instructionPointerReference,
      instructionOffset = -32,
      instructionCount = 64,
      resolveSymbols = true,
    })
    panel:render(vim.deepcopy(ctx))
    panel:render(vim.deepcopy(ctx))
    return #fake.log
  end
  local function reply(n, body, err)
    fake:reply(n, body, err)
    fake:deliver()
  end
  local body = {
    instructions = {
      { address = "0x10000AAA8", instruction = "nop", line = 58 },
      {
        address = "0x10000AAAC",
        instruction = "adds\tw8, w0, w1",
        instructionBytes = "08 00 01 2b                  ", -- CodeLLDB pads the bytes column
        symbol = "mix",
        location = { path = "./main.rs" },
        line = 58,
      },
      { address = "0x10000AAB0", instruction = "ret", symbol = "mix" },
      { address = "0x10000AAB4", instruction = "nop", line = 59, symbol = "mix" },
      { address = "0x10000AAB8", instruction = "ret", line = 58, symbol = "helper" },
      { address = "0x10000AABC", instruction = "nop", location = { path = "other.rs" }, line = 58 },
      { address = "0x10000AAC0", instruction = "nop", location = { sourceReference = 42 }, line = 58 },
      { address = "0x10000AAC4", instruction = "nop", symbol = "helper" },
      { address = "0x10000AAC8", instruction = "invalid", presentationHint = "invalid" },
    },
  }
  reply(request(), body)
  H.eq(origin, api.nvim_get_current_win())
  H.eq(3, panel:pc_line())
  H.eq(3, panel:selected_line())
  H.eq(nil, panel:row(1).location)
  H.eq("; main.rs:58  adds foo", lines()[2])
  H.eq(" 0x10000AAAC:\t08 00 01 2b\tadds w8, w0, w1", lines()[3])
  H.eq("0x10000AAAC", panel:row(3).address)
  H.eq("mix", panel:row(3).data.symbol)
  H.eq({ path = file, line = 58 }, panel:row(4).location)
  H.eq({ 3, 4, 8 }, panel:lines_for(file, 58))
  H.eq({ 6 }, panel:lines_for(file, 59))
  H.eq({ 10 }, panel:lines_for(root .. "/other.rs", 58))
  assert(lines()[9]:match("source unavailable"))
  H.eq(nil, panel:row(11).location)
  H.eq(nil, panel:row(12).location)
  H.eq(nil, panel:row(13).address)
  H.eq("ret", docs.mnemonic(lines()[4], "dap-disassembly"))
  H.eq("adds", docs.mnemonic("  1000008f8: \tadds w8, w0, w1", "asm"))
  api.nvim_win_call(win, function()
    local hover = vim.fn.maparg("K", "n", false, true).callback
    hover()
    H.eq("Add, setting flags", preview[3])
    api.nvim_win_set_cursor(win, { 2, 0 })
    preview = nil
    hover()
    H.eq(nil, preview)
  end)
  panel:render(ctx)
  H.eq(2, api.nvim_win_get_cursor(win)[1])
  H.eq(2, marks()[2][2]) -- zero-based PC independent of cursor
  H.eq("RdbgPC", marks()[2][4].line_hl_group)
  -- splitasm-style source-row colors: same source line -> same group, with a number tone.
  local rows, headers = {}, {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, panel.row_ns, 0, -1, { details = true })) do
    if m[4].virt_lines then
      assert(m[4].virt_lines_above)
      table.insert(headers, { m[2] + 1, m[4].virt_lines[1][1][1] })
    else
      rows[m[2] + 1] = m[4]
    end
  end
  H.eq({ { 2, "mix:" }, { 7, "helper:" }, { 12, "helper:" } }, headers, "symbols precede source headers")
  H.eq(12, panel:line_for_address("0x10000AAC4"))
  assert(rows[4] and rows[4].hl_group:match("^RdbgAsmRow%d%a+$"), "instruction row colored")
  H.eq(rows[4].hl_group, rows[3].hl_group, "source header shares its instructions' tone")
  H.eq(rows[4].hl_group .. "Number", rows[4].number_hl_group)
  H.eq(nil, rows[2].virt_text, "no duplicate label on source header")
  H.eq("inline", rows[4].virt_text_pos)
  H.eq({ { "  " }, { "L58", rows[4].number_hl_group } }, rows[4].virt_text)
  H.eq("L59", rows[6].virt_text[2][1])
  H.eq(rows[4].virt_text, rows[8].virt_text)
  H.eq(rows[4].hl_group, rows[8].hl_group, "same source line, same tone")
  assert(api.nvim_get_hl(0, { name = rows[4].hl_group }).fg, "row group defined")
  H.eq(nil, rows[11], "rows without a location stay plain")
  panel:detach()
  panel:attach(win)
  panel:render(ctx)
  H.eq(2, api.nvim_win_get_cursor(win)[1])
  H.eq(1, refreshes)
  H.eq(2, loads) -- one FileType warm-up, one K

  ctx.frame = { instructionPointerReference = "0xfffffffffffffff1" }
  ctx.stopped_frame = { instructionPointerReference = "0xfffffffffffffff0" }
  reply(request(), {
    instructions = {
      { address = "0xFFFFFFFFFFFFFFF0", instruction = "nop" },
      { address = "0xFFFFFFFFFFFFFFF1", instruction = "ret" },
    },
  })
  H.eq({}, api.nvim_buf_get_extmarks(buf, panel.row_ns, 0, -1, {}), "no stale symbol headers")
  H.eq(1, panel:pc_line())
  H.eq(2, panel:selected_line())
  H.eq("RdbgSelected", marks()[2][4].line_hl_group)
  H.eq(nil, panel:row(1).location)
  ctx.phase = "running"
  panel:render(ctx)
  H.eq(2, #lines())
  ctx.phase = "exited"
  panel:render(ctx)
  H.eq(2, #lines())
  ctx.phase = "paused"
  local obsolete = request()
  reply(request(), nil, { message = "bad memory" })
  reply(obsolete, body)
  H.eq(1, cancelled)
  assert(lines()[1]:find("bad memory"))
  H.eq({}, marks())
  H.eq(nil, panel:pc_line())
  H.eq(nil, panel:row(1))
  H.eq({}, panel:lines_for(file, 58))
  panel:render(ctx)
  reply(request(), { instructions = {} })
  assert(lines()[1]:find("No instructions"))
  ctx.capabilities = {}
  panel:render(ctx)
  assert(lines()[1]:find("does not support"))
  ctx.capabilities.supportsDisassembleRequest = true
  ctx.frame = {}
  panel:render(ctx)
  assert(lines()[1]:find("No instruction pointer"))
  ctx.frame = frame
  local late = request()
  panel:detach()
  reply(late, body)
  H.eq(2, cancelled)
  H.eq(nil, panel:row(1))

  -- Exercise the tool-local keys and registry against the actual Assembly panel.
  panel:attach(win)
  ctx.stopped_frame = { instructionPointerReference = "0x10000AAB0" }
  reply(request(), body)
  function session:context()
    return ctx
  end
  local layout = panel.layout
  function layout:view(w)
    return w == win and "assembly" or nil
  end
  function layout:active()
    return self:view(api.nvim_get_current_win())
  end
  local opts = { session = session, layout = layout, panels = { assembly = panel }, dap = fake.dap }
  opts.actions = H.load("rdbg.actions").new(opts)
  local keys = H.load("rdbg.keys").new(opts)
  keys:attach(buf, "assembly")
  assert(not opts.actions:dispatch("assembly.next"))
  assert(not opts.actions:dispatch("assembly.source.next"))
  api.nvim_set_current_win(win)
  local sync = H.load("rdbg.sync").new({
    session = session,
    layout = layout,
    assembly = panel,
    source = { layout = layout },
  })
  sync:render(ctx)
  local function page(before, edge)
    fake:expect("disassemble", {
      memoryReference = edge,
      instructionOffset = before and -64 or 1,
      instructionCount = before and 65 or 64, -- CodeLLDB needs the anchor in a backwards reply
      resolveSymbols = true,
    })
    assert(vim.fn.maparg(before and "[a" or "]a", "n", false, true).callback())
    assert(not opts.actions:dispatch("assembly.next"), "only one outstanding page")
    panel:render(ctx)
    return #fake.log
  end
  local prev = page(true, "0x10000AAA8")
  api.nvim_win_set_cursor(win, { 8, 2 }) -- move while waiting
  sync:moved()
  reply(prev, { instructions = {
    { address = "0x10000AAA0", instruction = "nop", location = { path = file }, line = 58 },
    { address = "0x10000AAA4", instruction = "ret" },
    { address = "0X0010000aaa8", instruction = "nop" },
  } })
  sync:render(ctx)
  H.eq({ 11, 2 }, api.nvim_win_get_cursor(win))
  H.eq("0x10000AAB8", panel:row(11).address)
  H.eq(nil, panel:row(4).location, "old first instruction cannot inherit from a prepend")
  H.eq(7, panel:pc_line())
  H.eq(6, panel:selected_line())
  H.eq({ 2, 3, 6, 7, 11 }, panel:lines_for(file, 58))
  H.eq(5, #api.nvim_buf_get_extmarks(buf, sync.ns, 0, -1, {}))
  local tone = api.nvim_buf_get_extmarks(buf, panel.row_ns, { 1, 0 }, { 1, -1 }, { details = true })[1][4]
  H.eq(rows[4].hl_group, tone.hl_group)
  H.eq("L58", tone.virt_text[2][1])
  reply(page(false, "0x10000AAC4"), { instructions = {
    { address = "0x10000AAC4", instruction = "nop", location = { path = file }, line = 58 },
    { address = "0x10000AAC8", instruction = "ret" },
    { address = "0x10000aac8", instruction = "ret" },
  } })
  H.eq(17, #lines())
  H.eq({ 2, 3, 6, 7, 11, 17 }, panel:lines_for(file, 58))
  H.eq({ 11, 2 }, api.nvim_win_get_cursor(win))
  local requests = #fake.log
  local function jump(lhs, expected)
    assert(vim.fn.maparg(lhs, "n", false, true).callback())
    H.eq({ expected, 0 }, api.nvim_win_get_cursor(win), lhs)
    api.nvim_exec_autocmds("CursorMoved", {})
  end
  local function boundary(id, key)
    local cursor = api.nvim_win_get_cursor(win)
    local ok, reason = opts.actions:dispatch(id)
    assert(not ok and reason:find(key, 1, true), reason)
    H.eq(cursor, api.nvim_win_get_cursor(win))
  end
  jump("[s", 9) -- main.rs:59
  H.eq(1, #api.nvim_buf_get_extmarks(buf, sync.ns, 0, -1, {}))
  jump("[s", 6) -- main.rs:58
  H.eq(6, #api.nvim_buf_get_extmarks(buf, sync.ns, 0, -1, {}))
  api.nvim_win_set_cursor(win, { 7, 0 }) -- inside the run
  jump("[s", 2) -- same line across an unmapped instruction
  boundary("assembly.source.prev", "[a")
  jump("]s", 6)
  api.nvim_win_set_cursor(win, { 8, 0 }) -- source header belongs to its run
  jump("]s", 11)
  jump("]s", 13) -- other.rs:58
  jump("]s", 17) -- skip unmapped rows
  boundary("assembly.source.next", "]a")
  api.nvim_win_set_cursor(win, { 14, 0 })
  jump("[s", 13)
  H.eq(requests, #fake.log)
  H.eq(7, panel:pc_line())
  H.eq(6, panel:selected_line())
  local saved = lines()
  reply(page(false, "0x10000AAC8"), { instructions = {
    { address = "0x10000AACC", instruction = "invalid", presentationHint = "invalid" },
  } })
  reply(page(false, "0x10000AAC8"), { instructions = { { address = "0x1", instruction = "nop" } } })
  reply(page(false, "0x10000AAC8"), nil, { message = "bad range" })
  H.eq(saved, lines())
  H.eq("bad range", marks()[#marks()][4].virt_text[1][1])
  local stale = page(true, "0x10000AAA0")
  ctx.phase = "running"
  panel:render(ctx)
  assert(not opts.actions:dispatch("assembly.prev"))
  reply(stale, { instructions = { { address = "0x10000AA9C", instruction = "nop" } } })
  H.eq(saved, lines())
  H.eq(3, cancelled)
  sync:dispose()
  keys:dispose()
  panel:dispose()
  panel:dispose()
  assert(not api.nvim_buf_is_valid(buf))
  assert(api.nvim_buf_is_valid(src))
  print("rdbg assembly: ok")
end)
