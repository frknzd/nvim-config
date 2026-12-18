-- Action registry plus core execution actions (CONTRACT "Actions and chrome").
-- No mappings, autocmds or dap hooks are installed; requiring is side-effect free.
--
--   local registry = require("rdbg.actions").new({
--     session = session, layout = layout, panels = panels, dap = dap,
--     keys = { continue = { "<F5>" } }, -- optional per-id display key override
--     core = true,                       -- false skips the core actions below
--   })
--   registry:register(action)            -- error on duplicate/invalid id
--   registry:list()                      -- RdbgAction copies, registration order
--   registry:dispatch(id, target?)       -- ok, reason?
--   registry:status(id, target?)         -- enabled, reason? (palette/footer, no run)
--   registry:target()                    -- capture focus before opening a palette
--
-- Core ids, in order: continue, pause, terminate, step_over, step_into, step_out,
-- run_to_cursor, breakpoint.toggle, breakpoint.clear (see M.core_ids).
--
-- Target input (all optional; missing parts come from the focused window):
--   { view?, win?, line? (1-based), col? (0-based byte), row?, buf?, pane? }
-- Resolved target passed to enabled(ctx, t) / run(ctx, t):
--   { view?, win?, buf?, line?, col?, row?, panel?, pane?, source?, inactive?, clicked? }
--   source = { buf, line, col, path } only for a real file buffer shown in the
--   Source view or in an ordinary editing window (never a scratch tool row).
--   inactive = true when { win, view } names a tab that is not the window's
--   current view (layout label click) or a view without a visible window.
-- Extra action fields:
--   needs = nil | "view" | "row"  require an active debug view / a row there
--   inactive = true               accept inactive targets (only view.<id>)
--   run may return false, reason to report failure.
--
-- Extension for .13/.14 (keys, palette, workspace, REPL, navigation, rows):
--   for _, view in ipairs(require("rdbg.types").views) do
--     registry:register({ id = "view." .. view, label = view, inactive = true,
--       run = function() layout:show_view(view) end })
--   end
--   registry:register(Actions.row_action({ id = "row.expand", label = "Expand",
--     views = { "locals", "watch", "registers" }, method = "expand" }))
--   -- keys:   vim.keymap.set("n", "<F10>", function() registry:dispatch("step_over") end)
--   -- mouse:  registry:dispatch("row.expand", { win = clicked_win, line = l, col = c })
--   -- label:  registry:dispatch("view.locals", { win = clicked_win, view = "locals" })
local api = vim.api
local M = {}
local Registry = {}
Registry.__index = Registry

M.core_ids = {
  "continue",
  "pause",
  "terminate",
  "step_over",
  "step_into",
  "step_out",
  "run_to_cursor",
  "breakpoint.toggle",
  "breakpoint.clear",
}

local default_keys = {
  continue = { "<F5>" },
  pause = { "<F6>" },
  terminate = { "<S-F5>" },
  step_over = { "<F10>" },
  step_into = { "<F11>" },
  step_out = { "<S-F11>" },
  run_to_cursor = { "<C-F10>" },
  ["breakpoint.toggle"] = { "<F9>" },
  ["breakpoint.clear"] = {},
}

local function canonical(path)
  return vim.uv.fs_realpath(path) or vim.fs.normalize(path, { expand_env = false })
end

-- Only an ordinary, loaded, named file buffer is a source target.
local function file_buffer(buf)
  return api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and api.nvim_buf_get_name(buf) ~= ""
end

local function copy(action)
  local result = {}
  for k, v in pairs(action) do
    result[k] = v
  end
  result.keys = vim.deepcopy(action.keys)
  return result
end

