local api = vim.api
local views = require("rdbg.types").views
local policy = require("rdbg.capabilities")
local defaults = {
  source = "code",
  assembly = "asm",
  locals = "inspector",
  watch = "inspector",
  registers = "inspector",
  memory = "inspector",
  stack = "navigation",
  threads = "navigation",
  breakpoints = "navigation",
  output = "console",
  repl = "console",
}
local labels = {
  source = " Source",
  assembly = " Assembly",
  locals = " Locals",
  watch = " Watch",
  registers = " Registers",
  memory = " Memory",
  stack = " Stack",
  threads = " Threads",
  breakpoints = " Breakpoints",
  output = " Output",
  repl = " REPL",
}
local short = { registers = " Regs", memory = " Mem", threads = " Thr", breakpoints = " BPs" }
local order = { "code", "asm", "inspector", "tools", "navigation", "console" }
local Layout = {}
Layout.__index = Layout

local function mode(opts)
  local width, height = vim.o.columns, vim.o.lines
  local w, h = math.max(opts.min_width, vim.o.winminwidth), math.max(opts.min_height, vim.o.winminheight)
  if height < math.max(opts.compact_lines, h * 2 + vim.o.cmdheight + 3) then
    return "single"
  end
  if width >= math.max(opts.wide_columns, w * 3 + 2) and height >= opts.wide_lines then
    return "wide"
  end
  if width >= math.max(opts.standard_columns, w * 2 + 1) and height >= opts.standard_lines then
    return "standard"
  end
  return "compact"
end

-- Placement always uses wide IDs. Projection is temporary, including when zoomed.
local function project(id, size)
  if size == "single" then
    return "code"
  end
  if size ~= "wide" and id == "asm" then
    return "code"
  end
  if size == "compact" and id ~= "code" then
    return "tools"
  end
  return id
end

function Layout:_select(view)
  self.focus = view
  self.clock = self.clock + 1
  self.recent[view] = self.clock
end

local function set(list)
  local result = {}
  for _, view in ipairs(list) do
    result[view] = true
  end
  return result
end

-- Capability policy decides which views get tabs; placement is untouched.
-- Missing ctx.capabilities (partial/mock contexts) means unknown: show all.
function Layout:_policy(ctx, previous, scopes)
  local tabs = views
  if ctx.capabilities then
    tabs, self.seen = policy.defaults(ctx, previous, self.overrides, scopes)
  end
  local available = set(tabs)
  if not vim.deep_equal(available, self.available) then
    self.available, self.dirty = available, true
  end
end

function Layout:_plan()
  if not self.available[self.focus] then
    -- Prefer a sibling from the lost view's pane, else source.
    local best, pane = nil, self.placement[self.focus]
    for view, time in pairs(self.recent) do
      if self.available[view] and self.placement[view] == pane and time > (self.recent[best] or -1) then
        best = view
      end
    end
    -- In compact mode another group's recent tab could otherwise win the same pane.
    self:_select(best or "source")
  end
  local groups = {}
  local zoom = self.zoomed and project(self.placement[self.focus], self.size)
  for _, view in ipairs(views) do
    local id = project(self.placement[view], self.size)
    if self.available[view] and (not zoom or zoom == id) then
      local group = groups[id] or { tabs = {}, selected = view }
      table.insert(group.tabs, view)
      if (self.recent[view] or 0) > (self.recent[group.selected] or 0) then
        group.selected = view
      end
      groups[id] = group
    end
  end
  return groups
end

function Layout:visible()
  return self.tab ~= nil and api.nvim_tabpage_is_valid(self.tab) and #self:panes() > 0
end

local function valid(self, win)
  return win and api.nvim_win_is_valid(win) and api.nvim_win_get_tabpage(win) == self.tab
end

function Layout:panes()
  local ids = {}
  for _, id in ipairs(order) do
    if valid(self, self.windows[id]) then
      table.insert(ids, id)
    end
  end
  return ids
end

function Layout:pane(view)
  if not self.placement[view] or not self.available[view] then
    return
  end
  local id = project(self.placement[view], self.size)
  if valid(self, self.windows[id]) then
    return id
  end
end

function Layout:views(id)
  return self.groups[id] and vim.list_slice(self.groups[id].tabs) or {}
end

function Layout:win(view)
  local id = self:pane(view)
  if id and self.groups[id].selected == view then
    return self.windows[id]
  end
