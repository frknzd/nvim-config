-- Opt-in live check: JavaScript and TypeScript (source maps) through the installed
-- Mason js-debug-adapter, observed via rdbg.session and real rdbg panels.
--   nvim --headless --clean -l tests/rdbg-live/node.lua
-- Overrides: RDBG_DAP (nvim-dap dir), RDBG_JS_DEBUG (dapDebugServer.js), RDBG_NODE,
-- RDBG_TSC (typescript/bin/tsc, or "none"). RDBG_REQUIRE_TS=1 fails instead of skipping TS
-- when no local compiler is found. RDBG_FORCE_FAILURE=1 fails at the first stop.
-- Diagnostics: RDBG_DAP_LOG=TRACE (tail printed on failure), RDBG_JS_TRACE=<file>
-- (js-debug verbose log), RDBG_NO_WORKSPACE=1 omits __workspaceFolder, outFiles and
-- resolveSourceMapLocations (like LazyVim's configs) so rdbg.jsdebug's on_config
-- hook must supply them; adding RDBG_NO_HOOK=1 skips the hook and reproduces the
-- unbound pre-load TypeScript breakpoint (expected to fail).
-- No downloads: every dependency must already exist locally.
local H = dofile("tests/rdbg-live/harness.lua") -- reuses H.root and H.wait only
local api, fn, uv = vim.api, vim.fn, vim.uv

-- Resolve read-only dependencies before redirecting state/cache.
local data = fn.stdpath("data")
local mason = data .. "/mason/packages"
local deps = {
  dap = vim.env.RDBG_DAP or data .. "/lazy/nvim-dap",
  js_debug = vim.env.RDBG_JS_DEBUG or mason .. "/js-debug-adapter/js-debug/src/dapDebugServer.js",
  node = vim.env.RDBG_NODE or fn.exepath("node"),
}
local function find_tsc()
  if vim.env.RDBG_TSC then
    return vim.env.RDBG_TSC ~= "none" and vim.env.RDBG_TSC or nil
  end
  -- TypeScript bundled with other Mason packages (no global tsc is assumed).
  for _, rel in ipairs({
    "vtsls/node_modules/@vtsls/language-server/node_modules/typescript/bin/tsc",
    "json-lsp/node_modules/vscode-langservers-extracted/node_modules/typescript/bin/tsc",
  }) do
    if fn.filereadable(mason .. "/" .. rel) == 1 then
      return mason .. "/" .. rel
    end
  end
end
deps.tsc = find_tsc()

local report = {}
local function note(fmt, ...)
  local line = fmt:format(...)
  table.insert(report, line)
  print(line)
end

local JS = [[
"use strict";
function calculate(total, delta) {
  const record = { origin: { x: total, y: delta }, label: "rdbg" };
  const sum = total + delta; // BREAK HERE
  const scaled = sum * 2; // STEP 01
  return scaled + record.origin.x; // STEP 02
}

function main() {
  const base = 40;
  const result = calculate(base, 2); // CALLER
  console.log("rdbg result: " + result); // AFTER CALL
}

main();
]]

-- Types and interfaces vanish in the emitted JS, so TS and JS lines differ.
local TS = [[
interface Origin {
  x: number;
  y: number;
}

type Entry = { origin: Origin; label: string };

function calculate(total: number, delta: number): number {
  const record: Entry = { origin: { x: total, y: delta }, label: "rdbg" };
  const sum: number = total + delta; // BREAK HERE
  const scaled: number = sum * 2; // STEP 01
  return scaled + record.origin.x; // STEP 02
}

function main(): void {
  const base: number = 40;
  const result: number = calculate(base, 2); // CALLER
  console.log("rdbg result: " + result); // AFTER CALL
}

main();
]]

local function anchor(path, text)
  local found
  for i, line in ipairs(fn.readfile(path)) do
    if line:find(text, 1, true) then
      assert(not found, "Ambiguous anchor " .. text .. " in " .. path)
      found = i
    end
  end
  return assert(found, "Missing anchor " .. text .. " in " .. path)
end

local function real(path)
  return path and uv.fs_realpath(path)
end

-- Every process spawned from this nvim (adapter, and the debuggee below it).
local function descendants()
  local out, queue = {}, { tostring(uv.os_getpid()) }
  while #queue > 0 do
    local parent = table.remove(queue)
    local res = vim.system({ "pgrep", "-P", parent }, { text = true }):wait(5000)
    for pid in (res.stdout or ""):gmatch("%d+") do
      table.insert(out, pid)
      table.insert(queue, pid)
    end
  end
  return out
end

local t = {}

local function compose()
  vim.o.columns, vim.o.lines = 200, 50
  vim.opt.runtimepath:prepend(deps.dap)
  vim.opt.runtimepath:prepend(H.root)
  local root = assert(real(H.root))
  local function load(name)
    assert(not package.loaded[name], "loaded before provenance check: " .. name)
    local mod = require(name)
    local file = api.nvim_get_runtime_file("lua/" .. name:gsub("%.", "/") .. ".lua", false)[1]
    assert(file and vim.startswith(real(file), root .. "/lua/"), "not from checkout: " .. name)
    return mod
  end
  local dap = require("dap")
  local loaded = debug.getinfo(dap.run, "S").source:sub(2)
  assert(real(loaded) == real(deps.dap .. "/lua/dap.lua"), "Unexpected dap: " .. loaded)
  assert(not next(dap.sessions()) and not dap.adapters["pwa-node"], "Expected a fresh nvim-dap")
  t.dap = dap
  if vim.env.RDBG_NO_HOOK ~= "1" then
    t.unhook = load("rdbg.jsdebug").install(dap)
  end
  local Session, Layout = load("rdbg.session"), load("rdbg.layout")
  local Source, Stack = load("rdbg.source"), load("rdbg.stack")
  local Variables, Output = load("rdbg.variables"), load("rdbg.output")

  local panels, queued = {}, false
  local function render()
    queued = false
    if not t.session then
      return
    end
    local ctx = t.session:context()
    for _, panel in pairs(panels) do
      if panel.win and panel.win ~= t.layout:win(panel.id) then
        panel:detach()
      end
    end
    for _, panel in pairs(panels) do
      local win = t.layout:win(panel.id)
      if win then
        if panel.win ~= win then
          panel:attach(win)
        end
        panel:render(ctx)
      end
    end
  end
  local function refresh()
    if not queued then
      queued = true
      vim.schedule(render)
    end
  end
  t.layout = Layout.new()
  t.session = Session.new({
    dap = dap,
    switchbuf = function(...)
      panels.source:switchbuf(...)
    end,
  })
  local opts = { session = t.session, layout = t.layout, refresh = refresh, dap = dap }
  for id, mod in pairs({ source = Source, stack = Stack, threads = Stack, locals = Variables, output = Output }) do
    panels[id] = mod.new(vim.tbl_extend("force", opts, { id = id }))
  end
  t.panels, t.render = panels, render
  t.changes = {}
  t.unsubscribe = t.session:subscribe(function(ctx, change)
    table.insert(t.changes, { change = change, phase = ctx.phase, sid = ctx.session_id })
    t.layout:update(ctx, change)
    refresh()
  end)
  t.unlayout = t.layout:subscribe(refresh)
end

local function lines(id)
  local win = t.layout:win(id)
  return win and api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false) or {}
