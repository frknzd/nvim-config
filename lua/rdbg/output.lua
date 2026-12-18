-- Output and REPL panels for the console pane.
--
-- Output.new({id='output', session=session, layout=layout, refresh=refresh})
--   Collects DAP `output` events per dap.Session (any session, even before
--   focus or layout) into bounded scratch buffers. Shows the focused session's
--   integrated terminal (session.term_buf, which also covers nvim-dap's
--   terminal pool reuse) or else its event log. Never changes focus.
--   :terminal_win_cmd(config) -> buf   (session.new({terminal_win_cmd=...}))
--   :input() -> ok, reason?            (output.input: terminal mode for stdin)
--   :unread() -> integer               (lines added while scrolled up)
-- Output.new({id='repl', ..., repl=require('dap.repl')?})
--   Shows nvim-dap's native REPL buffer in the console window without
--   dap.repl.open(), so dap never tracks, scrolls or closes our window.
-- Output.toggle(layout) -> ok          (repl.toggle / <leader>dr: swap REPL
--   with Output in place; never kills the debuggee or closes windows)
local api = vim.api
local M = {}
local Panel = {}
Panel.__index = Panel
local Repl = {}
Repl.__index = Repl
local count = 0

local function scratch(ft)
  local buf = api.nvim_create_buf(false, true)
  local bo = vim.bo[buf]
  bo.bufhidden, bo.swapfile, bo.undolevels, bo.modifiable = "hide", false, -1, false
  bo.filetype = ft
  return buf
end