end

function Layout:view(win)
  for id, w in pairs(self.windows) do
    if win == w and valid(self, w) then
      return self.groups[id].selected
    end
  end
end

function Layout:active()
  return self:view(api.nvim_get_current_win())
end

function Layout:subscribe(fn)
  self.listeners[fn] = true
  return function()
    self.listeners[fn] = nil
  end
end

function Layout:_notify()
  for fn in pairs(self.listeners) do
    fn()
  end
end

function Layout:set_click(fn)
  self.click = fn
end

-- Exception summary for the paused status, shortest-first fallbacks: drop
-- details, then the message, then the exception entirely (reason remains).
local function exception(e, level)
  if not e or level >= 3 then
    return
  end
  local text = e.type
  if e.message and level < 2 then
    text = text and (text .. ": " .. e.message) or e.message
  end
  if e.details and level < 1 and text then
    text = text .. " (" .. e.details .. ")"
  end
  return text
end

local function status(ctx, level)
  local text = ctx.phase == "exited" and "Program exited" or ctx.phase or "idle"
  if ctx.reason and ctx.phase == "paused" then
    text = text .. ": " .. ctx.reason
    local e = exception(ctx.exception, level or 0)
    if e then
      text = text .. " " .. e
    end
  end
  if ctx.exit_code ~= nil then
    text = text .. " (" .. ctx.exit_code .. ")"
  end
  if ctx.session_id then
    text = text .. " #" .. ctx.session_id
  end
  if ctx.frame and ctx.stopped_frame and ctx.frame.id ~= ctx.stopped_frame.id then
    text = text .. " inspecting"
  end
  if ctx.phase == "running" or ctx.phase == "exited" or ctx.phase == "disconnected" then
    text = text .. " stale"
  end
  return text
end

local function escape(s)
  return (tostring(s):gsub("%c", " "):gsub("%%", "%%%%"))
end

local function step_hint(ctx, view, room)
  if ctx.phase ~= "paused" or not ctx.session or ctx.session.closed or not ctx.session.stopped_thread_id then
    return ""
  end
  local hint = "F10/F11: line "
  if view == "assembly" then
    if not (ctx.capabilities and ctx.capabilities.supportsSteppingGranularity) then
      return ""
    end
    hint = "F10/F11: instruction "
    if #hint > room then
      hint = "F10/F11: insn "
    end
  end
  return #hint <= room and hint or ""
end

local function style_win(win, view)
  local wh = "WinSeparator:RdbgSeparator"
  if view and view ~= "source" and view ~= "assembly" then
    wh = "Normal:NormalFloat,NormalNC:NormalFloat,CursorLine:RdbgCursorLine," .. wh
  end
  if vim.wo[win].winhighlight ~= wh then
    vim.wo[win].winhighlight = wh
  end
end

