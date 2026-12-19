local api = vim.api
local Sync = {}
Sync.__index = Sync

local function window(panel)
  local win = panel.layout:win(panel.id)
  if win and panel.win == win and api.nvim_win_get_buf(win) == panel.buf then
    return win
  end
end

local function line(win)
  return win and api.nvim_win_get_cursor(win)[1]
end

local function clear(self)
  for buf in pairs(self.marked) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
    end
  end
  self.marked = {}
end

local function highlight(self, buf, row)
  self.marked[buf] = true
  api.nvim_buf_set_extmark(buf, self.ns, row - 1, 0, { line_hl_group = "RdbgSource", priority = 90 })
end

local function nearest(asm, rows, from)
  local best
  for _, row in ipairs(rows) do
    if row == asm:pc_line() then
      return row
    end
    if not best or math.abs(row - from) < math.abs(best - from) then
      best = row
    end
  end
  return best
end

local function center(win)
  api.nvim_win_call(win, function()
    vim.cmd("normal! zz")
  end)
end

-- Tint the Source line number of every line visible in Assembly with the
-- color of its L<line> label: a shared key before any cursor-follow.
local function swatches(self)
  local win, model = window(self.source), self.assembly.model
  local buf, path = self.source.buf, self.source.path
  -- Edits can move extmarks or bring previously out-of-range assembly lines back into view.
  local key = win and path and model and table.concat({ win, buf, api.nvim_buf_get_changedtick(buf), path }, ":") or nil
  if self.swatch_key == key and self.swatch_model == model then
    return
  end
  if self.swatch_buf and api.nvim_buf_is_valid(self.swatch_buf) then
    api.nvim_buf_clear_namespace(self.swatch_buf, self.swatch_ns, 0, -1)
  end
  self.swatch_key, self.swatch_model, self.swatch_buf = key, model, nil
  local lines = key and model.sources[path]
  if not lines then
    return
  end
  api.nvim__ns_set(self.swatch_ns, { wins = { win } })
  local count = api.nvim_buf_line_count(buf)
  self.swatch_buf = buf
  for line in pairs(lines) do
    if line <= count then
      local _, group = self.assembly:line_groups({ path = path, line = line })
      api.nvim_buf_set_extmark(buf, self.swatch_ns, line - 1, 0, { number_hl_group = group, priority = 140 })
    end
  end
end

-- Reconcile after both panels. Keep only the most recent browsing intent:
-- its peer can be folded away or awaiting a disassemble reply.
function Sync:render(ctx)
  if self.disposed or self.busy then
    return
  end
  swatches(self)
  local source, asm = window(self.source), window(self.assembly)
  local epoch = ctx.phase == "paused" and ctx.frame and ctx.generation or nil
  local changed = self.epoch ~= epoch
  if changed then
    self.intent, self.epoch = nil, epoch
    if self.reset ~= epoch then
      self.reset = nil
    end
  end
  local ready = epoch and self.assembly.completed and self.assembly.completed[1] == epoch
  if not ready then
    asm = nil
  end
  if self.source.generation ~= epoch then
    source = nil
  end
  if
    not changed
    and self.source_win == source
    and self.asm_win == asm
    and self.asm_model == self.assembly.model
    and self.applied == self.intent
    and not self.reset
  then
    return
  end
  self.busy = true
  clear(self)
  local paging = not changed and asm and self.asm_win == asm and self.asm_model ~= self.assembly.model
  self.asm_model = self.assembly.model
  self.source_win, self.asm_win, self.applied = source, asm, self.intent
  local intent = self.intent
  if self.reset and epoch == self.reset then
    if source and self.center_source then
      self.source:render(ctx, true)
      center(source)
      self.center_source = false
    end
    if asm and self.center_asm then
      local pc = self.assembly:pc_line()
      if pc then
        api.nvim_win_set_cursor(asm, { pc, 0 })
        center(asm)
      end
      self.center_asm = false
    end
    if not self.center_asm and not self.center_source then
      self.reset = nil
    end
  elseif intent and ready and (source or asm) then
    local loc = intent.loc
    local rows = self.assembly:lines_for(loc.path, loc.line)
    if intent.from == "source" and asm and #rows > 0 and not paging then
      api.nvim_win_set_cursor(asm, { nearest(self.assembly, rows, line(asm)), 0 })
    end
    -- Optimized code can put one source line in several disjoint ranges.
    -- Follow just one instruction, but show every match in either direction.
    api.nvim__ns_set(self.ns, { wins = { source or asm, source and asm } })
    if source and #rows > 0 then
      -- The editable source may have shrunk while disassemble was pending.
      local current = intent.from == "source" and self.source:row(loc.line)
      if (current and current.location.path == loc.path) or (intent.from == "assembly" and self.source:jump(loc)) then
        highlight(self, self.source.buf, loc.line)
      end
    end
    if asm then
      for _, row in ipairs(rows) do
        highlight(self, self.assembly.buf, row)
      end
    end
  end
  -- CursorMoved is delivered later, often only when entering the other
  -- window. Record both resulting rows instead of using a timer/debounce.
  self.last = { source = line(source), assembly = line(asm) }
  self.busy = false
end

function Sync:moved()
  if self.busy or not self.epoch then
    return
  end
  local view = self.layout:active()
  -- Native resize clamping before reflow is not a browsing intent.
  if (view ~= "source" and view ~= "assembly") or (self.layout.settled and not self.layout:settled()) then
    return
  end
  local win = window(self[view])
  if not win or win ~= (view == "source" and self.source_win or self.asm_win) then
    return
  end
  local pos = line(win)
  if self.last[view] == pos then
    return
  end
  local ctx = self.session:context()
  if ctx.generation ~= self.epoch or ctx.phase ~= "paused" then
    return
  end
  self.last[view] = pos
  local row = self[view]:row(pos)
  self.intent = row and row.location and { from = view, loc = row.location } or nil
  self.reset = nil
  self:render(ctx)
end

function Sync:return_to_pc()
  if self.disposed or not self.session:return_to_pc() then
    return false, "No stopped frame"
  end
  self.intent, self.reset = nil, self.session:context().generation
  self.center_source, self.center_asm = true, true
  self.refresh()
  return true
end

function Sync:dispose()
  if not self.disposed then
    self.disposed = true
    api.nvim_del_autocmd(self.autocmd)
    clear(self)
    if self.swatch_buf and api.nvim_buf_is_valid(self.swatch_buf) then
      api.nvim_buf_clear_namespace(self.swatch_buf, self.swatch_ns, 0, -1)
    end
  end
end

function Sync.new(opts)
  local self = setmetatable({
    session = opts.session,
    layout = opts.layout,
    source = opts.source,
    assembly = opts.assembly,
    refresh = opts.refresh,
    ns = api.nvim_create_namespace("rdbg.browse"),
    swatch_ns = api.nvim_create_namespace("rdbg.browse.swatch"),
    last = {},
    marked = {},
  }, Sync)
  self.autocmd = api.nvim_create_autocmd("CursorMoved", {
    callback = function()
      self:moved()
    end,
  })
  return self
end

return Sync