-- Window-local values scoped to this buffer in this window (:setlocal), so
-- the window regains its previous values when another view is shown.
local function winopts(win, extra)
  local wo = vim.wo[win][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
  for k, v in pairs(extra or {}) do
    wo[k] = v
  end
end

local function valid(buf)
  return buf and api.nvim_buf_is_valid(buf)
end

local function terminal(buf)
  return valid(buf) and vim.bo[buf].buftype == "terminal"
end

local function running(buf)
  local chan = vim.bo[buf].channel
  return chan and chan > 0 and vim.fn.jobwait({ chan }, 0)[1] == -1
end

local function attached(self)
  return self.win
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_tabpage(self.win) == self.tab
    and self.layout:win(self.id) == self.win
end

-- Output ---------------------------------------------------------------

function Panel:_record(s)
  local r = self.records[s]
  if r then
    return r
  end
  r = { session = s, pending = {}, partial = false, empty = true, last_len = 0, unread = 0, follow = true }
  self.records[s] = r
  table.insert(self.order, s)
  -- Bound retained sessions; never evict what is shown or focused.
  local i = 1
  while #self.order > self.max_sessions and i <= #self.order do
    local old = self.records[self.order[i]]
    if old == r or old == self.shown or old.session == self.last or old.session == self.dap.session() then
      i = i + 1
    else
      table.remove(self.order, i)
      self.records[old.session] = nil
      if valid(old.buf) then
        api.nvim_buf_delete(old.buf, { force = true })
      end
    end
  end
  return r
end

function Panel:_term(r)
  local s = r.session
  if terminal(s.term_buf) then
    return s.term_buf
  end
  if terminal(r.term) then
    return r.term
  end
end

function Panel:_log(r)
  if not valid(r.buf) then
    r.buf = scratch("rdbg_output")
    r.empty, r.partial, r.last_len, r.view = true, false, 0, nil
  end
  return r.buf
end

-- Window currently displaying this record's log, if any.
function Panel:_showing(r)
  if attached(self) and r.buf and api.nvim_win_get_buf(self.win) == r.buf then
    return self.win
  end
end

local function feeder(r, max_line)
  local st = { append = "", add = {}, errs = {}, partial = r.partial, append_err = false }
  -- Bound long lines by bytes without splitting a UTF-8 character.
  local function boundary(p, first, room)
    local last = math.min(#p, first + room - 1)
    while last >= first and p:byte(last + 1) and p:byte(last + 1) >= 128 and p:byte(last + 1) < 192 do
      last = last - 1
    end
    return last
  end
  local function newline(p, err)
    local first = 1
    repeat
      local last = boundary(p, first, math.max(4, max_line))
      if last < first then -- malformed input must still make progress
        last = first
      end
      table.insert(st.add, p:sub(first, last))
      if err and p ~= "" then
        st.errs[#st.add] = true
      end
      first = last + 1
    until first > #p
  end
  local function extend(p, err)
    local len = #st.add > 0 and #st.add[#st.add] or r.last_len + #st.append
    local room = math.max(0, max_line - len)
    local last = boundary(p, 1, room)
    local head, rest = p:sub(1, last), p:sub(last + 1)
    if #st.add > 0 then
      st.add[#st.add] = st.add[#st.add] .. head
      st.errs[#st.add] = st.errs[#st.add] or (err and head ~= "") or nil
    else
      st.append = st.append .. head
      st.append_err = st.append_err or (err and head ~= "")
    end
    if rest ~= "" then
      newline(rest, err)
    end
  end
  function st.feed(text, err)
    local parts = vim.split((text:gsub("\r\n", "\n")), "\n", { plain = true })
    for i, p in ipairs(parts) do
      local last = i == #parts
      if last and p == "" then
        break
      end
      if st.partial and i == 1 then
        extend(p, err)
      else
        newline(p, err)
      end
      st.partial = last
    end
    if #parts > 1 and parts[#parts] == "" then
      st.partial = false
    end
  end
  return st
end

function Panel:_flush(r)
  if #r.pending == 0 then
    return
  end
  local chunks = r.pending
  r.pending = {}
  local st = feeder(r, self.max_line)
  for _, c in ipairs(chunks) do
    st.feed(c[1], c[2])
  end
  local buf = self:_log(r)
  local win = self:_showing(r)
  local before = r.empty and 0 or api.nvim_buf_line_count(buf)
  local view = win and api.nvim_win_call(win, vim.fn.winsaveview)
  local follow = r.follow
  if view then
    follow = view.lnum >= math.max(before, 1)
  end
  local bo = vim.bo[buf]
  bo.modifiable = true
  if st.append ~= "" then
    api.nvim_buf_set_text(buf, before - 1, r.last_len, before - 1, r.last_len, { st.append })
    if st.append_err then
      api.nvim_buf_set_extmark(buf, self.ns, before - 1, 0, { line_hl_group = "RdbgError" })
    end
    r.last_len = r.last_len + #st.append
  end
  local base = before
  if #st.add > 0 then
    if r.empty then
      api.nvim_buf_set_lines(buf, 0, -1, false, st.add)
      base = 0
    else
      api.nvim_buf_set_lines(buf, before, before, false, st.add)
    end
    r.empty, r.last_len = false, #st.add[#st.add]
    for i in pairs(st.errs) do
      api.nvim_buf_set_extmark(buf, self.ns, base + i - 1, 0, { line_hl_group = "RdbgError" })
    end
  end
  r.partial = st.partial
  local total = api.nvim_buf_line_count(buf)
  local trim = total - self.max_lines
  if trim > 0 then
    api.nvim_buf_set_lines(buf, 0, trim, false, {})
    total = self.max_lines
  else
    trim = 0
  end
  bo.modifiable = false
  r.follow = follow
  if not follow then
    r.unread = math.min(self.max_lines, r.unread + #st.add)
  end
  -- Follow the tail only when already there; otherwise keep the same text
  -- under the cursor even when old lines are trimmed above it.
  local function shift(v)
    v.lnum, v.topline = math.max(1, v.lnum - trim), math.max(1, v.topline - trim)
    return v
  end
  if win then
    if follow then
      local height = api.nvim_win_get_height(win)
      view = { lnum = total, col = 0, topline = math.max(1, total - height + 1), leftcol = view.leftcol }
    else
      view = shift(view)
    end
    api.nvim_win_call(win, function()
      vim.fn.winrestview(view)
    end)
  elseif r.view and trim > 0 then
    shift(r.view)
  end
  self:_marks(r)
end

function Panel:_schedule()
  if self.scheduled then
    return
  end
  self.scheduled = true
  vim.schedule(function()
    self.scheduled = false
    if self.disposed then
      return
    end
    for _, r in pairs(self.records) do
      self:_flush(r)
    end
    if self.dirty then
      self.dirty = false
      self.refresh()
    end
  end)
end

function Panel:_output(s, body)
  if self.disposed or type(body) ~= "table" or type(body.output) ~= "string" or body.output == "" then
    return
  end
  if body.category == "telemetry" then
    return
  end
  local r = self:_record(s)
  table.insert(r.pending, { body.output, body.category == "stderr" })
  if #r.pending >= 1024 then
    self:_flush(r)
  else
    self:_schedule()
  end
end

-- Unread indicator at the bottom visible line and final status below the
-- last line. Both are virtual text: program output is never altered.
function Panel:_marks(r)
  local buf = r.buf
  if not valid(buf) then
    return
  end
  api.nvim_buf_clear_namespace(buf, self.marks, 0, -1)
  local win = self:_showing(r)
  if win and r.unread > 0 then
    local bot = api.nvim_win_call(win, function()
      return vim.fn.line("w$")
    end)
    local text = (" [+%d new] "):format(r.unread)
    api.nvim_buf_set_extmark(buf, self.marks, math.max(bot, 1) - 1, 0, {
      virt_text = { { text, "RdbgChanged" } },
      virt_text_pos = "right_align",
    })
  end
  local last = api.nvim_buf_line_count(buf) - 1
  if r.final then
    api.nvim_buf_set_extmark(buf, self.marks, last, 0, { virt_lines = { { { r.final, "RdbgExit" } } } })
  elseif r.empty then
    api.nvim_buf_set_extmark(buf, self.marks, 0, 0, { virt_text = { { "No program output", "Comment" } } })
  end
end

-- Cursor on the last line means "at tail": follow and clear unread.
function Panel:_track()
  local r = self.shown
  local win = r and self:_showing(r)
  if not win then
    return
  end
  local line = api.nvim_win_get_cursor(win)[1]
  local follow = line >= api.nvim_buf_line_count(r.buf)
  if follow ~= r.follow or (follow and r.unread > 0) then
    r.follow = follow
    if follow then
      r.unread = 0
    end
  end
  self:_marks(r)
end

function Panel:_save()
  local r = self.shown
  if r and self.win and api.nvim_win_is_valid(self.win) and r.buf and api.nvim_win_get_buf(self.win) == r.buf then
    self:_track()
    r.view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  end
end

-- Neovim shrinks the rightmost split before VimResized. Even a moment
-- at one column can permanently truncate the terminal's existing lines.
-- Unlike the options in winopts, winfixwidth follows the window, not the buffer.
function Panel:_protect_width(term)
  local win = self.win
  if term and not vim.wo[win].winfixwidth then
    vim.wo[win].winfixwidth = true
    self.fixed_width = true
  elseif not term and self.fixed_width then
    if api.nvim_win_is_valid(win) then
      vim.wo[win].winfixwidth = false
    end
    self.fixed_width = nil
  end
end

function Panel:_bind(r)
  local term = r and self:_term(r)
  local target = term or (r and self:_log(r)) or self.placeholder
  local win = self.win
  if api.nvim_win_get_buf(win) == target and self.shown == r and self.bound == target then
    return
  end
  if self.bound ~= target or self.shown ~= r then
    self:_save()
  end
  self.shown, self.bound = r, target
  if api.nvim_win_get_buf(win) ~= target then
    api.nvim_win_set_buf(win, target)
  end
  self:_protect_width(term)
  winopts(win, term and { list = false, spell = false } or nil)
  if r and not term then
    local total = api.nvim_buf_line_count(target)
    local view = r.view
    if r.follow or not view then
      local height = api.nvim_win_get_height(win)
      view = { lnum = total, col = 0, topline = math.max(1, total - height + 1) }
    end
    api.nvim_win_call(win, function()
      vim.fn.winrestview(view)
    end)
  end
end

function Panel:attach(win)
  if self.disposed or (self.win == win and attached(self)) then
    return
  end
  self:detach()
  self.win, self.tab, self.bound = win, api.nvim_win_get_tabpage(win), nil
  self:render(self.session:context())
end

function Panel:detach()
  self:_save()
  self:_protect_width(nil)
  local r = self.shown
  self.win, self.bound = nil, nil
  if r and valid(r.buf) then
    self:_marks(r)
  end
end

local finals = { exited = true, disconnected = true, error = true }

function Panel:render(ctx)
  if self.disposed then
    return
  end
  local s = ctx.session
  if s then
    self.last = s
  end
  s = s or self.last
  local r = s and self:_record(s)
  if r then
    if finals[ctx.phase] then
      local status = ctx.phase .. (ctx.exit_code ~= nil and (" " .. ctx.exit_code) or "")
      r.final = "-- " .. status .. " --"
    elseif ctx.session == s then
      r.final = nil
    end
    self:_flush(r)
  end
  if not attached(self) then
    return
  end
  self:_bind(r)
  if r and r.buf and self.bound == r.buf then
    self:_track()
  end
end

function Panel:row()
  return nil
end

-- nvim-dap calls this from run_in_terminal for the focused session when its
-- terminal pool is empty. Return only the buffer: dap then neither creates a
-- window nor mutates our window options. The buffer survives hiding.
function Panel:terminal_win_cmd()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].scrollback = self.scrollback
  local s = self.dap.session()
  if s then
    self:_record(s).term = buf
  end
  self.dirty = true
  self:_schedule()
  return buf
end

function Panel:input()
  if not attached(self) then
    return false, "Output is not visible"
  end
  local term = self.shown and self:_term(self.shown)
  if not term or api.nvim_win_get_buf(self.win) ~= term then
    return false, "Program has no terminal; use the REPL"
  end
  if not running(term) then
    return false, "Program has exited"
  end
  api.nvim_set_current_win(self.win)
  vim.cmd.startinsert()
  return true
end

function Panel:unread()
  return self.shown and self.shown.unread or 0
end

-- The log buffer of a session (for tests and composition), never a terminal.
function Panel:buffer(s)
  local r = self.records[s]
  if r then
    self:_flush(r)
    return r.buf
  end
end

function Panel:dispose()
  if self.disposed then
    return
  end
  self:detach()
  self.disposed = true
  local listeners = self.dap.listeners.after.event_output
  if listeners[self.key] == self.listener then
    listeners[self.key] = nil
  end
  pcall(api.nvim_del_augroup_by_id, self.augroup)
  -- Delete only our logs; terminals belong to nvim-dap's pool and deleting
  -- them would kill the debuggee.
  for _, r in pairs(self.records) do
    if valid(r.buf) then
      api.nvim_buf_delete(r.buf, { force = true })
    end
  end
  if valid(self.placeholder) then
    api.nvim_buf_delete(self.placeholder, { force = true })
  end
  self.records, self.order, self.shown, self.last = {}, {}, nil, nil
end

local function output(opts)
  count = count + 1
  local session = opts.session
  local self = setmetatable({
    id = "output",
    session = session,
    layout = opts.layout,
    dap = opts.dap or session.dap,
    refresh = opts.refresh or function() end,
    max_lines = opts.max_lines or 10000,
    max_line = opts.max_line or 8192,
    max_sessions = opts.max_sessions or 4,
    scrollback = opts.scrollback or 10000,
    ns = api.nvim_create_namespace("rdbg.output"),
    marks = api.nvim_create_namespace("rdbg.output.marks"),
    records = {},
    order = {},
    key = "rdbg.output." .. count,
    placeholder = scratch("rdbg_output"),
  }, Panel)
  api.nvim_buf_set_extmark(self.placeholder, self.marks, 0, 0, { virt_text = { { "No program output", "Comment" } } })
  self.listener = function(s, body)
    self:_output(s, body)
  end
  self.dap.listeners.after.event_output[self.key] = self.listener
  self.augroup = api.nvim_create_augroup(self.key, {})
  api.nvim_create_autocmd({ "CursorMoved", "WinScrolled", "WinResized" }, {
    group = self.augroup,
    callback = function(ev)
      local win = self.win
      if win and (api.nvim_get_current_win() == win or tonumber(ev.match) == win) and attached(self) then
        self:_track()
      end
    end,
  })
  return self
end

-- REPL -----------------------------------------------------------------

function Repl:_buf()
  if valid(self.buf) and vim.bo[self.buf].filetype == "dap-repl" then
    return self.buf
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "dap-repl" then
      self.buf = buf
      return buf
    end
  end
  -- Native output appends create the buffer the same way, without a window.
  local repl = self.repl or require("dap.repl")
  self.repl = repl
  repl.append("", "$", { newline = false })
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "dap-repl" then
      self.buf = buf
      local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
      if #lines == 2 and lines[1] == "" then
        api.nvim_buf_set_lines(buf, 0, 1, false, {})
      end
      return buf
    end
  end
end

function Repl:attach(win)
  if self.disposed then
    return
  end
  self.win, self.tab = win, api.nvim_win_get_tabpage(win)
  self:render()
end

function Repl:render()
  if self.disposed or not attached(self) then
    return
  end
  local buf = self:_buf()
  if buf and api.nvim_win_get_buf(self.win) ~= buf then
    api.nvim_win_set_buf(self.win, buf)
    winopts(self.win, { signcolumn = "auto", wrap = false })
    local last = api.nvim_buf_line_count(buf)
    api.nvim_win_set_cursor(self.win, { last, 0 })
  end
end

function Repl:row()
  return nil
end

function Repl:detach()
  self.win = nil
end

-- The REPL buffer belongs to nvim-dap; never delete it.
function Repl:dispose()
  self:detach()
  self.disposed = true
end

function M.new(opts)
  if opts.id == "repl" then
    return setmetatable({ id = "repl", layout = opts.layout, session = opts.session, repl = opts.repl }, Repl)
  end
  assert(opts.id == "output" or opts.id == nil, "output panel id")
  return output(opts)
end

-- Swap REPL and Output in place. Showing the REPL is an explicit request and
-- focuses it; hiding it returns focus to where it was unless that was the
-- REPL window itself, which keeps focus and now shows Output.
function M.toggle(layout)
  local win = layout:win("repl")
  if not win then
    layout:show_view("repl")
    return true
  end
  local current = api.nvim_get_current_win()
  layout:show_view("output")
  if current ~= win and api.nvim_win_is_valid(current) then
    api.nvim_set_current_win(current)
  end
  return true
end

return M