function Layout:_bars()
  local active = self:active()
  local panes = self:panes()
  local status_win = self:win("source") or self:win("assembly") or self.windows[panes[1]]
  local changed = false
  for _, id in ipairs(panes) do
    local group, win = self.groups[id], self.windows[id]
    local width = api.nvim_win_get_width(win)
    local selected = group.selected
    local function label(view)
      return id == "tools" and width < 96 and short[view] or labels[view]
    end
    local function tab(view)
      local hl = view == selected and "RdbgTabActive" or "RdbgTabInactive"
      local index = vim.fn.index(views, view) + 1
      local marker = view == selected and "▎" or " "
      return ("%%#%s#%%%d@v:lua.%s@%s%s %%T%%#RdbgTabInactive#"):format(hl, index, self.callback, marker, label(view))
    end
    local bar, used = "", 0
    for _, view in ipairs(group.tabs) do
      bar = bar .. tab(view)
      used = used + vim.fn.strdisplaywidth(label(view)) + 2
    end
    local ctx = self.ctx
    local helper = selected == "output" and ctx.terminal_helper
    local info = win == status_win and status(ctx, 3) or ""
    if helper then
      info = "Program: " .. (ctx.exit_code or "?") .. "  Job: helper"
    end
    if used + (info ~= "" and vim.fn.strdisplaywidth(info) + 2 or 0) > width then
      local more = #group.tabs > 1 and "+" or ""
      bar = tab(selected) .. more
      used = vim.fn.strdisplaywidth(label(selected)) + 2 + #more
    end
    local room = width - used
    local function fits(text)
      return vim.fn.strdisplaywidth(text) + 2 <= room
    end
    if helper then
      local full = "Program: " .. (ctx.exit_code or "?") .. "  [Process]: helper"
      if fits(full) then
        info = full
      end
    elseif win == status_win then
      if ctx.exception then
        for level = 0, 2 do
          local summary = status(ctx, level)
          if fits(summary) then
            info = summary
            break
          end
        end
      end
      if not fits(info) and ctx.reason then
        info = status(vim.tbl_extend("force", ctx, { reason = false }))
      end
    end
    local hint = ""
    if selected == active and (selected == "source" or selected == "assembly") then
      local reserved = info ~= "" and vim.fn.strdisplaywidth(info) + 2 or 0
      hint = step_hint(ctx, selected, room - reserved)
      room = room - #hint
    end
    if win == status_win and not helper then
      local frame = ctx.frame or ctx.stopped_frame or {}
      local file = frame.source or {}
      local name = frame.name or file.name or (file.path and vim.fn.fnamemodify(file.path, ":t"))
      if name then
        local detail = info .. " · " .. name:gsub("%c", " ") .. (frame.line and ":" .. frame.line or "")
        if fits(detail) then
          info = detail
        end
      end
    end
    local pill = ""
    if info ~= "" and fits(info) then
      pill = "%=%#RdbgStatus# " .. escape(info) .. " %*"
    end
    bar = bar .. (hint ~= "" and ("%#RdbgHint# " .. hint .. "%#RdbgTabInactive#") or "") .. pill
    style_win(win, selected)
    if vim.wo[win].winbar ~= bar then
      vim.wo[win].winbar = bar
      changed = true
    end
  end
  -- Session teardown can update bars without a following screen flush.
  if changed and not vim.in_fast_event() then
    vim.cmd("redrawstatus!")
  end
end

-- Remember native sizes before replacing windows, never the clamped sizes
-- reported for the old splits after the terminal has already shrunk.
function Layout:_remember()
  if not self:visible() or self.columns ~= vim.o.columns or self.lines ~= vim.o.lines then
    return
  end
  local sizes = {}
  for _, id in ipairs(self:panes()) do
    local win = self.windows[id]
    sizes[id] = { width = api.nvim_win_get_width(win), height = api.nvim_win_get_height(win) }
  end
  self.sizes[self:_key(self:panes())] = sizes
end

local function switch(win, buf)
  if api.nvim_win_get_buf(win) ~= buf then
    api.nvim_win_call(win, function()
      vim.cmd("keepalt hide buffer " .. buf)
    end)
  end
end

-- Restore a view in a window of possibly different height: keep the cursor
-- line and the saved topline when the cursor still fits, else scroll just
-- enough. 'splitkeep' then has nothing left to clamp.
local function restore(win, position)
  local view = vim.deepcopy(position)
  local height = api.nvim_win_get_height(win)
  local so = vim.wo[win].scrolloff
  so = math.min(so >= 0 and so or vim.go.scrolloff, math.floor((height - 1) / 2))
  if view.lnum > view.topline + height - 1 - so then
    view.topline = view.lnum - (height - 1 - so)
  elseif view.lnum < view.topline + so then
    view.topline = view.lnum - so
  end
  view.topline = math.max(1, view.topline)
  api.nvim_win_call(win, function()
    vim.fn.winrestview(view)
  end)
end

-- True while the windows still describe the terminal size they were laid out
-- for. Between a terminal resize and reflow, native resizing (e.g. with
-- 'splitkeep' = screen) may have clamped cursors: those are not user intent.
function Layout:settled()
  return self.columns == vim.o.columns and self.lines == vim.o.lines
end

-- Record each pane's view while settled (on SafeState), so a later terminal
-- resize can undo native cursor clamping instead of saving the clamped view.
function Layout:_snapshot()
  if not self:visible() or not self:settled() then
    return
  end
  for _, id in ipairs(self:panes()) do
    local win, group = self.windows[id], self.groups[id]
    local buf = api.nvim_win_get_buf(win)
    if group and buf ~= self.scratch then
      self.stable[group.selected] = { buf = buf, position = api.nvim_win_call(win, vim.fn.winsaveview) }
    end
  end
end

