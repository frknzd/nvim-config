local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Memory = H.load("rdbg.memory")
  local Variables = require("rdbg.variables")

  -- Absolute row addresses: exact nibble math, never through doubles.
  H.eq("0xFFFFFFFFFFFFF001", Memory.address("0xFFFFffffFFFFF001", 0))
  H.eq("0xFFFFFFFFFFFFF080", Memory.address("0xFFFFffffFFFFF001", 127))
  H.eq("0x100000000", Memory.address("0xFFFFFFFF", 1), "carry past 32 bits")
  H.eq("0x0", Memory.address("0xFFFFFFFFFFFFFFFF", 1), "64-bit wrap")
  H.eq("0x0000000000000003", Memory.address("0xFFFFFFFFFFFFFFFF", 4, 16))
  H.eq("0x20000000000000000", Memory.address("0x1FFFFFFFFFFFFFFFF", 1), "wider bases do not wrap")
  H.eq("0xFFFFFFFFFFFFFFFF", Memory.address("18446744073709551615", 0), "decimal base")
  H.eq("0x20000000000002", Memory.address("9007199254740993", 1), "beyond 2^53")
  H.eq("0x000000016FDFD9E3", Memory.address("0x16FDFD964", 0x7F, 16))
  H.eq(nil, Memory.address("opaque/ref", 0))

  -- Value formats (little endian); unreadable bytes stay `??`.
  local F = {}
  for _, f in ipairs(Memory.formats) do
    F[f.name] = f
  end
  local function cell(name, bytes, missing)
    return vim.trim(Memory.cell(F[name], bytes, missing))
  end
  H.eq("1234", cell("2-byte hex", { 0x34, 0x12 }))
  H.eq("12??", cell("2-byte hex", { nil, 0x12 }, true))
  H.eq("DEADBEEF", cell("4-byte hex", { 0xEF, 0xBE, 0xAD, 0xDE }))
  H.eq("0123456789ABCDEF", cell("8-byte hex", { 0xEF, 0xCD, 0xAB, 0x89, 0x67, 0x45, 0x23, 0x01 }))
  H.eq("-1", cell("4-byte int", { 255, 255, 255, 255 }))
  H.eq(11, #Memory.cell(F["4-byte int"], { 0, 0, 0, 0x80 }))
  H.eq("-2147483648", cell("4-byte int", { 0, 0, 0, 0x80 }))
  H.eq("-9223372036854775808", cell("8-byte int", { 0, 0, 0, 0, 0, 0, 0, 0x80 }))
  H.eq("9223372036854775807", cell("8-byte int", { 255, 255, 255, 255, 255, 255, 255, 0x7F }))
  H.eq("9007199254740993", cell("8-byte int", { 1, 0, 0, 0, 0, 0, 0x20, 0 }), "exact past 2^53")
  H.eq("??", cell("8-byte int", { 1 }, true))
  H.eq("1", cell("4-byte float", { 0, 0, 0x80, 0x3F }))
  H.eq("-inf", cell("4-byte float", { 0, 0, 0x80, 0xFF }))
  H.eq("nan", cell("4-byte float", { 1, 0, 0x80, 0x7F }))
  H.eq("1.401298e-45", cell("4-byte float", { 1, 0, 0, 0 }), "subnormal")
  H.eq("-2.5", cell("8-byte float", { 0, 0, 0, 0, 0, 0, 4, 0xC0 }))
  H.eq("0.1", cell("8-byte float", { 0x9A, 0x99, 0x99, 0x99, 0x99, 0x99, 0xB9, 0x3F }))

  local ref, address = "opaque/ref:18446744073709551615", "0xFFFFffffFFFFF001"
  local ctx = {
    phase = "paused",
    generation = 1,
    stop_id = 1,
    session_id = 1,
    session = {},
    capabilities = {},
    frame = {
      id = 1,
      scopes = {
        {
          name = "Locals",
          variablesReference = 1,
          variables = {
            { name = "ptr", value = "0", memoryReference = ref },
            { name = "no_ref", value = address },
            { name = "blank", value = address, memoryReference = " " },
            { name = "numeric", value = address, memoryReference = 1 },
          },
        },
        {
          name = "Registers",
          variablesReference = 2,
          variables = {
            { name = "rip", value = address, memoryReference = address },
          },
        },
      },
    },
  }
  -- Deliberately deliver even cancelled requests, out of order.
  local session, requests = {}, {}
  function session:context()
    return ctx
  end
  function session:request(_, command, args, cb)
    assert(command == "readMemory" or command == "evaluate", command)
    local req = { command = command, args = args, reply = cb }
    requests[#requests + 1] = req
    return function()
      req.cancelled = true
    end
  end
  local layout = require("rdbg.layout").new({})
  local controller = require("rdbg.controller").new({ session = session, layout = layout })
  local panels = controller.panels
  local function refresh()
    controller:refresh()
  end
  for _, id in ipairs({ "locals", "registers", "memory" }) do
    local factory = id == "memory" and Memory or Variables
    controller:add(factory.new({ id = id, session = session, layout = layout, refresh = refresh }))
  end
  local actions =
    require("rdbg.actions").new({ session = session, layout = layout, panels = panels, dap = {}, core = false })
  local keys = require("rdbg.keys").new({ actions = actions, session = session, layout = layout, panels = panels })
  local function render()
    refresh()
    controller:flush()
    keys:reconcile()
  end
  local function show(id)
    layout:show_view(id)
    render()
  end
  local function lines()
    return api.nvim_buf_get_lines(panels.memory.buf, 0, -1, false)
  end
  local function text()
    return table.concat(lines(), "\n")
  end
  local function page(id, offset)
    assert(actions:dispatch("memory." .. id))
    render()
    local req = requests[#requests]
    H.eq({ memoryReference = ref, offset = offset, count = 128 }, req.args)
    return req
  end
  local function marks(group)
    local result = {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(panels.memory.buf, -1, 0, -1, { details = true })) do
      if m[4].hl_group == group then
        local line = api.nvim_buf_get_lines(panels.memory.buf, m[2], m[2] + 1, false)[1]
        result[#result + 1] = line:sub(m[3] + 1, m[4].end_col)
      end
    end
    return result
  end

  local function resize(width)
    vim.o.columns = width
    api.nvim_exec_autocmds("WinResized", {})
    controller:flush()
    H.eq(width, api.nvim_win_get_width(0))
  end
  vim.o.columns = 40
  show("locals")
  assert(not actions:dispatch("memory.inspect", { line = 2 }))
  ctx.capabilities.supportsReadMemoryRequest = true
  render()
  for line = 3, 5 do
    assert(not actions:status("memory.inspect", { line = line }))
    assert(not actions:dispatch("memory.inspect", { line = line }))
  end
  H.eq(0, #requests)
  api.nvim_win_set_cursor(0, { 2, 0 })
  assert(actions:status("memory.inspect"))
  api.nvim_feedkeys("m", "mx", false)
  render()
  render()
  H.eq("memory", layout:active())
  H.eq("rdbg_memory", vim.bo.filetype)
  assert(not vim.bo.modifiable)
  H.eq(1, #requests)
  H.eq({ memoryReference = ref, offset = 0, count = 128 }, requests[1].args)
  requests[1].reply(nil, { address = address, data = vim.base64.encode("A\0\n\255~"), unreadableBytes = 2 })
  render()
  H.eq({
    "Address: 0xFFFFFFFFFFFFF001 ▏ ptr   Fmt: 1-byte hex",
    "0xFFFFFFFFFFFFF001  41 00 0A FF  |A...|",
    "0xFFFFFFFFFFFFF005  7E ?? ??     |~??|",
    "?? unreadable bytes: 2",
  }, lines())
  H.eq({ "0xFFFFFFFFFFFFF001", "ptr", "1-byte hex" }, marks("RdbgHeader"))
  H.eq({}, marks("RdbgChanged"), "nothing changed on the first read")
  H.eq({ base = address, offset = 4, address = "0xFFFFFFFFFFFFF005" }, panels.memory:row(3).data)
  assert(not panels.memory:row(1), "header is not a row")
  api.nvim_win_set_cursor(0, { 3, 0 })
  show("locals")
  show("memory")
  H.eq(3, api.nvim_win_get_cursor(0)[1])
  H.eq(1, #requests, "cached on reattach")
  resize(150)
  assert(text():find("0xFFFFFFFFFFFFF001  41 00 0A FF  7E ?? ??", 1, true) and text():find("|A...~??|", 1, true))
  H.eq({ 2, 33 }, api.nvim_win_get_cursor(0), "byte four in wide hex")
  api.nvim_win_set_cursor(0, { 2, 78 }) -- ASCII byte six
  resize(40)
  H.eq({ 3, 35 }, api.nvim_win_get_cursor(0), "unreadable byte in narrow ASCII")
  H.eq(1, #requests, "resize uses decoded page")

  local old = page("previous", -128)
  local latest = page("next", 0)
  assert(old.cancelled)
  latest.reply(nil, { address = "18446744073709551615", unreadableBytes = 1000000 })
  old.reply(nil, { address = "obsolete" })
  render()
  H.eq("Address: 0xFFFFFFFFFFFFFFFF ▏ ptr   Fmt: 1-byte hex", lines()[1], "decimal base shown as hex")
  H.eq("0xFFFFFFFFFFFFFFFF  ?? ?? ?? ??  |????|", lines()[2])
  H.eq("0x0000000000000003  ?? ?? ?? ??  |????|", lines()[3], "64-bit wrap keeps width")
  H.eq(34, api.nvim_buf_line_count(0), "bounded wholly unreadable page")
  api.nvim_win_set_cursor(0, { 33, 16 })
  resize(158)
  H.eq(6, api.nvim_buf_line_count(0))
  H.eq(158, #api.nvim_get_current_line())
  H.eq({ 5, 111 }, api.nvim_win_get_cursor(0), "last byte")
  H.eq(96, panels.memory:row(5).data.offset)
  H.eq("0x000000000000005F", panels.memory:row(5).data.address)
  resize(157)
  H.eq(10, api.nvim_buf_line_count(0))
  H.eq(112, panels.memory:row(9).data.offset)
  resize(56)
  H.eq(18, api.nvim_buf_line_count(0))
  H.eq(120, panels.memory:row(17).data.offset)
  H.eq(3, #requests)
  page("next", 128).reply(nil, { address = address, data = "!!!!" })
  render()
  assert(text():find("Invalid"))
  page("next", 256).reply(nil, { address = address, data = vim.base64.encode(string.rep("X", 129)) })
  render()
  assert(text():find("Invalid"), "reject oversized payloads even with valid base64")
  page("previous", 128).reply({ message = "no access" })
  render()
  assert(text():find("no access"))
  local hidden = page("next", 256)
  show("registers")
  assert(hidden.cancelled)
  assert(actions:dispatch("memory.inspect", { line = 2 }))
  render()
  local register = requests[#requests]
  H.eq({ memoryReference = address, offset = 0, count = 128 }, register.args)
  register.reply(nil, { address = address, data = "QQ==" })
  hidden.reply(nil, { address = "late" })
  render()
  assert(text():find("|A|", 1, true))
  H.eq("Address: 0xFFFFFFFFFFFFF001 ▏ $rip   Fmt: 1-byte hex", lines()[1], "m names the register")

  -- A new stop re-evaluates the remembered expression (VS auto-reevaluate),
  -- keeping the old page on screen until the new one arrives.
  resize(40)
  api.nvim_win_set_cursor(0, { 2, 20 })
  ctx.generation, ctx.stop_id = 2, 2
  render()
  local eval = requests[#requests]
  H.eq({ command = "evaluate", args = { expression = "$rip", context = "watch", frameId = 1 } }, {
    command = eval.command,
    args = eval.args,
  })
  assert(text():find("|A|", 1, true) and not text():find("Stale"))
  assert(not actions:dispatch("memory.next"), "no paging while re-evaluating")
  eval.reply(nil, { result = "0x1", memoryReference = address })
  render()
  local reread = requests[#requests]
  H.eq({ memoryReference = address, offset = 0, count = 128 }, reread.args)
  reread.reply(nil, { address = address, data = vim.base64.encode("B\0\0\0\0\0\128?") })
  render()
  H.eq("0xFFFFFFFFFFFFF001  42 00 00 00  |B...|", lines()[2])
  H.eq({ "42", "B" }, marks("RdbgChanged"), "byte changed since the previous stop")
  H.eq({ 2, 20 }, api.nvim_win_get_cursor(0), "cursor kept across re-read")
  -- Same stop, other generation (frame selection): the same baseline.
  ctx.generation = 3
  render()
  requests[#requests].reply(nil, { memoryReference = address })
  render()
  requests[#requests].reply(nil, { address = address, data = vim.base64.encode("B\0\0\0\0\0\128?") })
  render()
  H.eq({ "42", "B" }, marks("RdbgChanged"), "baseline survives frame selection")

  -- f cycles formats; density adapts to the value width.
  local reads = #requests
  local cycle = {
    { "2-byte hex", "0xFFFFFFFFFFFFF001  0042 0000  |B...|" },
    { "4-byte hex", "0xFFFFFFFFFFFFF001  00000042  |B...|" },
    { "8-byte hex", "0xFFFFFFFFFFFFF001  3F80000000000042  |B......?|" },
    { "4-byte int", "0xFFFFFFFFFFFFF001           66  |B...|" },
    { "8-byte int", "0xFFFFFFFFFFFFF001   4575657221408424002  |B......?|" },
    { "4-byte float", "0xFFFFFFFFFFFFF001     9.24857e-44  |B...|" },
    { "8-byte float", "0xFFFFFFFFFFFFF001      0.00781250000000011  |B......?|" },
    { "1-byte hex", "0xFFFFFFFFFFFFF001  42 00 00 00  |B...|" },
  }
  for _, step in ipairs(cycle) do
    api.nvim_feedkeys("f", "mx", false)
    render()
    H.eq("Address: 0xFFFFFFFFFFFFF001 ▏ $rip   Fmt: " .. step[1], lines()[1])
    H.eq(step[2], lines()[2], step[1])
  end
  resize(150)
  api.nvim_feedkeys("ff", "mx", false)
  render()
  assert(vim.startswith(lines()[2], "0xFFFFFFFFFFFFF001  00000042 3F800000   "), "8 cells when wide")
  assert(vim.endswith(lines()[2], "   |B......?|"))
  H.eq({ "00000042", "B" }, marks("RdbgChanged"), "changed cell spans its bytes")
  for _ = 1, 6 do
    api.nvim_feedkeys("f", "mx", false)
  end
  render()
  resize(40)
  H.eq(reads, #requests, "formats never re-read")

  -- Leaving the paused state keeps a stale snapshot without rows or reads.
  api.nvim_win_set_cursor(0, { 2, 20 })
  local count = #requests
  ctx.phase = "running"
  render()
  resize(150)
  assert(text():find("Stale snapshot") and text():find("|B...", 1, true))
  H.eq(3, api.nvim_win_get_cursor(0)[1])
  assert(not panels.memory:row(3) and not actions:dispatch("memory.next"))
  H.eq(count, #requests, "no reads when reflowing stale memory")
  ctx.phase, ctx.generation, ctx.stop_id = "paused", 4, 3
  render()
  H.eq("evaluate", requests[#requests].command, "re-evaluated on the next stop")
  requests[#requests].reply(nil, { memoryReference = address })
  render()
  requests[#requests].reply(nil, { address = address, data = vim.base64.encode("B\0\0\0\0\0\128?") })
  render()
  H.eq({}, marks("RdbgChanged"), "unchanged since the previous stop")

  -- memory.goto: literal address, expression, failures; also from the palette.
  local answers = {}
  local ui_input = vim.ui.input
  vim.ui.input = function(opts, cb)
    H.eq("$rip", opts.default)
    cb(table.remove(answers, 1))
  end
  answers = { "0x1000" }
  api.nvim_feedkeys("a", "mx", false)
  render()
  H.eq({ memoryReference = "0x1000", offset = 0, count = 128 }, requests[#requests].args, "literal needs no evaluate")
  requests[#requests].reply(nil, { address = "0x1000", data = "QQ==" })
  render()
  H.eq("Address: 0x1000 ▏ 0x1000   Fmt: 1-byte hex", lines()[1])
  assert(vim.startswith(lines()[2], "0x1000  41   ") and vim.endswith(lines()[2], " |A|"), "short address column")
  vim.ui.input = function(_, cb)
    cb(table.remove(answers, 1))
  end
  local function go(expr)
    answers = { expr }
    assert(actions:dispatch("memory.goto"))
    render()
    local req = requests[#requests]
    H.eq({ expression = expr, context = "watch", frameId = 1 }, req.args)
    return req
  end
  go("&local").reply({ message = "no such\nvariable" })
  render()
  H.eq({ "Address: ? ▏ &local   Fmt: 1-byte hex", "Cannot evaluate: no such variable" }, lines())
  assert(not text():find("Stale"))
  go("count").reply(nil, { result = "true" })
  render()
  assert(text():find("no memory address"))
  go("&value").reply(nil, { result = "(int *) 0x16fdfd964" })
  render()
  H.eq({ memoryReference = "0x16fdfd964", offset = 0, count = 128 }, requests[#requests].args)
  go("4096").reply(nil, { result = "4096" })
  render()
  H.eq({ memoryReference = "0x1000", offset = 0, count = 128 }, requests[#requests].args, "integer result")
  answers = { nil }
  local before = #requests
  assert(actions:dispatch("memory.goto"))
  render()
  H.eq(before, #requests, "cancel changes nothing")
  -- Palette path: goto from another view switches to Memory.
  show("locals")
  answers = { "$sp" }
  assert(actions:dispatch("memory.goto"))
  render()
  H.eq("memory", layout:active())
  local pending = requests[#requests]
  H.eq("$sp", pending.args.expression)
  -- A late reply for an obsolete evaluation is ignored; hiding retries.
  show("locals")
  assert(pending.cancelled)
  pending.reply(nil, { memoryReference = "0xdead" })
  show("memory")
  H.eq("evaluate", requests[#requests].command, "interrupted evaluation retried")
  H.eq("$sp", requests[#requests].args.expression)
  requests[#requests].reply(nil, { memoryReference = "0x2000" })
  render()
  H.eq({ memoryReference = "0x2000", offset = 0, count = 128 }, requests[#requests].args)
  vim.ui.input = ui_input

  panels.memory:inspect(ctx, address)
  render()
  ctx.capabilities.supportsReadMemoryRequest = false
  assert(not actions:dispatch("memory.next"))
  assert(not actions:dispatch("memory.goto"))
  ctx.capabilities.supportsReadMemoryRequest = true
  assert(actions:dispatch("memory.next"))
  render()
  local stale = requests[#requests]
  show("locals")
  ctx.generation = 5
  stale.reply(nil, { address = "late" })
  render()
  assert(not text():find("late"))
  ctx.generation = 6
  assert(not actions:dispatch("memory.inspect", { line = 2 }), "previous frame still on screen")
  ctx.phase = "running"
  render()
  assert(not actions:dispatch("memory.inspect", { line = 2 }))
  H.eq(stale, requests[#requests], "no automatic reads while Memory is hidden")
  keys:dispose()
  layout:hide()
  controller:dispose()
  layout:dispose()
  assert(not api.nvim_buf_is_valid(panels.memory.buf))
end)