function Registry:register(action)
  assert(not self.disposed, "rdbg.actions: registry disposed")
  if type(action) ~= "table" or type(action.id) ~= "string" or action.id == "" then
    error("rdbg.actions: action needs a string id", 2)
  end
  if self.index[action.id] then
    error("rdbg.actions: duplicate action id " .. action.id, 2)
  end
  if type(action.label) ~= "string" or type(action.run) ~= "function" then
    error("rdbg.actions: " .. action.id .. " needs label and run", 2)
  end
  if action.enabled ~= nil and type(action.enabled) ~= "function" then
    error("rdbg.actions: " .. action.id .. " enabled must be a function", 2)
  end
  if action.needs ~= nil and action.needs ~= "view" and action.needs ~= "row" then
    error("rdbg.actions: " .. action.id .. " needs must be 'view' or 'row'", 2)
  end
  local stored = copy(action)
  stored.keys = stored.keys or {}
  self.index[stored.id] = stored
  table.insert(self.order, stored)
  return stored
end

function Registry:get(id)
  local action = self.index[id]
  return action and copy(action)
end

function Registry:list()
  local result = {}
  for i, action in ipairs(self.order) do
    result[i] = copy(action)
  end
  return result
end

-- Re-resolve view, window, buffer and stable row id now. Returns nil, reason
-- for anything that no longer matches what the caller saw.
function Registry:resolve(input)
  input = input or {}
  local layout = self.layout
  local t = { pane = input.pane }
  if input.view ~= nil and not self.views[input.view] then
    return nil, "Unknown view: " .. tostring(input.view)
  end
  local win = input.win
  if win ~= nil then
    if type(win) ~= "number" or not api.nvim_win_is_valid(win) then
      return nil, "Window is no longer available"
    end
    local actual = layout:view(win)
    if input.view and input.view ~= actual then
      -- Label click for an inactive tab: no cursor, row or source applies.
      if input.row or input.line then
        return nil, "View is no longer shown in that window"
      end
      t.view, t.inactive, t.clicked = input.view, true, win
      return t
    end
    t.view, t.win = actual, win
  elseif input.view then
    t.view, t.win = input.view, layout:win(input.view)
    if not t.win then
      if input.row or input.line then
        return nil, "View is not visible"
      end
      t.inactive = true
      return t
    end
  else
    t.win = api.nvim_get_current_win()
    t.view = layout:view(t.win)
  end

  local buf = api.nvim_win_get_buf(t.win)
  if input.buf and input.buf ~= buf then
    return nil, "Window content changed"
  end
  t.buf = buf
  local cursor = api.nvim_win_get_cursor(t.win)
  local line = input.line or (input.row and input.row.line)
  local col = input.col or (line and 0 or cursor[2])
  line = line or cursor[1]
  if type(line) ~= "number" or line < 1 or line > api.nvim_buf_line_count(buf) then
    return nil, "Line is no longer available"
  end
  t.line, t.col = line, col

  if (t.view == nil or t.view == "source") and file_buffer(buf) then
    local path = canonical(api.nvim_buf_get_name(buf))
    t.source = { buf = buf, line = line, col = col, path = path }
    if t.view == "source" then
      -- Same id shape as source.lua rows, but from the buffer actually shown.
      t.row = { id = path .. ":" .. line, location = { path = path, line = line, column = col + 1 } }
    end
  elseif t.view then
    local panel = self.panels[t.view]
    t.panel = panel
    if panel and panel.row_at then
      t.row = panel:row_at(line, col)
    elseif panel and panel.row then
      t.row = panel:row(line)
    end
  end
  if t.view == "source" then
    t.panel = self.panels.source
  end
  if input.row and (not t.row or t.row.id ~= input.row.id) then
    return nil, "Selection changed; try again"
  end
  return t
end

-- Snapshot of the focused target (for palettes or deferred dispatch).
function Registry:target()
  local t = self:resolve()
  if not t then
    return {}
  end
  return { win = t.win, view = t.view, buf = t.buf, line = t.line, col = t.col, row = t.row }
end

local function check(action, ctx, t)
  if t.inactive and not action.inactive then
    return false, "View is not visible"
  end
  if action.needs and (not t.view or not t.win) then
    return false, "Focus a debugger view first"
  end
  if action.needs == "row" and not t.row then
    return false, "No row at cursor"
  end
  if action.enabled then
    local ok, enabled, reason = pcall(action.enabled, ctx, t)
    if not ok then
      return false, "Action check failed: " .. tostring(enabled)
    end
    if not enabled then
      return false, reason or (action.label .. " is unavailable")
    end
  end
  return true
