local api = vim.api
local Source = {}
Source.__index = Source

local function canonical(path, root)
  if type(path) ~= "string" or path == "" then
    return
  end
  if path:sub(1, 1) ~= "/" then
    if not root then
      return
    end
    path = vim.fs.joinpath(root, path)
  end
  return vim.uv.fs_realpath(path) or vim.fs.normalize(path, { expand_env = false })
end

local function location(frame, root)
  local path = frame and frame.source and canonical(frame.source.path, root)
  if path and frame.line and frame.line > 0 then
    return { path = path, line = frame.line, column = frame.column }
  end
end

local function clear(self)
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  end
end

local function mark(self, loc, group, text)
  if loc and loc.path == self.path and loc.line <= api.nvim_buf_line_count(self.buf) then
    api.nvim_buf_set_extmark(self.buf, self.ns, loc.line - 1, 0, {
      line_hl_group = group,
      priority = 100, -- keep PC and selection above cursor sync
      virt_text = { { text, group } },
    })
  end
end

-- Absolute numbers only in the debug Source window, so they match the
-- Assembly L<line> labels. Restore before the buffer leaves the window:
-- Neovim copies the last window's options into new windows for that buffer.
local function restore(self)
  local saved = self.saved
  self.saved = nil
  if saved and api.nvim_win_is_valid(saved.win) and api.nvim_win_get_buf(saved.win) == saved.buf then
    local wo = vim.wo[saved.win][0]
    wo.number, wo.relativenumber = saved.number, saved.relativenumber
  end
end

local function number(self)
  local win, buf = self.win, self.buf
  if not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then
    return
  end
  local wo = vim.wo[win][0]
  if not self.saved then
    self.saved = { win = win, buf = buf, number = wo.number, relativenumber = wo.relativenumber }
  end
  wo.number, wo.relativenumber = true, false
end

function Source:detach()
  clear(self)
  restore(self)
  if self.closed then
    pcall(api.nvim_del_autocmd, self.closed)
    self.closed = nil
  end
  self.win = nil
end

local function bind(self, buf, path)
  local win = self.win
  if not win or self.layout:win("source") ~= win then
    return false
  end
  clear(self)
  if api.nvim_win_get_buf(win) ~= buf then
    restore(self)
    api.nvim_win_call(win, function()
      vim.cmd("keepalt hide buffer " .. buf)
    end)
  end
  if self.win ~= win or self.layout:win("source") ~= win or api.nvim_win_get_buf(win) ~= buf then
    return false
  end
  self.buf, self.path = buf, path
  number(self)
  mark(self, self.pc, "RdbgPC", "->")
  if not self.pc or not self.selected or self.pc.path ~= self.selected.path or self.pc.line ~= self.selected.line then
    mark(self, self.selected, "RdbgSelected", "^")
  end
  return true
end

function Source:attach(win)
  if self.disposed or self.win == win then
    return
  end
  self:detach()
  self.win = win
  api.nvim__ns_set(self.ns, { wins = { win } })
  self.closed = api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      restore(self)
    end,
  })
  if self.buf and api.nvim_buf_is_loaded(self.buf) then
    bind(self, self.buf, self.path)
  end
end

function Source:row(line)
  if self.path and api.nvim_buf_is_loaded(self.buf) and line > 0 and line <= api.nvim_buf_line_count(self.buf) then
    return { id = self.path .. ":" .. line, location = { path = self.path, line = line } }
  end
end

-- Invalid instruction locations leave the current view alone, even if the
-- file on disk and the edited buffer now have different line counts.
function Source:jump(loc, frame_change)
  if not loc or not self.win or self.layout:win("source") ~= self.win then
    return false
  end
  local readable = vim.fn.filereadable(loc.path) == 1
  if not readable and vim.fn.bufexists(loc.path) == 0 then
    return false
  end
  local buf = vim.fn.bufadd(loc.path)
  if buf < 1 or vim.bo[buf].buftype ~= "" then
    return false
  end
  if not api.nvim_buf_is_loaded(buf) then
    if not readable or not pcall(vim.fn.bufload, buf) then
      return false
    end
  elseif not vim.bo[buf].modified and not readable then
    return false
  end
  -- BufRead/FileType hooks may have changed the layout during bufload.
  if not self.win or self.layout:win("source") ~= self.win or not api.nvim_buf_is_loaded(buf) then
    return false
  end
  if loc.line > api.nvim_buf_line_count(buf) then
    return false
  end
  if frame_change or self.buf ~= buf or api.nvim_win_get_buf(self.win) ~= buf then
    if not bind(self, buf, loc.path) then
      return false
    end
  end
  api.nvim_win_set_cursor(self.win, { loc.line, math.max(0, (loc.column or 1) - 1) })
  return true
end

function Source:render(ctx, force)
  if not self.win or self.layout:win("source") ~= self.win then
    return
  end
  if ctx.phase == "paused" and ctx.frame then
    if not force and self.generation == ctx.generation and self.buf and api.nvim_buf_is_loaded(self.buf) then
      return
    end
    self.generation, self.run = ctx.generation, ctx.session_id
    self.selected = location(ctx.frame, ctx.root)
    self.pc = location(ctx.stopped_frame, ctx.root)
    if self:jump(self.selected, true) then
      return
    end
  elseif self.buf and self.run == ctx.session_id and api.nvim_buf_is_loaded(self.buf) then
    return
  else
    self.selected, self.pc, self.run = nil, nil, ctx.session_id
  end
  if not self.notice or not api.nvim_buf_is_valid(self.notice) then
    self.notice = api.nvim_create_buf(false, true)
    local bo = vim.bo[self.notice]
    bo.bufhidden, bo.filetype = "hide", "rdbg_source"
    api.nvim_buf_set_lines(self.notice, 0, -1, false, { "No readable source for this frame" })
    bo.modifiable = false
  end
  bind(self, self.notice, nil)
end

-- dap calls this after loading the file and placing its own sign. Its jump
-- can precede stackTrace publication or target the top frame while inspecting
-- a caller. The session's selected frame is the sole routing authority.
function Source:switchbuf(_buf, _line, _column)
  if not self.disposed and self.layout:win("source") then
    self.refresh()
  end
end

function Source:dispose()
  self:detach()
  self.disposed = true
  if self.notice and api.nvim_buf_is_valid(self.notice) then
    api.nvim_buf_delete(self.notice, { force = true })
  end
end

function Source.new(opts)
  return setmetatable({
    id = "source",
    layout = opts.layout,
    refresh = opts.refresh,
    ns = api.nvim_create_namespace("rdbg.source"),
  }, Source)
end

return Source
