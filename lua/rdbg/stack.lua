-- Construct one panel each for stack and threads. Both use the session's
-- stop cache. Route row.open (Enter or click) to panel:open(target.row)
-- -> ok, reason?. Row data: kind = thread | frame | more, thread_id,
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
  if self.cancel then
    self.cancel()
    self.cancel = nil
  end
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
  -- Rows carry their own ->/^ markers; drop the gutter inherited from the source window.
  local wo = vim.wo[win][0]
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

local function label(frame, width)
  local source = frame.source or {}
  local path = source.path or source.name
  local where = frame.instructionPointerReference or "[no source]"
  if path and path ~= "" and (frame.line or 0) > 0 then
    where = vim.fs.basename(path) .. ":" .. frame.line
  end
  local name = frame.name or "?"
  local room = math.max(4, width - vim.fn.strdisplaywidth(where) - 5)
  if vim.fn.strdisplaywidth(name) > room then
    name = "…" .. vim.fn.strcharpart(name, vim.fn.strchars(name) - room + 1)
  end
  return name .. " " .. where
end

local function add(model, data, text, pc, selected)
  local line = #model.lines + 1
  local key = data.kind .. ":" .. data.thread_id .. ":" .. (data.frame_id or data.start or "")
  model.rows[line] = { id = model.epoch .. ":" .. key, line = line, data = data }
  model.lines[line] = (pc and "->" or "  ") .. (selected and "^ " or "  ") .. clean(text)
  if pc then
    model.pc = line
  end
  if selected then
    model.selected = line
  end
end

local function threads(model, ctx, list)
  local ids = vim.tbl_keys(list)
  table.sort(ids)
  for _, id in ipairs(ids) do
    local t = list[id]
    local text = ("%d %s %s"):format(id, t.stopped and "stopped" or "running", t.name or "")
    add(model, { kind = "thread", thread_id = id }, text, id == ctx.stopped_thread_id, id == ctx.thread_id)
  end
  if #ids == 0 then
    model.lines[1] = "No threads"
  end
end

local function stack(self, model, ctx, list, stacks, partial)
  local id = ctx.thread_id
  if not list[id] or not list[id].stopped then
    model.lines[1] = "No stopped thread"
    return
  end
  local native = stacks[id] or {}
  if not native[1] then
    local text = "Waiting for stack" .. (ctx.reason and (": " .. ctx.reason) or "")
    add(model, { kind = "thread", thread_id = id }, text .. " · Enter to retry")
    return
  end
  local page = self.pages[id]
  if not page or page.native ~= native or page.offset ~= #native then
    page = { native = native, offset = #native, extra = {}, more = partial and id == ctx.stopped_thread_id }
    self.pages[id] = page
  end
  local width = api.nvim_win_get_width(self.win)
  for _, frames in ipairs({ native, page.extra }) do
    for _, frame in ipairs(frames) do
      local data = { kind = "frame", thread_id = id, frame_id = frame.id }
      local pc = id == ctx.stopped_thread_id and ctx.stopped_frame and frame.id == ctx.stopped_frame.id
      add(model, data, label(frame, width), pc, ctx.frame and frame.id == ctx.frame.id)
      model.rows[#model.lines].address = frame.instructionPointerReference
    end
  end
  if page.more then
    local text = page.error and (page.error .. " · Enter to retry") or "More frames…"
    add(model, { kind = "more", thread_id = id, start = #model.lines }, text)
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
  view.lnum = line
  api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, model.lines)
  vim.bo[self.buf].modifiable = false
  local function mark(i, start, finish, group)
    if i then
      api.nvim_buf_set_extmark(self.buf, self.ns, i - 1, start, { end_col = finish, hl_group = group })
    end
  end
  mark(model.pc, 0, 2, "RdbgPC")
  mark(model.selected, 2, 3, "RdbgSelected")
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
  local model = { lines = {}, rows = {} }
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
  end
  model.epoch = self.epoch
  if self.id == "threads" then
    threads(model, ctx, list)
  else
    reset = reset or self.thread ~= ctx.thread_id
    self.thread = ctx.thread_id
    stack(self, model, ctx, list, stacks, partial)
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

local function more(self, ctx, data, page)
  if self.cancel then
    return false, "Already loading frames"
  end
  local args = { threadId = data.thread_id, startFrame = data.start, levels = page_size }
  self.cancel = self.session:request(ctx, "stackTrace", args, function(err, body)
    self.cancel = nil
    if not attached(self) or self.pages[data.thread_id] ~= page then
      return
    end
    local frames = body and body.stackFrames
    if err or not frames then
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
  if data.kind == "thread" then
    return self.session:select_thread(id)
  end
  local page = self.pages[id]
  if page and page.native == stacks[id] and #page.native == page.offset then
    if data.kind == "more" then
      return more(self, ctx, data, page)
    end
    local frame = page.native[row.line] or page.extra[row.line - page.offset]
    if frame and frame.id == data.frame_id then
      return self.session:select_frame(id, frame)
    end
  end
  return false, "Frame is no longer available"
end

return Panel