end

function Registry:status(id, input)
  local action = self.index[id]
  if self.disposed or not action then
    return false, self.disposed and "Debugger workspace closed" or ("Unknown action: " .. tostring(id))
  end
  local t, reason = self:resolve(input)
  if not t then
    return false, reason
  end
  return check(action, self.session:context(), t)
end

function Registry:dispatch(id, input)
  local action = self.index[id]
  if self.disposed or not action then
    return false, self.disposed and "Debugger workspace closed" or ("Unknown action: " .. tostring(id))
  end
  local t, reason = self:resolve(input)
  if not t then
    return false, reason
  end
  local ctx = self.session:context()
  local ok
  ok, reason = check(action, ctx, t)
  if not ok then
    return false, reason
  end
  local done, result, why = xpcall(action.run, debug.traceback, ctx, t)
  if not done then
    return false, action.label .. " failed: " .. tostring(result):match("^[^\n]*")
  end
  if result == false then
    return false, why or (action.label .. " failed")
  end
  return true
end

function Registry:dispose()
  self.disposed = true
end

-- Builds a row handler that delegates to panels[view][method](panel, row).
-- spec: { id, label, hint?, keys?, views = { ... }, method, enabled? }
function M.row_action(spec)
  local allowed = {}
  for _, view in ipairs(spec.views) do
    allowed[view] = true
  end
  return {
    id = spec.id,
    label = spec.label,
    hint = spec.hint,
    keys = spec.keys,
    needs = "row",
    enabled = function(ctx, t)
      if not allowed[t.view] or not t.panel or type(t.panel[spec.method]) ~= "function" then
        return false, spec.label .. " is not available in this view"
      end
      if spec.enabled then
        return spec.enabled(ctx, t)
      end
      return true
    end,
    run = function(_, t)
      return t.panel[spec.method](t.panel, t.row)
    end,
  }
end

-- Core execution actions -------------------------------------------------

local function temporary(dap)
  -- Pinned dap.run_to_cursor owns all source breakpoints until it restores them.
  return rawget(dap.listeners.before.event_stopped, "dap.run_to_cursor") ~= nil
end

local function live(dap, ctx)
  local s = ctx.session
  if not s or s ~= dap.session() or s.closed then
    return nil, "No debug session"
  end
  return s
end

local phases = {
  starting = "Debug session is starting",
  running = "Program is running",
}

-- Pinned _step clears stopped_thread_id before sending, so a second step
-- before the next stop is rejected instead of picking another thread.
local function paused(dap, ctx)
  local s, reason = live(dap, ctx)
  if not s then
    return nil, reason
  end
  if ctx.phase ~= "paused" or not s.stopped_thread_id then
    return nil, phases[ctx.phase] or "Program is running"
  end
  return s
end

local function step(self, method, label, contextual)
  return {
    label = label,
    enabled = function(ctx, t)
      local s, reason = paused(self.dap, ctx)
      if not s then
        return false, reason
      end
      if contextual and t.view == "assembly" and not ctx.capabilities.supportsSteppingGranularity then
        return false, "Adapter does not support instruction stepping"
      end
      return true
    end,
    run = function(_, t)
      -- Always explicit: never inherit dap.defaults[type].stepping_granularity.
      local instruction = contextual and t.view == "assembly"
      self.dap[method]({ granularity = instruction and "instruction" or "statement" })
    end,
  }
end

local function breakpoints(self)
  local panel = self.panels.breakpoints
  if not panel then
    return nil, "Breakpoints are unavailable"
  end
  if temporary(self.dap) then
    return nil, "Run to cursor is using temporary breakpoints"
  end
  return panel
end