function Layout:_save_views()
  local settled = self:settled()
  for _, id in ipairs(self:panes()) do
    local win = self.windows[id]
    local buf = api.nvim_win_get_buf(win)
    if buf ~= self.scratch then
      local view = self.groups[id].selected
      local stable = self.stable[view]
      if not settled and stable and stable.buf == buf then
        self.saved[view] = vim.deepcopy(stable)
      else
        self.saved[view] = { buf = buf, position = api.nvim_win_call(win, vim.fn.winsaveview) }
      end
    end
  end
end

function Layout:_bind(groups, rebuild)
  for id, win in pairs(self.windows) do
    local view = groups[id].selected
    if rebuild or self.groups[id].selected ~= view then
      local saved = self.saved[view]
      if saved and api.nvim_buf_is_loaded(saved.buf) then
        switch(win, saved.buf)
        restore(win, saved.position)
      else
        switch(win, self.scratch)
      end
    end
  end
  self.groups = groups
  api.nvim_set_current_win(assert(self:win(self.focus)))
  self:_bars()
end

function Layout:_key(ids)
  return table.concat(ids, "/") .. ":" .. self.columns .. "x" .. self.lines
end

local function separators()
  vim.opt_local.fillchars:append({
    vert = "│", horiz = "─", horizup = "┴", horizdown = "┬",
    vertleft = "┤", vertright = "├", verthoriz = "┼", eob = " ",
  })
end

function Layout:_build(groups, anchor)
  local ids = {}
  for _, id in ipairs(order) do
    if groups[id] then
      table.insert(ids, id)
    end
  end
  self.columns, self.lines = vim.o.columns, vim.o.lines
  local sizes, opts = self.sizes[self:_key(ids)] or {}, self.opts
  local windows = {}
  local function split(win, id, side, fraction, remaining)
    local vertical = side == "right"
    local attr = vertical and "width" or "height"
    local total = (vertical and api.nvim_win_get_width(win) or api.nvim_win_get_height(win)) - 1
    local min = vertical and math.max(opts.min_width, vim.o.winminwidth)
      or math.max(opts.min_height, vim.o.winminheight)
    local size = sizes[id] and sizes[id][attr] or math.floor(total * fraction + 0.5)
    local max = total - (min + 1) * (remaining or 1) + 1
    local config = { win = win, split = side, [attr] = math.min(max, math.max(min, size)) }
    return api.nvim_open_win(self.scratch, false, config)
  end
  local code = groups.code and "code" or groups.asm and "asm"
  local lower = groups.inspector and "inspector" or groups.tools and "tools"
  local rail = groups.navigation and "navigation" or groups.console and "console"
  if rail then
    local right = anchor
    if code or lower then
      right = split(anchor, rail, "right", opts.rail, groups.code and groups.asm and 2 or 1)
    end
    windows[rail] = right
    if groups.navigation and groups.console then
      windows.console = split(right, "console", "below", opts.lower)
    end
  end
  if lower then
    windows[lower] = code and split(anchor, lower, "below", opts.lower) or anchor
  end
  if code then
    windows[code] = anchor
  end
  if groups.code and groups.asm then
    windows.asm = split(anchor, "asm", "right", 1 - opts.source)
  end
  for _, win in pairs(windows) do
    api.nvim_win_call(win, separators)
  end
  self.windows = windows
end

function Layout:_apply(reset)
  self.dirty = false
  local groups = self:_plan()
  self:_save_views()
  local rebuild = reset or self.columns ~= vim.o.columns or self.lines ~= vim.o.lines
  for _, id in ipairs(order) do
    local exists = self.windows[id] ~= nil and valid(self, self.windows[id])
    if (groups[id] ~= nil) ~= exists or (self.windows[id] and not exists) then
      rebuild = true
    end
  end
  if rebuild then
    if not reset then
      self:_remember()
    end
    local anchor = self.windows[self:panes()[1]] or api.nvim_get_current_win()
    for _, win in pairs(self.windows) do
      if win ~= anchor and valid(self, win) then
        api.nvim_win_hide(win)
      end
    end
    switch(anchor, self.scratch)
    self:_build(groups, anchor)
  end
  self:_bind(groups, rebuild)
end

-- Window operations synchronously trigger WinEnter, WinClosed, etc. Only
-- publish once all handles describe the new placement.
function Layout:_change(fn)
  if self.busy or self.disposed then
    return
  end
  self.busy = true
  local ok, err = pcall(fn)
  self.busy = false
  if not ok then
    error(err, 0)
  end
  self:_notify()
end

