-- Construct one panel each for stack and threads. Both use the session's
-- stop cache. Route row.open (Enter or click) to panel:open(target.row)
-- -> ok, reason?. Row data: kind = thread | frame | external | retry | more, thread_id,
-- frame_id for frames. Never bind cursor motion to selection.
local api = vim.api
local Panel = {}
Panel.__index = Panel
local page_size = 32

function Panel.new(opts)
  assert(opts.id == "stack" or opts.id == "threads")
  return setmetatable({
    id = opts.id,
    session = opts.session,
    layout = opts.layout,
    refresh = opts.refresh,
    ns = api.nvim_create_namespace("rdbg." .. opts.id),
    rows = {},
    pending = {},
  }, Panel)
end

local function attached(self)
  return self.win
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_tabpage(self.win) == self.tab
    and api.nvim_win_get_buf(self.win) == self.buf
    and self.layout:win(self.id) == self.win
end

local function cancel(self)
  for _, stop in pairs(self.pending) do
    stop()
  end
  self.pending = {}
end

function Panel:detach()
  cancel(self)
  if self.win and api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf then
    self.view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  end
  self.win = nil
end

function Panel:attach(win)
  if self.disposed or (self.win == win and attached(self)) then
    return
  end
  self:detach()
  if not self.buf or not api.nvim_buf_is_valid(self.buf) then
    self.buf = api.nvim_create_buf(false, true)
    local bo = vim.bo[self.buf]
    bo.bufhidden, bo.undolevels, bo.modifiable = "hide", -1, false
    bo.filetype = "rdbg_" .. self.id
    self.view, self.lines = nil, nil
  end
  self.win, self.tab = win, api.nvim_win_get_tabpage(win)
  api.nvim_win_set_buf(win, self.buf)
  -- Rows carry their own markers; drop the gutter inherited from the source window.
  local wo = vim.wo[win][0]
  wo.wrap = false
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn, wo.statuscolumn = false, false, "no", "0", ""
  if self.view then
    api.nvim_win_call(win, function()
      vim.fn.winrestview(self.view)
    end)
  end
end

function Panel:dispose()
  self:detach()
  self.disposed = true
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    api.nvim_buf_delete(self.buf, { force = true })
  end
end

function Panel:row(line)
  return self.rows[line]
end

-- Read only. The bridge resets stacks on stop; native thread.frames may
-- still belong to a previous stop. Never use it to reconstruct the stack.
local function cache(self, ctx)
  local bridge = self.session
  return ctx.session.threads, bridge.stacks, bridge.partial
end

local function clean(text)
  return (text:gsub("[%c]", " "))
end

local cells = vim.fn.strdisplaywidth

local function fit(text, width)
  text = clean(text)
  if cells(text) <= width then
    return text
  end
  local n = math.max(0, width - cells("…"))
  local prefix = vim.fn.strcharpart(text, 0, n, true)
  while cells(prefix) + cells("…") > width and n > 0 do
    n = n - 1
    prefix = vim.fn.strcharpart(text, 0, n, true)
  end
  return prefix .. "…"
end

local function location(frame)
  local source = frame.source or {}
  local path = source.path or source.name
  local where = frame.instructionPointerReference or "[no source]"
  if path and path ~= "" and (frame.line or 0) > 0 then
    where = vim.fs.basename(path) .. ":" .. frame.line
  end
  return clean(where)
end