local function core(self)
  local dap = self.dap
  local actions = {
    continue = {
      label = "Start / Continue",
      hint = "continue",
      enabled = function(ctx)
        if ctx.session then
          local s, reason = paused(dap, ctx)
          return s ~= nil, reason
        end
        if dap.session() then
          return false, "Another debug session is active"
        end
        return true
      end,
      run = function()
        dap.continue()
      end,
    },
    pause = {
      label = "Pause",
      hint = "pause",
      enabled = function(ctx)
        local s, reason = live(dap, ctx)
        if not s then
          return false, reason
        end
        if ctx.phase ~= "running" or s.stopped_thread_id then
          return false, ctx.phase == "starting" and phases.starting or "Program is not running"
        end
        return true
      end,
      run = function()
        -- Let dap select a thread; only a stopped event changes the workspace.
        dap.pause()
      end,
    },
    terminate = {
      label = "Terminate",
      hint = "stop",
      enabled = function(ctx)
        local s, reason = live(dap, ctx)
        return s ~= nil, reason
      end,
      run = function()
        dap.terminate()
      end,
    },
    step_over = step(self, "step_over", "Step over", true),
    step_into = step(self, "step_into", "Step into", true),
    step_out = step(self, "step_out", "Step out", false),
    run_to_cursor = {
      label = "Run to cursor",
      hint = "run to",
      enabled = function(ctx, t)
        local s, reason = paused(dap, ctx)
        if not s then
          return false, reason
        end
        if t.view == "assembly" then
          return false, "Run to cursor is only available in Source"
        end
        if not t.source then
          return false, "Place the cursor on a source line"
        end
        if temporary(dap) then
          return false, "Run to cursor is already pending"
        end
        return true
      end,
      run = function(_, t)
        -- Native run_to_cursor reads the current buffer and cursor line.
        api.nvim_win_call(t.win, function()
          local view = vim.fn.winsaveview()
          api.nvim_win_set_cursor(0, { t.source.line, t.source.col })
          local ok, err = pcall(dap.run_to_cursor)
          vim.fn.winrestview(view)
          if not ok then
            error(err)
          end
        end)
      end,
    },
    ["breakpoint.toggle"] = {
      label = "Toggle breakpoint",
      hint = "break",
      enabled = function(ctx, t)
        local panel, reason = breakpoints(self)
        if not panel then
          return false, reason
        end
        if t.view == "assembly" then
          if not (t.row and t.row.address and t.row.data and t.row.data.kind == "instruction") then
            return false, "Select an instruction"
          end
          if not live(dap, ctx) or ctx.phase ~= "paused" then
            return false, "Pause before editing instruction breakpoints"
          end
          if not ctx.capabilities.supportsInstructionBreakpoints then
            return false, "Adapter does not support instruction breakpoints"
          end
          return true
        end
        if not t.source then
          return false, "Breakpoints need a source line or instruction"
        end
        return true
      end,
      run = function(_, t)
        local panel = self.panels.breakpoints
        if t.view == "assembly" then
          return panel:toggle_instruction(t.row.address)
        end
        return panel:toggle_source(t.source.buf, t.source.line)
      end,
    },
    ["breakpoint.clear"] = {
      label = "Clear breakpoints",
      hint = "clear",
      enabled = function()
        local panel, reason = breakpoints(self)
        return panel ~= nil, reason
      end,
      run = function()
        return self.panels.breakpoints:clear()
      end,
    },
  }
  for _, id in ipairs(M.core_ids) do
    local action = actions[id]
    action.id = id
    action.keys = vim.deepcopy((self.keys or {})[id] or default_keys[id])
    self:register(action)
  end
end

function M.new(opts)
  local views = {}
  for _, view in ipairs(require("rdbg.types").views) do
    views[view] = true
  end
  local self = setmetatable({
    session = assert(opts.session, "session required"),
    layout = assert(opts.layout, "layout required"),
    panels = opts.panels or {},
    dap = opts.dap or require("dap"),
    keys = opts.keys,
    views = views,
    index = {},
    order = {},
  }, Registry)
  if opts.core ~= false then
    core(self)
  end
  return self
end

return M