function Layout:_save_origin()
  local origin = self.origin
  if origin and api.nvim_get_current_win() == origin.win then
    origin.buf, origin.position, origin.resized = api.nvim_get_current_buf(), vim.fn.winsaveview(), false
  end
end

-- A terminal resize while away resizes the editing window natively (lazily
-- on tab entry, or by a VimResized `tabdo wincmd =` that fires no TabEnter),
-- which may clamp its cursor ('splitkeep'). Undo that; otherwise restore only
-- an unchanged cursor.
function Layout:_restore_origin()
  local origin = self.origin
  if origin and api.nvim_get_current_win() == origin.win and api.nvim_get_current_buf() == origin.buf then
    local pos = vim.fn.winsaveview()
    if origin.resized or (pos.lnum == origin.position.lnum and pos.col == origin.position.col) then
      restore(origin.win, origin.position)
    end
    origin.resized = false
  end
end

function Layout:show()
  self.pending = false
  self:_change(function()
    if self:visible() then
      api.nvim_set_current_tabpage(self.tab)
    else
      self.origin = { tab = api.nvim_get_current_tabpage(), win = api.nvim_get_current_win() }
      self:_save_origin()
      -- With no space for a new tabline Neovim can report E36 *after*
      -- successfully opening the tab. Don't leave that window untracked.
      local ok, err = pcall(vim.cmd, "tab split")
      local tab = api.nvim_get_current_tabpage()
      if tab == self.origin.tab or (not ok and not tostring(err):find("E36:")) then
        error(err or "Could not open debug tab", 0)
      end
      self.tab = tab
      self.windows = {}
    end
    self.size = mode(self.opts)
    self:_apply()
  end)
end

function Layout:hide()
  self.pending = false
  if not self:visible() then
    return
  end
  self:_change(function()
    self:_remember()
    self:_save_views()
    local back = false
    if api.nvim_get_current_tabpage() == self.tab then
      if api.nvim_win_is_valid(self.origin.win) then
        api.nvim_set_current_win(self.origin.win)
        back = true
      elseif api.nvim_tabpage_is_valid(self.origin.tab) then
        api.nvim_set_current_tabpage(self.origin.tab)
      elseif #api.nvim_list_tabpages() == 1 then
        vim.cmd("tabnew")
      end
    end
    for _, win in pairs(self.windows) do
      if valid(self, win) then
        api.nvim_win_hide(win)
      end
    end
    -- After closing the tab: a vanishing tabline resizes the editing window too.
    if back then
      self:_restore_origin()
    end
    self.tab, self.windows, self.groups = nil, {}, {}
  end)
end

function Layout:show_view(view)
  assert(defaults[view], "unknown view")
  if not self:visible() then
    self:show()
  end
  if not self.available[view] then
    -- Explicit request pins the view until reset.
    self.overrides[view], self.available[view] = true, true
  end
  self:_change(function()
    api.nvim_set_current_tabpage(self.tab)
    self:_select(view)
    self:_apply()
  end)
end

