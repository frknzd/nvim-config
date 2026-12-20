-- Composition root (CONTRACT "Composition"). Requiring is side-effect free.
-- Only cutover calls setup in production; tests and live smoke runs opt in:
--
--   local rdbg = require("rdbg")
--   local h = rdbg.setup({
--     dap = dap,              -- default require("dap") at setup
--     options = {},           -- rdbg.options (layout proportions/thresholds)
--     install_keys = false,   -- true: keys:install() global F-keys/<leader>d maps
--     breakpoints = nil,      -- dap.breakpoints injection (tests)
--     repl = nil,             -- dap.repl injection (tests)
--     navigate = nil, notify = nil, -- forwarded to rdbg.keys
--     factories = nil,        -- { [view] = fn(opts) -> panel } overrides (tests)
--   })
--   rdbg.toggle(); rdbg.hide(); rdbg.dispatch(id, target?); rdbg.teardown()
--   rdbg.keys(opts)  -- lazy.nvim-style specs; the first press runs setup(opts)
--
-- setup returns the handle (also rdbg.handle()) for tests and live harnesses:
-- session, layout, panels, actions, keys, controls, controller, sync, plus
-- h.dispatch(id, target?) and h.settle(ms?) waiting for refresh completion.
local api = vim.api
local M = {}
local instance

local links = {
  TabActive = "WinBar",
  TabInactive = "WinBarNC",
  Hint = "WinBarNC",
  Source = "CursorLine",
  Separator = "WinSeparator",
  CursorLine = "CursorLine",
  PC = "DiagnosticWarn",
  FrameSelected = "DiagnosticOk",
  Dim = "Comment",
  Header = "Title",
  Status = "StatusLine",
  Changed = "DiffChange",
  Type = "Type",
  Selected = "Visual",
  BreakpointEnabled = "debugBreakpoint",
  BreakpointDisabled = "Comment",
  BreakpointPending = "DiagnosticWarn",
  BreakpointRejected = "DiagnosticError",
  Exit = "DiagnosticInfo",
  Error = "DiagnosticError",
}

local function highlights()
  for name, target in pairs(links) do
    api.nvim_set_hl(0, "Rdbg" .. name, { link = target, default = true })
  end
end

local Handle = {}
Handle.__index = Handle

function Handle:dispatch(id, target)
  if self.disposed or not self.actions then
    return false, "Debugger workspace closed"
  end
  return self.actions:dispatch(id, target)
end

-- Wait until every scheduled callback queued so far (replies, refreshes) ran
-- and no flush is pending. Returns false on timeout.
function Handle:settle(ms)
  local deadline = vim.uv.hrtime() + (ms or 1000) * 1e6
  repeat
    local marker
    vim.schedule(function()
      marker = true
    end)
    if not vim.wait(math.max(1, (deadline - vim.uv.hrtime()) / 1e6), function()
      return marker
    end, 1) then
      return false
    end
  until not self.controller or self.disposed or self.controller:idle()
  return true
end

-- Dispose subscriptions, bindings, controls, panels, layout and session,
-- whatever was constructed. Idempotent; reports the first failure after
-- attempting every step.
function Handle:dispose()
  if self.disposed then
    return
  end
  self.disposed = true
  local errors = {}
  local function step(obj, method)
    if obj then
      local ok, err = pcall(obj[method], obj)
      if not ok then
        table.insert(errors, method .. ": " .. tostring(err))
      end
    end
  end
  if self.augroup then
    pcall(api.nvim_del_augroup_by_id, self.augroup)
  end
  step(self.actions, "dispose")
  step(self.controller, "stop")
  step(self.keys, "dispose")
  step(self.controls, "dispose")
  step(self.sync, "dispose")
  step(self.layout, "hide")
  step(self.controller, "dispose")
  local owned = self.controller and self.controller.panels or {}
  for id, panel in pairs(self.panels) do
    if owned[id] ~= panel then
      step(panel, "dispose")
    end
  end
  step(self.layout, "dispose")
  step(self.session, "dispose")
  if #errors > 0 then
    error("rdbg.teardown: " .. table.concat(errors, "; "), 0)
  end
end