local function mark(model, start, finish, group)
  table.insert(model.marks, { #model.lines - 1, start, finish, group })
end

local function add(model, data, text, pc, selected, indent)
  local line = #model.lines + 1
  local key = data.kind .. ":" .. data.thread_id .. ":" .. (data.frame_id or data.start or "")
  local row = { id = model.epoch .. ":" .. key, line = line, data = data }
  model.rows[line] = row
  local marker = pc and "➜" or selected and "◆" or " "
  indent = indent or ""
  model.lines[line] = indent .. marker .. " " .. clean(text)
  if pc or selected then
    mark(model, #indent, #indent + #marker, pc and "RdbgPC" or "RdbgFrameSelected")
  end
  if selected then
    model.selected = line
  end
  return row
end

local function threads(self, model, ctx, list, stacks, ids)
  local id_width, name_width = 2, 4
  for _, id in ipairs(ids) do
    id_width = math.max(id_width, #tostring(id))
    name_width = math.max(name_width, cells(clean(list[id].name or "")))
  end
  name_width = math.min(name_width, math.max(4, model.width - id_width - 28))
  local function columns(id, name, state, top)
    name = fit(name, name_width)
    return ("│ %" .. id_width .. "s │ %s%s │ %-7s │ %s"):format(id, name, (" "):rep(name_width - cells(name)), state, top)
  end
  model.lines[1] = "  " .. columns("ID", "Name", "State", "Location")
  mark(model, 0, #model.lines[1], "RdbgHeader")
  for _, id in ipairs(ids) do
    local t = list[id]
    local top = (stacks[id] or self.loaded[id] or {})[1]
    local text = columns(id, t.name or "", t.stopped and "stopped" or "running", top and top.name or "")
    add(model, { kind = "thread", thread_id = id }, text, id == ctx.thread_id, id == ctx.thread_id)
  end
end

local function external(ctx, frame)
  local path = frame.source and frame.source.path
  if not path or path == "" then
    return true
  end
  if not ctx.root then
    return false
  end
  if not vim.startswith(path, "/") then
    path = vim.fs.joinpath(ctx.root, path)
  end
  return not vim.fs.relpath(ctx.root, vim.fs.normalize(path))
end

local function frames(self, model, ctx, id, native, partial)
  if not native or not native[1] then
    local text = self.errors[id] or "Waiting for stack" .. (ctx.reason and (": " .. ctx.reason) or "")
    add(model, { kind = "retry", thread_id = id }, text .. " · Enter to retry", false, false, "  ")
    return
  end
  local page = self.pages[id]
  if not page or page.native ~= native or page.offset ~= #native then
    page = { native = native, offset = #native, extra = {}, more = partial, groups = {} }
    self.pages[id] = page
  end
  local all = vim.list_extend(vim.list_extend({}, native), page.extra)
  local pc = id == ctx.stopped_thread_id and ctx.stopped_frame and ctx.stopped_frame.id
  local selected = id == ctx.thread_id and ctx.frame and ctx.frame.id
  local function frame_row(index, dim)
    local frame = all[index]
    local indent = dim and "    " or "  "
    local where = location(frame)
    local room = model.width - #indent - 2 - cells(where)
    local name = fit(frame.name or "?", room - 1)
    local text = name .. (" "):rep(math.max(1, room - cells(name))) .. where
    local data = { kind = "frame", thread_id = id, frame_id = frame.id, index = index }
    local row = add(model, data, text, pc == frame.id, selected == frame.id, indent)
    row.address = frame.instructionPointerReference
    local last = #model.lines[row.line]
    mark(model, last - (dim and #text or #where), last, "RdbgDim")
  end
  local i = 1
  while i <= #all do
    if not external(ctx, all[i]) then
      frame_row(i, false)
      i = i + 1
    else
      local first, has_pc, inspected = i, false, false
      repeat
        has_pc = has_pc or all[i].id == pc
        inspected = inspected or all[i].id == selected
        i = i + 1
      until not all[i] or not external(ctx, all[i])
      if inspected and selected ~= pc and model.reveal then
        page.groups[first] = true
      end
      local expanded = page.groups[first] or false
      local text = ("[External Code] (%d frames) %s"):format(i - first, expanded and "▾" or "▸")
      local data = { kind = "external", thread_id = id, start = first }
      local row = add(model, data, text, not expanded and has_pc, not expanded and inspected, "  ")
      row.expandable, row.expanded = true, expanded
      if expanded then
        for index = first, i - 1 do
          frame_row(index, true)
        end
      end
    end
  end
  if page.more then
    local text = page.error and (page.error .. " · Enter to retry") or "More frames…"
    add(model, { kind = "more", thread_id = id, start = #all }, text, false, false, "  ")
  end
end

local function stack(self, model, ctx, list, stacks, partial, ids)
  local selected = ctx.frame and ctx.frame.id
  model.reveal = self.thread ~= ctx.thread_id or self.selected ~= selected
  self.thread, self.selected = ctx.thread_id, selected
  if model.reveal and ctx.thread_id then
    self.expanded[ctx.thread_id] = true
  end
  for _, id in ipairs(ids) do
    local t = list[id]
    local expanded = t.stopped and self.expanded[id] or false
    local state = expanded and "" or (t.stopped and " (stopped)" or " (running)")
    -- Some adapters (CodeLLDB) already embed the id: `1: tid=123 "main"`.
    local name = clean(t.name or "")
    local title = name:find(tostring(id), 1, true) and name or ('Thread %d "%s"'):format(id, name)
    local text = ("󰓦 %s%s %s"):format(title, state, expanded and "▾" or "▸")
    local row = add(model, { kind = "thread", thread_id = id }, text)
    row.expandable, row.expanded = t.stopped, expanded
    if expanded then
      frames(self, model, ctx, id, stacks[id] or self.loaded[id], (id == ctx.stopped_thread_id and partial) or self.partial[id])
    end
  end
end

local function display(self, model, reset)
  local view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  local old = self.rows[view.lnum]
  self.rows = model.rows
  local current = model.rows[view.lnum]
  if not reset and (not old or current and old.id == current.id) and vim.deep_equal(self.lines, model.lines) then
    return
  end
  self.lines = model.lines
  local line = reset and (model.selected or 1) or math.min(view.lnum, #model.lines)
  if not reset and old then
    for i, row in pairs(model.rows) do
      if old.id == row.id then
        line = i
        break
      end
    end
  end
  view.topline = math.max(1, view.topline + line - view.lnum)
  if reset and line < api.nvim_win_get_height(self.win) then
    view.topline = 1 -- keep thread headers visible on a new stop
  end
  view.lnum = line
  api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, model.lines)
  vim.bo[self.buf].modifiable = false
  for _, m in ipairs(model.marks) do
    api.nvim_buf_set_extmark(self.buf, self.ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
  api.nvim_win_call(self.win, function()
    vim.fn.winrestview(view)
  end)
end

function Panel:render(ctx)
  if not attached(self) then
    return
  end
  if self.generation ~= ctx.generation then
    cancel(self)
    self.generation = ctx.generation
  end
  local model = { lines = {}, rows = {}, marks = {}, width = api.nvim_win_get_width(self.win) }
  if ctx.phase ~= "paused" then
    local status = ctx.phase .. (ctx.exit_code and (" " .. ctx.exit_code) or "")
    if ctx.stop_id == 0 or ctx.session_id ~= self.run then
      self.snapshot = nil
    end
    model.lines[1] = status .. (self.snapshot and " · stale" or "")
    vim.list_extend(model.lines, self.snapshot or {})
    display(self, model, false)
    return
  end
  local list, stacks, partial = cache(self, ctx)
  local reset = self.stacks ~= stacks
  if reset then
    if self.run ~= ctx.session_id or ctx.stop_id <= (self.stop or 0) then
      self.snapshot = nil
    end
    self.run, self.stop, self.epoch = ctx.session_id, ctx.stop_id, ctx.generation
    self.stacks, self.pages = stacks, {}
    self.expanded, self.errors, self.partial, self.loaded = {}, {}, {}, {}
    self.thread, self.selected = nil, nil
    if ctx.stopped_thread_id then
      self.expanded[ctx.stopped_thread_id] = true
    end
  end
  model.epoch = self.epoch
  local ids = vim.tbl_keys(list)
  table.sort(ids)
  if #ids == 0 then
    model.lines[1] = "No threads"
  elseif self.id == "threads" then
    threads(self, model, ctx, list, stacks, ids)
  else
    reset = reset or self.thread ~= ctx.thread_id
    stack(self, model, ctx, list, stacks, partial, ids)
    if not stacks[ctx.thread_id] then
      -- Native stackTrace can lag event_stopped. Don't snapshot the
      -- waiting message or make any rows from the previous stop actionable.
      self.awaiting = true
      if self.snapshot then
        model.lines[1] = model.lines[1] .. " · stale"
        vim.list_extend(model.lines, self.snapshot)
      end
      display(self, model, reset)
      return
    end
    reset = reset or self.awaiting
    self.awaiting = false
  end
  self.snapshot = model.lines
  display(self, model, reset)
end

local function load(self, ctx, id, page)
  if self.pending[id] then
    return false, "Already loading frames"
  end
  local args = { threadId = id, startFrame = 0 }
  if page then
    args.startFrame, args.levels = page.offset + #page.extra, page_size
  end
  local thread = ctx.session.threads[id]
  self.pending[id] = self.session:request(ctx, "stackTrace", args, function(err, body)
    self.pending[id] = nil
    if not attached(self) or ctx.session.threads[id] ~= thread or not thread.stopped or self.pages[id] ~= page then
      return
    end
    local frames = body and body.stackFrames
    if not page then
      if err or not frames or not frames[1] then
        self.errors[id] = (err and err.message) or "Stack unavailable"
      elseif not self.stacks[id] and not self.loaded[id] then
        self.loaded[id] = frames
        self.partial[id] = body.totalFrames and body.totalFrames > #frames
      end
    elseif err or not frames then
      page.error = (err and err.message) or "Stack unavailable"
    else
      page.error = nil
      vim.list_extend(page.extra, frames, 1, math.min(#frames, page_size))
      local count = page.offset + #page.extra
      local total = body.totalFrames
      page.more = #frames > 0 and (total and count < total or not total and #frames >= page_size)
    end
    self.refresh()
  end)
  return true
end

-- The registry resolves a current row for both keyboard and mouse targets.
-- Recheck its stop, thread and slot before committing a selection.
function Panel:open(row)
  local ctx = self.session:context()
  if
    not attached(self)
    or ctx.phase ~= "paused"
    or ctx.generation ~= self.generation
    or not row
    or self.rows[row.line] ~= row
  then
    return false, "Stale selection"
  end
  local list, stacks = cache(self, ctx)
  local data = row.data
  local id = data.thread_id
  if not list[id] or not list[id].stopped then
    return false, "Thread is not stopped"
  end
  if self.id == "threads" or (data.kind == "retry" and id == ctx.stopped_thread_id) then
    return self.session:select_thread(id)
  end
  if data.kind == "thread" then
    self.expanded[id] = not row.expanded
    if not row.expanded and not (stacks[id] or self.loaded[id]) and id ~= ctx.stopped_thread_id then
      load(self, ctx, id)
    end
    self.refresh()
    return true
  elseif data.kind == "retry" then
    return load(self, ctx, id)
  end
  local page = self.pages[id]
  if page and page.native == (stacks[id] or self.loaded[id]) and #page.native == page.offset then
    if data.kind == "more" then
      return load(self, ctx, id, page)
    elseif data.kind == "external" then
      page.groups[data.start] = not row.expanded
      self.refresh()
      return true
    end
    local frame = page.native[data.index] or page.extra[data.index - page.offset]
    if frame and frame.id == data.frame_id then
      return self.session:select_frame(id, frame)
    end
  end
  return false, "Frame is no longer available"
end

function Panel:expand(row)
  return self:open(row)
end

function Panel:yank()
  local ctx = self.session:context()
  if ctx.phase ~= "paused" or not ctx.thread_id then
    return false, "Pause before copying stack trace"
  end
  local _, stacks = cache(self, ctx)
  local frames = stacks[ctx.thread_id] or self.loaded[ctx.thread_id]
  if not frames or #frames == 0 then
    return false, "No stack frames available"
  end
  local out = {}
  for i, frame in ipairs(frames) do
    local loc = ""
    if frame.source and (frame.source.path or frame.source.name) then
      loc = " (" .. (frame.source.path or frame.source.name) .. (frame.line and (":" .. frame.line) or "") .. ")"
    end
    out[#out + 1] = ("#%d %s%s"):format(i - 1, frame.name or "<frame>", loc)
  end
  local text = table.concat(out, "\n")
  vim.fn.setreg('"', text)
  vim.fn.setreg("+", text)
  return true
end

return Panel