end

local function has_line(id, ...)
  local pats = { ... }
  for _, line in ipairs(lines(id)) do
    local ok = true
    for _, p in ipairs(pats) do
      ok = ok and line:find(p, 1, true) ~= nil
    end
    if ok then
      return line
    end
  end
end

local function locals()
  local panel, out = t.panels.locals, {}
  if not panel.ready then
    return out
  end
  for line = 2, api.nvim_buf_line_count(panel.tree.buf) do
    local row = panel:row(line)
    if row then
      out[row.node.name] = row
    end
  end
  return out
end

-- Wait until session, Source, Stack and Locals agree on the selected frame.
local function settled(label, path, line, name)
  local ctx
  H.wait(label, function()
    ctx = t.session:context()
    local f = ctx.frame
    if not (ctx.phase == "paused" and f and f.line == line and real(f.source and f.source.path) == path) then
      return false
    end
    local win = t.layout:win("source")
    local panel = t.panels.locals
    return win
      and real(api.nvim_buf_get_name(api.nvim_win_get_buf(win))) == path
      and api.nvim_win_get_cursor(win)[1] == line
      and has_line("stack", " " .. name .. " ", fn.fnamemodify(path, ":t") .. ":" .. line)
      and panel.ready
      and panel.generation == ctx.generation
      and t.panels.stack.generation == ctx.generation
  end)
  return ctx