local function build(h, opts)
  local dap = h.dap
  local panels = h.panels
  local factories = opts.factories or {}
  h.layout = require("rdbg.layout").new({ options = opts.options })
  local layout = h.layout
  -- Session hooks resolve panels lazily; adapter installs/restores the dap defaults.
  h.session = require("rdbg.session").new({
    dap = dap,
    switchbuf = function(...)
      if panels.source then
        panels.source:switchbuf(...)
      end
    end,
    terminal_win_cmd = function(config)
      if panels.output then
        return panels.output:terminal_win_cmd(config)
      end
      return api.nvim_create_buf(false, true)
    end,
  })
  local session = h.session
  local provider = {}
  h.controller = require("rdbg.controller").new({
    session = session,
    layout = layout,
    provider = provider,
    after = function(ctx, full, fresh)
      if h.sync then
        h.sync:render(ctx)
      end
      if panels.breakpoints and (full or fresh.assembly or fresh.breakpoints) then
        panels.breakpoints:decorate()
      end
      if h.keys then
        h.keys:reconcile()
      end
      if h.controls and not h.controls.disposed then
        h.controls:_sync()
      end
    end,
  })
  local controller = h.controller
  local function refresh()
    controller:refresh()
  end
  local function make(id, module, extra)
    local args = { id = id, session = session, layout = layout, refresh = refresh, dap = dap }
    for k, v in pairs(extra or {}) do
      args[k] = v
    end
    local factory = factories[id] or require("rdbg." .. module).new
    -- Record before validating so a rejected panel is still disposed.
    local panel = factory(args)
    if type(panel) == "table" and type(panel.dispose) == "function" and not panels[id] then
      panels[id] = panel
    end
    controller:add(panel)
  end
  make("source", "source")
  make("assembly", "disassembly")
  make("locals", "variables", { provider = provider })
  make("registers", "variables", { provider = provider })
  make("watch", "watches", { provider = provider })
  make("memory", "memory")
  make("stack", "stack")
  make("threads", "stack")
  make("breakpoints", "breakpoints", {
    breakpoints = opts.breakpoints,
    assembly = panels.assembly,
    jump_source = function(buf, line)
      return M._jump_source(h, buf, line)
    end,
  })
  make("output", "output")
  make("repl", "output", { repl = opts.repl })
  h.sync = require("rdbg.sync").new({
    session = session,
    layout = layout,
    source = panels.source,
    assembly = panels.assembly,
    refresh = refresh,
  })
  local Keys = require("rdbg.keys")
  h.actions = require("rdbg.actions").new({
    session = session,
    layout = layout,
    panels = panels,
    dap = dap,
    keys = Keys.display(),
  })
  h.keys = Keys.new({
    actions = h.actions,
    layout = layout,
    session = session,
    panels = panels,
    sync = h.sync,
    navigate = opts.navigate,
    notify = opts.notify,
    controls = function()
      return h.controls
    end,
  })
  h.controls =
    require("rdbg.controls").new({ actions = h.actions, layout = layout, panels = panels, session = session })
  h.augroup = api.nvim_create_augroup("RdbgWorkspace", { clear = true })
  highlights()
  api.nvim_create_autocmd("ColorScheme", { group = h.augroup, callback = highlights })
  if opts.install_keys then
    h.keys:install()
  end
  controller:start()
end

-- Breakpoint rows open their file in the editable Source view.
function M._jump_source(h, buf, line)
  if h.disposed or not api.nvim_buf_is_valid(buf) then
    return false, "Buffer is no longer available"
  end
  h.layout:show_view("source")
  h.controller:flush()
  local source = h.panels.source
  local path = vim.uv.fs_realpath(api.nvim_buf_get_name(buf)) or api.nvim_buf_get_name(buf)
  if not source:jump({ path = path, line = line }) then
    return false, "Could not open " .. vim.fn.fnamemodify(path, ":~:.")
  end
  return true
end

function M.setup(opts)
  if instance and not instance.disposed then
    return instance
  end
  opts = opts or {}
  local h = setmetatable({ panels = {}, opts = opts }, Handle)
  h.dap = opts.dap or require("dap")
  local ok, err = xpcall(build, debug.traceback, h, opts)
  if not ok then
    pcall(h.dispose, h)
    error(err, 0)
  end
  instance = h
  return h
end

function M.handle()
  return instance and not instance.disposed and instance or nil
end

function M.dispatch(id, target)
  if not M.handle() then
    return false, "Debugger workspace is not set up"
  end
  return instance:dispatch(id, target)
end

function M.toggle()
  return M.dispatch("workspace.toggle")
end

function M.hide()
  return M.dispatch("workspace.hide")
end

function M.teardown()
  local h = instance
  instance = nil
  if h then
    h:dispose()
  end
end

-- Lazy key entrypoints: same lhs/modes/descriptions as rdbg.keys, but nothing
-- is constructed until the first press.
function M.keys(opts)
  local specs = require("rdbg.keys").new({ actions = {}, layout = {}, register = false }):specs()
  for _, spec in ipairs(specs) do
    local lhs, mode = spec[1], spec.mode
    spec[2] = function()
      local h = M.setup(opts)
      for _, live in ipairs(h.keys:specs()) do
        if live[1] == lhs and live.mode == mode then
          return live[2]()
        end
      end
    end
  end
  return specs
end

return M
