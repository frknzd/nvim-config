-- Run in a dedicated Neovim process. Setup the workspace inside H.run, before t:launch().
local H = {}
local fn = vim.fn
local here = fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
H.root = fn.fnamemodify(here, ":h:h")

function H.wait(label, predicate, ms)
  assert(vim.wait(ms or 15000, predicate, 5), "Timed out waiting for " .. label)
end

local function prepare(t)
  local data = fn.stdpath("data")
  local plugin = vim.env.RDBG_DAP or data .. "/lazy/nvim-dap"
  t.codelldb = vim.env.RDBG_CODELLDB or data .. "/mason/bin/codelldb"
  assert(fn.filereadable(plugin .. "/lua/dap.lua") == 1, "Set RDBG_DAP to the nvim-dap directory")
  assert(fn.executable(t.codelldb) == 1, "Set RDBG_CODELLDB to the codelldb executable")
  vim.opt.runtimepath:prepend(plugin)
  vim.opt.runtimepath:prepend(H.root)
  t.dap = require("dap")
  local loaded = debug.getinfo(t.dap.run, "S").source:sub(2)
  assert(vim.uv.fs_realpath(loaded) == vim.uv.fs_realpath(plugin .. "/lua/dap.lua"), "Unexpected dap: " .. loaded)

  t.source = t.dir .. "/fixture.rs"
  t.program = t.dir .. "/fixture"
  assert(vim.uv.fs_copyfile(here .. "/fixture.rs", t.source))
  local build = vim
    .system({ "rustc", "-g", "-C", "opt-level=0", t.source, "-o", t.program }, { cwd = t.dir })
    :wait(60000)
  assert(build.code == 0 and build.signal == 0, "rustc failed: " .. build.stderr)
end

function H:line(text)
  local found
  for i, line in ipairs(fn.readfile(self.source)) do
    if line:find(text, 1, true) then
      assert(not found, "Ambiguous fixture anchor: " .. text)
      found = i
    end
  end
  return assert(found, "Missing fixture anchor: " .. text)
end

function H:launch(anchor, overrides)
  local dap = self.dap
  assert(not self.session and not next(dap.sessions()), "Expected a fresh test process")
  local line = self:line(anchor or "BREAK HERE")
  self.buf = fn.bufadd(self.source)
  fn.bufload(self.buf)
  require("dap.breakpoints").set({}, self.buf, line)

  -- nvim-dap allocates an ephemeral port and owns the adapter process until session close.
  local key = "rdbg-live"
  assert(not dap.adapters[key] and not dap.listeners.after.event_exited[key])
  self.key = key
  dap.adapters[key] = {
    type = "server",
    host = "127.0.0.1",
    port = "${port}",
    executable = { command = self.codelldb, args = { "--port", "${port}" }, detached = false },
  }
  dap.listeners.after.event_exited[key] = function(session, body)
    if session == self.session then
      self.exit_code = body.exitCode
    end
  end
  dap.run(vim.tbl_extend("keep", {
    type = key,
    name = key,
    request = "launch",
    program = self.program,
    cwd = self.dir,
  }, overrides or {}, { terminal = "console" }))
  self.session = assert(dap.session(), "No CodeLLDB session")
  H.wait("fixture breakpoint", function()
    local frame = self.session.current_frame
    return frame and frame.line == line and frame.source and frame.source.path == self.source
  end)
  return self.session
end

local function cleanup(t)
  if t.key then
    local s = t.session or t.dap.session()
    if s and s.config.type == t.key and not s.closed then
      local sent = pcall(s.disconnect, s, { terminateDebuggee = true })
      local closed = sent and vim.wait(4000, function()
        return s.closed
      end, 10)
      if not closed then
        s:close()
      end
    end
    t.dap.listeners.after.event_exited[t.key] = nil
    t.dap.adapters[t.key] = nil
  end
  if t.buf and vim.api.nvim_buf_is_valid(t.buf) then
    vim.api.nvim_buf_delete(t.buf, { force = true })
  end
end

function H.run(scenario)
  local dir = assert(vim.uv.fs_mkdtemp(fn.tempname() .. "-rdbg-XXXXXX"))
  local t = setmetatable({ dir = assert(vim.uv.fs_realpath(dir)) }, { __index = H })
  local ok, err = xpcall(function()
    prepare(t)
    scenario(t)
  end, debug.traceback)
  local clean, failure = pcall(cleanup, t)
  assert(fn.delete(dir, "rf") == 0, "Could not remove " .. dir)
  assert(clean, failure)
  assert(ok, err)
end

return H