end

local function marks(group)
  local src = t.panels.source
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(src.buf, src.ns, 0, -1, { details = true })) do
    if m[4].line_hl_group == group then
      table.insert(out, m[2] + 1)
    end
  end
  return out
end

local function wait_stop(label, after, path, line, name)
  H.wait(label, function()
    return t.session:context().stop_id > after
  end)
  return settled(label, path, line, name)
end

local function scenario(kind, spec)
  local dap = t.dap
  local path, program = spec.source, spec.program
  local A = function(text)
    return anchor(path, text)
  end
  local brk, s1, s2 = A("BREAK HERE"), A("STEP 01"), A("STEP 02")
  local caller, after_call = A("CALLER"), A("AFTER CALL")
  local base = fn.fnamemodify(path, ":t")

  require("dap.breakpoints").clear()
  local buf = fn.bufadd(path)
  fn.bufload(buf)
  t.bufs[buf] = true
  require("dap.breakpoints").set({}, buf, brk)
  local before = vim.tbl_count(dap.sessions())
  assert(before == 0, "Leftover session before " .. kind)
  local explicit = vim.env.RDBG_NO_WORKSPACE ~= "1"
  dap.run({
    type = "pwa-node",
    request = "launch",
    name = "rdbg-live " .. kind,
    program = program,
    cwd = t.dir,
    -- Without __workspaceFolder js-debug's dapDebugServer resets rootPath, which
    -- empties outFiles and disables breakpoint prediction for source maps.
    __workspaceFolder = explicit and t.dir or nil,
    runtimeExecutable = deps.node,
    console = "internalConsole",
    sourceMaps = true,
    trace = vim.env.RDBG_JS_TRACE and { logFile = vim.env.RDBG_JS_TRACE } or nil,
    outFiles = explicit and { t.dir .. "/**/*.js" } or nil,
    resolveSourceMapLocations = explicit and { t.dir .. "/**" } or nil,
    skipFiles = { "<node_internals>/**" },
  })
  local parent = assert(dap.session(), "No js-debug session")
  t.owned[parent] = true
  note(
    "%s config: __workspaceFolder=%s outFiles=%s (%s)",
    kind,
    tostring(parent.config.__workspaceFolder),
    table.concat(parent.config.outFiles or {}, ","),
    explicit and "explicit" or (t.unhook and "rdbg.jsdebug" or "none")
  )

  -- Breakpoint in the source (.ts for TypeScript), reported through rdbg.session.
  local ctx = wait_stop(kind .. " breakpoint", 0, path, brk, "calculate")
  local child = ctx.session
  t.owned[child] = true
  assert(child ~= parent, "Expected js-debug to stop in a startDebugging child session")
  assert(child.parent == parent and parent.children[child.id] == child, "Child not linked to parent")
  assert(dap.session() == child and not dap.sessions()[child.id], "Child should be focused, not top-level")
  assert(ctx.reason == "breakpoint", "Stop reason: " .. tostring(ctx.reason))
  note(
    "%s: parent=%d(%s) child=%d(%s) focused=child stop=%s root=%s",
    kind,
    parent.id,
    parent.config.type,
    child.id,
    child.config.type,
    ctx.reason,
    tostring(ctx.root)
  )
  if vim.env.RDBG_FORCE_FAILURE then
    error("Forced failure at breakpoint in " .. t.dir)
  end
  local frames = t.session.stacks[ctx.thread_id]
  local names = {}
  for i, f in ipairs(frames) do
    names[i] = ("%s@%s:%s"):format(f.name, f.source and fn.fnamemodify(f.source.path or "?", ":t") or "-", f.line)
  end
  assert(frames[2] and frames[2].name == "main" and frames[2].line == caller, "Stack: " .. table.concat(names, " "))
  assert(real(frames[2].source.path) == path, "Caller source: " .. tostring(frames[2].source.path))
  note("%s stack: %s", kind, table.concat(names, " "))
  assert(#marks("RdbgPC") == 1 and marks("RdbgPC")[1] == brk, "PC mark")
  assert(has_line("stack", "➜ calculate ", base .. ":" .. brk), "Stack panel PC row")
  for i = 1, 3 do -- user frames resolve to the authored file, never the emitted JS
    assert(real(frames[i].source.path) == path, "Frame source: " .. tostring(frames[i].source.path))
  end
  local src_buf = api.nvim_win_get_buf(t.layout:win("source"))
  assert(src_buf == buf and vim.bo[src_buf].buftype == "", "Source pane must show the real file buffer")
  t.layout:show_view("threads")
  H.wait(kind .. " threads panel", function()
    -- js-debug names the thread after the child target ("main.js [pid]").
    return t.panels.threads.generation == t.session:context().generation
      and has_line("threads", "➜ │", " " .. ctx.thread_id .. " │", "stopped", child.config.name)
  end)
  local thread_line = has_line("threads", "➜ ")
  t.layout:show_view("stack")
  H.wait(kind .. " stack view back", function()
    return has_line("stack", "➜ calculate ", base .. ":" .. brk)
  end)
  note("%s threads: %s", kind, vim.trim(thread_line))

  -- Scopes and locals via the Locals panel (scope with presentationHint=locals).
  local scope_names = {}
  for _, scope in ipairs(ctx.frame.scopes or {}) do
    table.insert(scope_names, ("%s[%s]"):format(scope.name, tostring(scope.presentationHint)))
  end
  local vars
  H.wait(kind .. " locals", function()
    vars = locals()
    return vars.total and vars.delta and vars.record
  end)
  assert(vars.total.node.value == "40" and vars.delta.node.value == "2", "total/delta values")
  assert(vars.record.expandable, "record should be expandable")
  assert(has_line("locals", "total", "40"), "Locals buffer")
  local names_sorted = vim.tbl_keys(vars)
  table.sort(names_sorted)
  note("%s scopes: %s; locals: %s", kind, table.concat(scope_names, ", "), table.concat(names_sorted, ","))
  -- Rows can be replaced by a late re-render; expand the current row. Expansion
  -- state is keyed by logical path and survives into the next run (TS after JS).
  local kept = vars.record.expanded
  H.wait(kind .. " expand record", function()
    local v = locals()
    return v.record and (v.record.expanded or t.panels.locals:expand(v.record))
  end)
  H.wait(kind .. " record expansion", function()
    local v = locals()
    return v.origin and v.label and v.label.node.value:find("rdbg", 1, true)
  end)
  note("%s record expanded (%s): origin, label", kind, kept and "kept from previous run" or "via Locals:expand")

  -- Step over twice, source following in the mapped file.
  local stop = ctx.stop_id
  dap.step_over()
  ctx = wait_stop(kind .. " step 01", stop, path, s1, "calculate")
  H.wait(kind .. " sum", function()
    local v = locals()
    return v.sum and v.sum.node.value == "42"
  end)
  stop = ctx.stop_id
  dap.step_over()
  ctx = wait_stop(kind .. " step 02", stop, path, s2, "calculate")
  H.wait(kind .. " scaled", function()
    local v = locals()
    return v.scaled and v.scaled.node.value == "84"
  end)

  -- Select the caller through the Stack panel: inspection only, PC unchanged.
  local row
  for line = 1, api.nvim_buf_line_count(t.panels.stack.buf) do
    local r = t.panels.stack:row(line)
    if r and r.data.kind == "frame" and lines("stack")[line]:find("main ", 1, true) and lines("stack")[line]:find(base .. ":" .. caller, 1, true) then
      row = r
    end
  end
  assert(row, "No caller row in stack panel")
  assert(t.panels.stack:open(row))
  ctx = settled(kind .. " caller selection", path, caller, "main")
  assert(ctx.stopped_frame.line == s2 and ctx.stop_id == stop + 1, "Selection must not change execution")
  assert(vim.deep_equal(marks("RdbgPC"), { s2 }) and vim.deep_equal(marks("RdbgSelected"), { caller }), "PC/selected")
  H.wait(kind .. " caller locals", function()
    local v = locals()
    return v.base and v.base.node.value == "40" and not v.total
  end)
  assert(t.session:return_to_pc())
  settled(kind .. " return to pc", path, s2, "calculate")

  -- Step out lands back in main within the mapped source.
  stop = t.session:context().stop_id
  dap.step_out()
  H.wait(kind .. " step out", function()
    local c = t.session:context()
    return c.stop_id > stop and c.frame and c.frame.name == "main"
  end)
  ctx = t.session:context()
  assert(ctx.frame.line == caller or ctx.frame.line == after_call, "Step out line " .. ctx.frame.line)
  settled(kind .. " step out", path, ctx.frame.line, "main")
  note("%s: step over %d->%d->%d, caller select %d, step out -> %d", kind, brk, s1, s2, caller, ctx.frame.line)

  -- Run to completion; observe child/parent shutdown and program output.
  dap.continue()
  H.wait(kind .. " sessions closed", function()
    return child.closed and parent.closed and not next(dap.sessions())
  end, 20000)
  H.wait(kind .. " final phase", function()
    local c = t.session:context()
    return c.phase == "exited" or c.phase == "disconnected"
  end)
  local final = t.session:context()
  local out = t.panels.output:buffer(child)
  local text = out and table.concat(api.nvim_buf_get_lines(out, 0, -1, false), "\n") or ""
  assert(text:find("rdbg result: 124", 1, true), "Program output missing from child log: " .. text)
  local seen = {}
  for _, c in ipairs(t.changes) do
    if c.change == "session" or c.change == "phase" then
      table.insert(seen, ("%s:%s@%s"):format(c.change, c.phase, tostring(c.sid)))
    end
  end
  t.changes = {}
  note(
    "%s: final phase=%s exit=%s output ok; session/phase trail: %s",
    kind,
    final.phase,
    tostring(final.exit_code),
    table.concat(seen, " ")
  )
end

local function cleanup()
  local dap = t.dap
  if dap then
    local all = {}
    for s in pairs(t.owned) do
      table.insert(all, s)
    end
    for _, s in ipairs(all) do
      if not s.closed then
        pcall(s.disconnect, s, { terminateDebuggee = true })
      end
    end
    vim.wait(5000, function()
      return vim.iter(all):all(function(s)
        return s.closed
      end)
    end, 10)
    for _, s in ipairs(all) do
      if not s.closed then
        pcall(s.close, s)
      end
    end
    dap.adapters["pwa-node"] = nil
    pcall(require("dap.breakpoints").clear)
    if t.unhook then
      t.unhook()
    end
  end
  if t.unsubscribe then
    t.unsubscribe()
    t.unlayout()
  end
  for _, panel in pairs(t.panels or {}) do
    pcall(panel.dispose, panel)
  end
  if t.session then
    t.session:dispose()
  end
  if t.layout then
    pcall(t.layout.dispose, t.layout)
  end
  for buf in pairs(t.bufs) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
  -- Anything still below this nvim was spawned for this test.
  local left = {}
  vim.wait(3000, function()
    left = descendants()
    return #left == 0
  end, 50)
  for _, pid in ipairs(left) do
    uv.kill(tonumber(pid), "sigkill")
  end
  return left
end

local function main()
  for k, v in pairs(deps) do
    if k ~= "tsc" then
      assert(v ~= "" and (fn.filereadable(v) == 1 or fn.isdirectory(v) == 1), ("Missing %s: %s"):format(k, v))
    end
  end
  assert(fn.isdirectory(H.root .. "/.git") == 1 or fn.filereadable(H.root .. "/.git") == 1, "Not a checkout")
  assert(real(H.root .. "/lua/rdbg/session.lua"), "Checkout lacks rdbg")
  -- Isolated state/cache/tmp (dap.log, js-debug storage, debuggee temp files).
  for _, key in ipairs({ "XDG_STATE_HOME", "XDG_CACHE_HOME", "TMPDIR" }) do
    local d = t.dir .. "/" .. key:lower()
    assert(fn.mkdir(d, "p", 448) == 1)
    vim.env[key] = d
  end
  assert(vim.startswith(fn.stdpath("log"), t.dir .. "/"), "dap log not isolated")
  local node_version = vim.system({ deps.node, "--version" }, { text = true }):wait(10000).stdout
  note("node %s js-debug %s", vim.trim(node_version or "?"), deps.js_debug)

  compose()
  local dap = t.dap
  dap.set_log_level(vim.env.RDBG_DAP_LOG or "INFO")
  local port_args = { deps.js_debug, "${port}", "127.0.0.1" }
  -- Same shape as LazyVim's typescript extra; children reuse this server.
  local server = {
    type = "server",
    host = "127.0.0.1",
    port = "${port}",
    executable = { command = deps.node, args = port_args, detached = false },
  }
  dap.adapters["pwa-node"] = server

  local js = t.dir .. "/js/main.js"
  fn.mkdir(t.dir .. "/js", "p")
  fn.writefile(vim.split(JS, "\n", { trimempty = true }), js)
  scenario("js", { source = real(js), program = real(js) })

  if not deps.tsc then
    local msg = "TypeScript UNTESTED: no local tsc (set RDBG_TSC=/path/to/typescript/bin/tsc)"
    note(msg)
    assert(not vim.env.RDBG_REQUIRE_TS, msg)
    return
  end
  local ts_dir = t.dir .. "/ts"
  fn.mkdir(ts_dir .. "/src", "p")
  local ts = ts_dir .. "/src/main.ts"
  fn.writefile(vim.split(TS, "\n", { trimempty = true }), ts)
  local build = vim
    .system({
      deps.node,
      deps.tsc,
      "--sourceMap",
      "--strict",
      "--target",
      "es2020",
      "--module",
      "commonjs",
      "--outDir",
      ts_dir .. "/out",
      "--rootDir",
      ts_dir .. "/src",
      ts,
    }, { text = true, cwd = ts_dir })
    :wait(60000)
  assert(build.code == 0, "tsc failed: " .. (build.stdout or "") .. (build.stderr or ""))
  local out_js = real(ts_dir .. "/out/main.js")
  assert(out_js and real(ts_dir .. "/out/main.js.map"), "tsc emitted no source map")
  local version = vim.system({ deps.node, deps.tsc, "--version" }, { text = true }):wait(10000).stdout
  local ts_line, js_line = anchor(ts, "BREAK HERE"), anchor(out_js, "BREAK HERE")
  assert(ts_line ~= js_line, "Fixture must map distinct TS/JS lines")
  note("%s (%s): BREAK HERE main.ts:%d <- main.js:%d", vim.trim(version or "tsc"), deps.tsc, ts_line, js_line)
  scenario("ts", { source = real(ts), program = out_js })
end

-- Short base: js-debug puts inspector sockets under TMPDIR, and macOS limits
-- socket paths to 104 bytes (the default $TMPDIR/nvim.* tree is too long).
local base = fn.isdirectory("/tmp") == 1 and "/tmp" or uv.os_tmpdir()
local dir = assert(uv.fs_mkdtemp(base .. "/rdbg-node-XXXXXX"))
t.dir, t.owned, t.bufs = assert(real(dir)), {}, {}
local env =
  { XDG_STATE_HOME = vim.env.XDG_STATE_HOME, XDG_CACHE_HOME = vim.env.XDG_CACHE_HOME, TMPDIR = vim.env.TMPDIR }
local ok, err = xpcall(main, debug.traceback)
if not ok and t.dap then
  -- Isolated dap.log is deleted with the temp dir; surface its tail first.
  local log = fn.stdpath("log") .. "/dap.log"
  if fn.filereadable(log) == 1 then
    local tail = fn.readfile(log, "", -40)
    io.stderr:write("dap.log tail:\n" .. table.concat(tail, "\n") .. "\n")
  end
end
local clean, left = pcall(cleanup)
for k, v in pairs(env) do
  vim.env[k] = v
end
local removed = fn.delete(dir, "rf") == 0
if not ok then
  io.stderr:write(err .. "\n")
end
if not clean then
  io.stderr:write("cleanup failed: " .. tostring(left) .. "\n")
elseif #left > 0 then
  io.stderr:write("killed leftover processes: " .. table.concat(left, " ") .. "\n")
end
if not removed then
  io.stderr:write("could not remove " .. dir .. "\n")
end
if not (ok and clean and #left == 0 and removed) then
  os.exit(1)
end
print("rdbg-live node: ok, cleaned up")
