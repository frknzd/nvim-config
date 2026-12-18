-- nvim --headless --clean -l tests/rdbg-live/python.lua (from checkout root)
local H = dofile("tests/rdbg-live/harness.lua")
local load = dofile("tests/rdbg/helpers.lua").load
local api, fn = vim.api, vim.fn
local data = fn.stdpath("data")
local plugin = vim.env.RDBG_DAP or data .. "/lazy/nvim-dap"
local adapter = vim.env.RDBG_DEBUGPY or data .. "/mason/bin/debugpy-adapter"
assert(fn.executable(adapter) == 1, "Set RDBG_DEBUGPY to the debugpy-adapter executable")
vim.opt.runtimepath:append(plugin)

local dir = assert(vim.uv.fs_realpath(assert(vim.uv.fs_mkdtemp(fn.tempname() .. "-python-XXXXXX"))))
local key = "rdbg-live-python"
local panels, layout, bridge, actions, dap, session = {}
local function run()
  vim.env.XDG_STATE_HOME, vim.env.XDG_CACHE_HOME = dir .. "/state", dir .. "/cache"
  vim.env.HOME, vim.env.PYTHONDONTWRITEBYTECODE = dir, "1"
  for _, kind in ipairs({ "state", "cache" }) do
    assert(vim.startswith(fn.stdpath(kind), dir .. "/"), "Not isolated: " .. kind)
  end
  dap = require("dap")
  local path = debug.getinfo(dap.run, "S").source:sub(2)
  assert(vim.uv.fs_realpath(path) == vim.uv.fs_realpath(plugin .. "/lua/dap.lua"), "Unexpected dap: " .. path)
  assert(not next(dap.sessions()) and not dap.adapters[key], "Expected a fresh test process")
  local program = dir .. "/fixture.py"
  assert(fn.writefile({
    "def calculate():",
    '    record = {"x": 3}',
    "    total = 42",
    "    total *= 2  # BREAK HERE",
    '    return total + record["x"]',
    "def report():",
    "    return calculate()",
    "assert report() == 87",
  }, program) == 0)
  local line = H.line({ source = program }, "BREAK HERE")
  local buf = fn.bufadd(program)
  fn.bufload(buf)
  require("dap.breakpoints").set({}, buf, line)

  vim.o.columns, vim.o.lines = 200, 50
  layout = load("rdbg.layout").new()
  layout:show()
  layout:move("watch", "console") -- Keep stack, locals and watch visible together.
  local dirty = true
  local function refresh()
    dirty = true
  end
  bridge = load("rdbg.session").new({
    dap = dap,
    switchbuf = function(...)
      panels.source:switchbuf(...)
    end,
  })
  bridge:subscribe(refresh)
  local function attach(id, module)
    panels[id] = load("rdbg." .. module).new({ id = id, layout = layout, session = bridge, refresh = refresh })
    panels[id]:attach(assert(layout:win(id), id))
  end
  attach("source", "source")
  attach("assembly", "disassembly")
  attach("locals", "variables")
  attach("watch", "watches")
  attach("stack", "stack")
  actions = load("rdbg.actions").new({ session = bridge, layout = layout, panels = panels, dap = dap })
  local expression = 'total + record["x"]'
  local store = require("rdbg.watch_store").new(dir)
  store:save({ expression })
  assert(not store.error, store.error)

  local scopes, disassemble = nil, 0
  dap.listeners.after.scopes[key] = function(_, err, body)
    if not err and not scopes then
      scopes = vim.tbl_map(function(scope)
        return scope.name .. " (hint=" .. tostring(scope.presentationHint) .. ")"
      end, body.scopes)
    end
  end
  dap.adapters[key] = { type = "executable", command = adapter, options = { detached = false } }
  dap.run({
    name = key,
    type = key,
    request = "launch",
    cwd = dir,
    program = program,
    python = vim.env.RDBG_PYTHON,
    console = "internalConsole",
  })
  session = assert(dap.session(), "No debugpy session")
  local request = session.request
  session.request = function(s, command, ...)
    if command == "disassemble" then
      disassemble = disassemble + 1
    end
    return request(s, command, ...)
  end

  local function wait(label, check)
    H.wait(label, function()
      local ctx = bridge:context()
      if dirty then
        dirty = false
        for _, panel in pairs(panels) do
          panel:render(ctx)
        end
      end
      return check(ctx)
    end)
  end
  local function row(panel, name, value)
    for i = 1, api.nvim_buf_line_count(api.nvim_win_get_buf(panel.win)) do
      local r = panel:row(i)
      if r and r.node and r.node.name == name and (not value or r.node.value == value) then
        return r
      end
    end
  end
  local function check_stop(stop, expected, total, watch)
    wait("Python panels at line " .. expected, function(ctx)
      return ctx.phase == "paused"
        and ctx.stop_id == stop
        and ctx.frame
        and ctx.frame.name == "calculate"
        and ctx.frame.line == expected
        and row(panels.locals, "total", total)
        and row(panels.watch, expression, watch)
    end)
    local win = layout:win("source")
    assert(api.nvim_win_get_buf(win) == buf and api.nvim_win_get_cursor(win)[1] == expected)
    print(("fixture.py:%d total=%s watch=%s"):format(expected, total, watch))
  end
  check_stop(1, line, "42", "45")
  if vim.env.RDBG_FORCE_FAILURE then
    error("Forced failure at breakpoint in " .. dir)
  end
  local ctx = bridge:context()
  assert(ctx.reason == "breakpoint" and not ctx.frame.instructionPointerReference)
  print("Scopes: " .. table.concat(assert(scopes), ", "))
  for _, flag in ipairs({
    "supportsDisassembleRequest",
    "supportsSteppingGranularity",
    "supportsInstructionBreakpoints",
  }) do
    print(flag .. "=" .. tostring(ctx.capabilities[flag]))
    assert(not ctx.capabilities[flag], "Unexpected debugpy support: " .. flag)
  end
  local enabled, reason = actions:status("step_over", { view = "assembly" })
  assert(not enabled and reason:find("instruction stepping"), reason)
  local notice = api.nvim_buf_get_lines(panels.assembly.buf, 0, 1, false)[1]
  assert(notice:find("does not support disassembly"), notice)
  assert(panels.locals:expand(row(panels.locals, "record")))
  wait("expanded dictionary", function()
    return row(panels.locals, "'x'", "3")
  end)
  wait("calculate -> report stack", function()
    local lines = api.nvim_buf_get_lines(panels.stack.buf, 1, 3, false)
    return lines[2] and lines[1]:find("calculate") and lines[2]:find("report")
  end)
  assert(panels.stack:open(panels.stack:row(3)))
  assert(bridge:context().frame.name == "report")
  assert(bridge:return_to_pc())
  assert(bridge:context().frame.name == "calculate")
  assert(actions:dispatch("step_over", { view = "source" }))
  check_stop(2, line + 1, "84", "87")
  assert(actions:dispatch("continue"))
  wait("clean Python exit", function(final)
    return session.closed and final.phase == "exited" and final.exit_code == 0
  end)
  assert(disassemble == 0, "Unexpected disassemble requests: " .. disassemble)
end

local ok, err = xpcall(run, debug.traceback)
local cleaned, failure = pcall(function()
  local s = session or (dap and dap.session())
  if s and s.config.type == key and not s.closed then
    local sent = pcall(s.disconnect, s, { terminateDebuggee = true })
    local closed = sent and vim.wait(4000, function()
      return s.closed
    end, 10)
    if not closed then
      s:close()
    end
  end
  if actions then
    actions:dispose()
  end
  for _, panel in pairs(panels) do
    panel:dispose()
  end
  if bridge then
    bridge:dispose()
  end
  if layout then
    layout:dispose()
  end
end)
assert(fn.delete(dir, "rf") == 0, "Could not remove " .. dir)
assert(cleaned, failure)
assert(ok, err)
print("rdbg-live: Python exit 0, no disassemble requests, cleaned up")
