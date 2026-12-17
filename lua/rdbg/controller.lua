-- Owns panels[view] and the single refresh path (CONTRACT "Composition").
-- Requiring is side-effect free; nothing subscribes until :start().
--
--   local c = require("rdbg.controller").new({ session = s, layout = l, after = fn(ctx, full)? })
--   c:add(panel)        -- unique RdbgView ids only
--   c:refresh(change?)  -- coalesce on the main loop (pass as panels' refresh)
--   c:start()           -- subscribe once to session and layout, then refresh
--   c:flush()           -- reconcile + render now from the *current* context
--   c:idle()            -- no flush pending or running
--   c:stop() / c:dispose()
--
-- A flush updates the layout from the session, detaches every changed
-- placement before attaching new ones, renders attached panels (and the
-- always-collecting ones), then calls `after`. Layout-only notifications
-- (focus, tabs) render only newly attached panels: no fetches, no repaints.
local api = vim.api
local types = require("rdbg.types")

local M = {}
local Controller = {}
Controller.__index = Controller

local known = {}
for _, view in ipairs(types.views) do
  known[view] = true
end
-- Collect bounded program output even while hidden (no requests).
local always = { output = true }
local rank = { data = 1, selection = 2, stop = 3, phase = 4, session = 5 }

function Controller:add(panel)
  assert(not self.disposed, "rdbg.controller: disposed")
  local id = type(panel) == "table" and panel.id
  if not known[id] then
    error("rdbg.controller: unknown panel id " .. tostring(id), 2)
  end
  if self.panels[id] then
    error("rdbg.controller: duplicate panel id " .. id, 2)
  end
  for _, method in ipairs({ "attach", "render", "row", "detach", "dispose" }) do
    if type(panel[method]) ~= "function" then
      error("rdbg.controller: panel " .. id .. " lacks :" .. method, 2)
    end
  end
  self.panels[id] = panel
  table.insert(self.order, id)
  self.stats.renders[id] = 0
  return panel
end

function Controller:start()
  if self.unsubscribe or self.disposed then
    return
  end
  local session = self.session:subscribe(function(_, change)
    self:refresh(change)
  end)
  local layout = self.layout:subscribe(function()
    self:refresh("layout")
  end)
  self.unsubscribe = function()
    session()
    layout()
  end
  -- Initial state is read explicitly by the first flush.
  self:refresh("session")
end

function Controller:_schedule()
  if self.scheduled or self.disposed or self.stopped then
    return
  end
  self.scheduled = true
  vim.schedule(function()
    self.scheduled = false
    self:flush()
  end)
end

-- change: a session change, "layout" (placement/focus only) or nil (panel data).
function Controller:refresh(change)
  if self.disposed then
    return
  end
  if change == "layout" then
    self.relayout = true
    if self.flushing then
      return -- the running flush reconciles after its layout update
    end
  else
    self.full = true
    if rank[change] and rank[change] > (rank[self.change] or 0) then
      self.change = change
    end
  end
  self:_schedule()
end

function Controller:idle()
  return not self.scheduled and not self.flushing
end

-- Detach old placements before attaching new ones. Returns newly attached views.
function Controller:_reconcile()
  local want, fresh = {}, {}
  for _, id in ipairs(self.order) do
    want[id] = self.layout:win(id)
  end
  for _, id in ipairs(self.order) do
    local win = self.attached[id]
    if win and (win ~= want[id] or not api.nvim_win_is_valid(win)) then
      self.attached[id] = nil
      self.panels[id]:detach()
    end
  end
  for _, id in ipairs(self.order) do
    local win = want[id]
    if win and self.attached[id] ~= win then
      self.panels[id]:attach(win)
      self.attached[id] = win
      fresh[id] = true
    end
  end
  return fresh
end

function Controller:_scopes(ctx)
  local shared = self.provider
  if shared and ctx.frame and shared.generation == ctx.generation then
    return shared.scopes
  end
end

function Controller:flush()
  if self.disposed or self.stopped or self.flushing then
    return
  end
  self.flushing = true
  local change, full = self.change, self.full
  self.change, self.full = nil, false
  local ok, err = xpcall(function()
    if full then
      local ctx = self.session:context()
      self.layout:update(ctx, change or "data", self:_scopes(ctx))
    end
    self.relayout = false
    local fresh = self:_reconcile()
    -- Window operations above never change the session; still render from now.
    local ctx = self.session:context()
    for _, id in ipairs(self.order) do
      if fresh[id] or (full and (self.attached[id] or always[id])) then
        self.stats.renders[id] = self.stats.renders[id] + 1
        self.panels[id]:render(ctx)
      end
    end
    if self.after then
      self.after(ctx, full, fresh)
    end
  end, debug.traceback)
  self.flushing = false
  self.stats.flushes = self.stats.flushes + 1
  if self.full or self.relayout then
    self:_schedule()
  end
  if not ok then
    error(err, 0)
  end
end

-- Drop subscriptions and pending work; panels stay intact.
function Controller:stop()
  if self.unsubscribe then
    self.unsubscribe()
    self.unsubscribe = nil
  end
  self.stopped = true
  self.full, self.relayout, self.change = false, false, nil
end

-- Dispose owned panels in reverse order. Hide the layout first so deleting
-- panel buffers never closes debug windows. Idempotent.
function Controller:dispose()
  if self.disposed then
    return
  end
  self:stop()
  self.disposed = true
  local errors = {}
  for i = #self.order, 1, -1 do
    local id = self.order[i]
    local ok, err = pcall(self.panels[id].dispose, self.panels[id])
    if not ok then
      table.insert(errors, id .. ": " .. tostring(err))
    end
  end
  self.attached = {}
  if #errors > 0 then
    error("rdbg.controller: dispose failed: " .. table.concat(errors, "; "), 0)
  end
end

function M.new(opts)
  return setmetatable({
    session = assert(opts.session, "session required"),
    layout = assert(opts.layout, "layout required"),
    provider = opts.provider,
    after = opts.after,
    panels = {},
    order = {},
    attached = {},
    stats = { flushes = 0, renders = {} },
  }, Controller)
end

return M
