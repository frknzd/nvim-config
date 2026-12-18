local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Memory = H.load("rdbg.memory")
  local Variables = require("rdbg.variables")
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
    H.eq("readMemory", command)
    local req = { args = args, reply = cb }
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
  local function text()
    return table.concat(api.nvim_buf_get_lines(panels.memory.buf, 0, -1, false), "\n")
  end
  local function page(id, offset)
    assert(actions:dispatch("memory." .. id))
    render()
    local req = requests[#requests]
    H.eq({ memoryReference = ref, offset = offset, count = 128 }, req.args)
    return req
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
  assert(text():find(address, 1, true))
  assert(text():find("41 00 0A FF  |A...|", 1, true))
  assert(text():find("7E ?? ??", 1, true) and text():find("unreadable"))
  H.eq({ base = address, offset = 4 }, panels.memory:row(3).data)
  api.nvim_win_set_cursor(0, { 3, 0 })
  show("locals")
  show("memory")
  H.eq(3, api.nvim_win_get_cursor(0)[1])
  H.eq(1, #requests, "cached on reattach")
  resize(150)
  assert(text():find("41 00 0A FF  7E ?? ??", 1, true) and text():find("|A...~??|", 1, true))
  H.eq({ 2, 20 }, api.nvim_win_get_cursor(0), "byte four in wide hex")
  api.nvim_win_set_cursor(0, { 2, 118 }) -- ASCII byte six
  resize(40)
  H.eq({ 3, 23 }, api.nvim_win_get_cursor(0), "unreadable byte in narrow ASCII")
  H.eq(1, #requests, "resize uses decoded page")

  local old = page("previous", -128)
  local latest = page("next", 0)
  assert(old.cancelled)
  latest.reply(nil, { address = "18446744073709551615", unreadableBytes = 1000000 })
  old.reply(nil, { address = "obsolete" })
  render()
  assert(text():find("18446744073709551615", 1, true) and text():find("?? ?? ?? ??", 1, true))
  H.eq(34, api.nvim_buf_line_count(0), "bounded wholly unreadable page")
  api.nvim_win_set_cursor(0, { 33, 16 })
  resize(145)
  H.eq(6, api.nvim_buf_line_count(0))
  H.eq(145, #api.nvim_get_current_line())
  H.eq({ 5, 107 }, api.nvim_win_get_cursor(0), "last byte")
  H.eq(96, panels.memory:row(5).data.offset)
  resize(144)
  H.eq(10, api.nvim_buf_line_count(0))
  H.eq(112, panels.memory:row(9).data.offset)
  resize(43)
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
  api.nvim_win_set_cursor(0, { 2, 7 })
  ctx.generation = 2
  render()
  resize(150)
  assert(text():find("Stale snapshot") and text():find("|A|", 1, true))
  H.eq({ 3, 7 }, api.nvim_win_get_cursor(0))
  assert(not panels.memory:row(3) and not actions:dispatch("memory.next"))
  H.eq(register, requests[#requests], "no reads when reflowing stale memory")
  panels.memory:inspect(ctx, address)
  render()
  ctx.capabilities.supportsReadMemoryRequest = false
  assert(not actions:dispatch("memory.next"))
  ctx.capabilities.supportsReadMemoryRequest = true
  assert(actions:dispatch("memory.next"))
  render()
  local stale = requests[#requests]
  ctx.generation = 3
  stale.reply(nil, { address = "late" })
  render()
  assert(not text():find("late") and not actions:dispatch("memory.next"))
  show("locals")
  ctx.generation = 4
  assert(not actions:dispatch("memory.inspect", { line = 2 }), "previous frame still on screen")
  ctx.phase = "running"
  render()
  assert(not actions:dispatch("memory.inspect", { line = 2 }))
  H.eq(stale, requests[#requests], "no automatic reads for another generation")
  keys:dispose()
  layout:hide()
  controller:dispose()
  layout:dispose()
  assert(not api.nvim_buf_is_valid(panels.memory.buf))
end)