function Layout:cycle(delta)
  local active = self:active()
  if not active then
    return
  end
  local tabs = self:views(self:pane(active))
  self:show_view(tabs[(vim.fn.index(tabs, active) + delta) % #tabs + 1])
end

function Layout:move(view, pane)
  assert(defaults[view] and vim.tbl_contains(self:panes(), pane), "invalid destination")
  if self:pane(view) ~= pane then
    self.placement[view] = self.placement[self.groups[pane].selected]
  end
  self:show_view(view)
end

function Layout:zoom()
  if not self:active() then
    return
  end
  self.zoomed = not self.zoomed
  self:show_view(self.focus)
end

function Layout:reset()
  if not self:visible() then
    return
  end
  self:_change(function()
    api.nvim_set_current_tabpage(self.tab)
    self.placement, self.sizes, self.zoomed, self.overrides = vim.deepcopy(defaults), {}, false, {}
    self:_policy(self.ctx, self.seen)
    self:_apply(true)
  end)
end

local function typing()
  return vim.fn.mode():match("^[itRc]") ~= nil
end

function Layout:reflow()
  if typing() then
    return
  end
  if self.pending then
    self:show()
  end
  if not self:active() then
    return
  end
  local size = mode(self.opts)
  if size == self.size and not self.dirty then
    if not self:settled() then
      self:_save_views()
      for _, id in ipairs(self:panes()) do
        local saved = self.saved[self.groups[id].selected]
        if saved and saved.buf == api.nvim_win_get_buf(self.windows[id]) then
          restore(self.windows[id], saved.position)
        end
      end
    end
    self.columns, self.lines = vim.o.columns, vim.o.lines
    self:_bars()
    return
  end
  self:_change(function()
    self.size = size
    self:_apply()
  end)
end

-- scopes: optional successful cached scopes reply for ctx.frame (never fetched here).
function Layout:update(ctx, change, scopes)
  self.ctx = ctx
  self:_policy(ctx, change ~= "session" and self.seen or nil, scopes)
  local live = ctx.phase == "running" or ctx.phase == "paused"
  if not live and ctx.phase ~= "starting" then
    self.started, self.pending = nil, false
  end
  if ctx.phase == "starting" or (live and (not change or change == "session")) then
    local run = ctx.session or ctx.session_id or true
    if self.started ~= run then
      self.started = run
      if not self:visible() then
        self.pending = typing()
        if not self.pending then
          self:show()
        end
      end
    end
  end
  -- Replan only when tabs changed and the user is in a debug pane, not typing.
  -- Otherwise reflow applies it on the next WinEnter/ModeChanged; show() always does.
  if self.dirty and self:active() and not typing() then
    self:_change(function()
      self:_apply()
    end)
  end
  self:_bars()
end

function Layout:dispose()
  if self.disposed then
    return
  end
  self:hide()
  self.disposed = true
  api.nvim_del_augroup_by_id(self.augroup)
  _G[self.callback] = nil
  self.listeners = {}
  if api.nvim_buf_is_valid(self.scratch) then
    api.nvim_buf_delete(self.scratch, {})
  end
end

local M = {}
function M.new(opts)
  local self = setmetatable({
    opts = require("rdbg.options").layout((opts or {}).options),
    placement = vim.deepcopy(defaults),
    groups = {},
    windows = {},
    sizes = {},
    saved = {},
    stable = {},
    listeners = {},
    recent = {},
    overrides = {},
    available = set(views),
    focus = "source",
    clock = 0,
    ctx = {},
    scratch = api.nvim_create_buf(false, true),
  }, Layout)
  self.augroup = api.nvim_create_augroup("RdbgLayout" .. self.scratch, {})
  self.callback = "RdbgTab" .. self.scratch
  _G[self.callback] = function(index, _, button)
    local win = vim.fn.getmousepos().winid
    local view = views[index]
    if button == "l" and self.click and view and self:pane(view) and self.windows[self:pane(view)] == win then
      self.click({ view = view, win = win })
    end
  end
  local function on(events, fn)
    api.nvim_create_autocmd(events, {
      group = self.augroup,
      callback = function(ev)
        if not self.busy and not self.disposed then
          fn(ev)
        end
      end,
    })
  end
  on("TabLeave", function()
    if self:visible() then
      self:_save_origin()
    end
  end)
  on("TabEnter", function()
    if self:visible() then
      self:_restore_origin()
    end
  end)
  on("WinEnter", function()
    local view = self:active()
    if view then
      self:_select(view)
    end
    if self:visible() then
      self:_bars()
      self:_notify()
    end
  end)
  -- Neovim restores per-buffer window options when a panel replaces scratch.
  on("BufWinEnter", function()
    if self:active() then
      separators()
      style_win(api.nvim_get_current_win(), self:active())
    end
  end)
  on("SafeState", function()
    self:_snapshot()
  end)
  on("WinResized", function()
    if self:active() then
      self:_remember()
      self:_bars()
    end
  end)
  on("VimResized", function()
    if self.origin and api.nvim_get_current_win() ~= self.origin.win then
      self.origin.resized = true
    end
  end)
  on({ "VimResized", "WinEnter", "ModeChanged" }, function()
    if self.scheduled or not (self.pending or self:visible()) then
      return
    end
    self.scheduled = true
    vim.schedule(function()
      self.scheduled = false
      if not self.disposed then
        self:reflow()
      end
    end)
  end)
  on("WinClosed", function(ev)
    if not self:view(tonumber(ev.match)) then
      return
    end
    self:_save_views()
    vim.schedule(function()
      if self.disposed then
        return
      end
      if not self:visible() then
        self.tab, self.windows, self.groups = nil, {}, {}
      end
      self:_notify()
    end)
  end)
  return self
end

return M
