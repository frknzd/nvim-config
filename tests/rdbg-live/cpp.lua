-- nvim --headless --clean -l tests/rdbg-live/cpp.lua
local H = dofile("tests/rdbg-live/harness.lua")
local load = dofile("tests/rdbg/helpers.lua").load
local api, fn = vim.api, vim.fn
local data = fn.stdpath("data")
local plugin = vim.env.RDBG_DAP or data .. "/lazy/nvim-dap"
local adapter = vim.env.RDBG_CODELLDB or data .. "/mason/bin/codelldb"
assert(fn.executable(adapter) == 1, "Set RDBG_CODELLDB to the codelldb executable")
vim.opt.runtimepath:append(plugin)

-- H.run always builds Rust. Reuse its launch and breakpoint handling without requiring rustc.
local dir = assert(vim.uv.fs_realpath(assert(vim.uv.fs_mkdtemp(fn.tempname() .. "-cpp-XXXXXX"))))
local t = setmetatable(
  { dir = dir, source = dir .. "/main.cpp", program = dir .. "/fixture", codelldb = adapter },
  { __index = H }
)
local panels, bridge, layout = {}
local function run()
  vim.env.XDG_STATE_HOME, vim.env.XDG_CACHE_HOME = dir .. "/state", dir .. "/cache"
  vim.env.HOME = dir
  for _, kind in ipairs({ "state", "cache" }) do
    assert(vim.startswith(fn.stdpath(kind), dir .. "/"), "Not isolated: " .. kind)
  end
  t.dap = require("dap")
  local path = debug.getinfo(t.dap.run, "S").source:sub(2)
  assert(vim.uv.fs_realpath(path) == vim.uv.fs_realpath(plugin .. "/lua/dap.lua"), "Unexpected dap: " .. path)
  assert(fn.writefile({
    "struct Point { int x; };",
    "struct Record { Point origin; };",
    "int main() {",
    "  Record record{{40}};",
    "  int delta = 2;",
    "  record.origin.x += delta; // BREAK HERE",
    "  return record.origin.x == 42 ? 0 : 1;",
    "}",
  }, t.source) == 0)
  local build = vim.system({ "clang++", "-g", "-O0", t.source, "-o", t.program }, { cwd = dir }):wait(30000)
  assert(build.code == 0 and build.signal == 0, build.stderr)

  vim.o.columns, vim.o.lines = 200, 50
  layout = load("rdbg.layout").new()
  layout:show()
  layout:move("watch", "navigation")
  local dirty = true
  local function refresh()
    dirty = true
  end
  bridge = load("rdbg.session").new({
    dap = t.dap,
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
  local expression = "record.origin.x"
  local store = require("rdbg.watch_store").new(dir)
  store:save({ expression })
  assert(not store.error, store.error)
  local session = t:launch()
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
  local function row(panel, name)
    for i = 1, api.nvim_buf_line_count(api.nvim_win_get_buf(panel.win)) do
      local r = panel:row(i)
      if r and r.node.name == name then
        return r
      end
    end
  end
  for _, name in ipairs({ "record", "origin" }) do
    wait("expand " .. name, function()
      return row(panels.locals, name)
    end)
    assert(panels.locals:expand(row(panels.locals, name)))
  end
  local function check_stop(stop, anchor, expected)
    local line, pc = t:line(anchor), nil
    wait("C++ panels at line " .. line, function(ctx)
      if ctx.phase ~= "paused" or ctx.stop_id ~= stop or not ctx.frame or ctx.frame.line ~= line then
        return false
      end
      pc = assert(ctx.frame.instructionPointerReference)
      local asm = panels.assembly
      local x, watch = row(panels.locals, "x"), row(panels.watch, expression)
      return asm:pc_line()
        and asm:pc_line() == asm:line_for_address(pc)
        and x
        and x.node.value == expected
        and watch
        and watch.node.value == expected
    end)
    local mapping = panels.assembly:row(panels.assembly:pc_line()).location
    assert(mapping and mapping.path == t.source and mapping.line == line, vim.inspect(mapping))
    local win = layout:win("source")
    assert(api.nvim_win_get_buf(win) == t.buf and api.nvim_win_get_cursor(win)[1] == line)
    assert(row(panels.locals, "delta").node.value == "2")
    print(("main.cpp:%d PC=%s locals/watch %s=%s"):format(line, pc, expression, expected))
    return pc
  end
  local pc = check_stop(1, "BREAK HERE", "40")
  if vim.env.RDBG_FORCE_FAILURE then
    error("Forced failure at breakpoint in " .. dir)
  end
  t.dap.step_over({ granularity = "statement" })
  local next_pc = check_stop(2, "return record", "42")
  assert(next_pc ~= pc)
  assert(bridge:context().capabilities.supportsSteppingGranularity, "No instruction stepping")
  t.dap.step_over({ granularity = "instruction" })
  wait("instruction step", function(ctx)
    local ref = ctx.frame and ctx.frame.instructionPointerReference
    local asm = panels.assembly
    return ctx.stop_id == 3 and ref and ref ~= next_pc and asm:pc_line() and asm:pc_line() == asm:line_for_address(ref)
  end)
  print("instruction step PC=" .. bridge:context().frame.instructionPointerReference)
  t.dap.continue()
  wait("C++ exit", function(ctx)
    return session.closed and ctx.phase == "exited" and ctx.exit_code == 0 and t.exit_code == 0
  end)
end

local ok, err = xpcall(run, debug.traceback)
local cleaned, failure = pcall(function()
  local s = t.session or (t.key and t.dap.session())
  if s and s.config.type == t.key and not s.closed then
    local sent = pcall(s.disconnect, s, { terminateDebuggee = true })
    local closed = sent and vim.wait(4000, function()
      return s.closed
    end, 10)
    if not closed then
      s:close()
    end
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
print("rdbg-live: C++ exit 0, cleaned up")
