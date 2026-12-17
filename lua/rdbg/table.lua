-- One tree per inspector view. The provider owns data and requests; render never fetches.
-- new({id='locals'|'registers'|'watch', empty?, limit?, frame_key?, on_expand?})
-- :render(win, nodes, ctx) attaches an owned scratch buffer and returns visible rows.
-- Node: {name, key?, value?, type?, data?, expandable?, children?, loading?, error?}.
-- key overrides name for identity (e.g. raw watch expression); children=nil means
-- not fetched, {} means fetched and empty. Keep nodes immutable between renders.
-- :row(line) skips header/status lines. Rows carry node, data, id, parent_id, line,
-- expanded, expandable, changed, disclosure (byte column), value_col and value_end
-- (zero-based, end exclusive). Bind row.expand/collapse/open to :expand/:collapse/
-- :open(row?) externally. on_expand(row) runs once on explicit lazy expansion;
-- on a new stop the provider should scan returned expanded rows for missing data.
-- frame_key(ctx) should return a stable call path, nil if ambiguous. Without it
-- we assume unique functions by source and name. :detach() retains view state.
local api = vim.api
local Tree = {}
Tree.__index = Tree

function Tree.new(opts)
  return setmetatable({
    opts = opts,
    ns = api.nvim_create_namespace("rdbg.table." .. opts.id),
    expanded = {},
    rows = {},
    current = {},
    previous = {},
    changes = {},
  }, Tree)
end

local function attached(self)
  return self.win and api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf
end

function Tree:row(line)
  local row = self.rows[line - 1]
  if row and row.node then
    return row
  end
end

local function remember(self)
  if not attached(self) then
    return
  end
  local view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  local row = self:row(view.lnum)
  if not row then
    return
  end
  -- While children reload, retain the intended deeper selection until the user moves.
  if row.id ~= self.fallback then
    self.path = {}
    while row do
      table.insert(self.path, row.id)
      row = self.index[row.parent_id]
    end
    self.offset = view.lnum - view.topline
  end
end

local function restore(self)
  local selected
  for _, id in ipairs(self.path or {}) do
    selected = self.index[id]
    if selected then
      break
    end
  end
  selected = selected or self:row(2)
  self.fallback = nil
  if selected and self.path and selected.id ~= self.path[1] then
    self.fallback = selected.id
    if not self.loading then
      self.path, self.fallback = nil, nil
    end
  end
  local line = selected and selected.line or 2
  api.nvim_win_call(self.win, function()
    vim.fn.winrestview({ lnum = line, col = 0, topline = math.max(1, line - (self.offset or 1)) })
  end)
end

local function attach(self, win)
  if not self.buf or not api.nvim_buf_is_valid(self.buf) then
    self.buf = api.nvim_create_buf(false, true)
    local bo = vim.bo[self.buf]
    bo.bufhidden, bo.undolevels = "hide", -1
    bo.filetype = "rdbg_" .. self.opts.id
    api.nvim_create_autocmd({ "BufWinLeave", "WinLeave", "CursorMoved" }, {
      buffer = self.buf,
      callback = function()
        remember(self)
      end,
    })
  end
  self.win = win
  if not attached(self) then
    api.nvim_win_set_buf(win, self.buf)
  end
  local wo = vim.wo[win][0]
  wo.wrap, wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, false, "no", "0"
  wo.scrolloff = 0
end

local function begin_stop(self, ctx)
  if ctx.phase and ctx.phase ~= "paused" then
    return false -- retain stale snapshot markers without recording new values
  end
  -- A stop notification can precede the stack. Do not advance the baseline
  -- with a loading screen or the preceding stop's stale rows.
  local frame = ctx.frame
  if not frame then
    if self.stop ~= ctx.stop_id then
      self.changes = {}
    end
    return false
  end
  local key
  if self.opts.frame_key then
    key = self.opts.frame_key(ctx)
  elseif frame.name then
    key = { frame.name, frame.source and frame.source.path }
  end
  local same = key ~= nil
    and self.session == ctx.session
    and self.run == ctx.session_id
    and self.thread == ctx.thread_id
    and vim.deep_equal(self.key, key)
  if not same or self.stop ~= ctx.stop_id then
    self.previous = same and self.stop and self.stop + 1 == ctx.stop_id and self.current or {}
    self.current, self.changes = {}, {}
  end
  self.session, self.run, self.thread, self.key, self.stop =
    ctx.session, ctx.session_id, ctx.thread_id, key, ctx.stop_id
  return true
end

local function flatten(self, nodes, parent, depth)
  local counts = {}
  for _, node in ipairs(nodes) do
    if #self.rows >= (self.opts.limit or 1000) then
      self.truncated = true
      return
    end
    local key = node.key or node.name
    counts[key] = (counts[key] or 0) + 1
    local id = (parent or "") .. ("/%d:%s:%d"):format(#key, key, counts[key])
    local expandable = node.expandable or (node.children ~= nil and #node.children > 0)
    local row = {
      node = node,
      data = node.data,
      id = id,
      parent_id = parent,
      depth = depth,
      line = #self.rows + 2,
      expandable = expandable,
      expanded = expandable and self.expanded[id] or false,
    }
    self.index[id] = row
    table.insert(self.rows, row)
    if node.loading then
      self.loading = true
    end
    if not node.loading and not node.error and node.value ~= nil then
      -- Freeze the marker on first observation; edits update next stop's baseline only.
      if self.record then
        if self.current[id] == nil then
          self.changes[id] = self.previous[id] ~= nil and self.previous[id] ~= node.value
        end
        self.current[id] = node.value
      end
      row.changed = self.changes[id] or false
    end
    if row.expanded then
      if node.children then
        flatten(self, node.children, id, depth + 1)
      elseif not node.error then
        self.loading = true
        table.insert(self.rows, { message = "Loading…", depth = depth + 1 })
      end
    end
  end
end

-- Neovim columns are display cells; extmark ranges are bytes. Never split UTF-8.
local function fit(text, width)
  if width <= 0 then
    return "", 0
  end
  text = tostring(text or ""):gsub("%c", " ")
  local size = vim.fn.strdisplaywidth(text)
  if size <= width then
    return text, size
  end
  local suffix = vim.o.ambiwidth == "double" and "." or "…"
  local lo, hi = 0, width
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    local prefix = vim.fn.strcharpart(text, 0, mid, true)
    if vim.fn.strdisplaywidth(prefix) < width then
      lo = mid
    else
      hi = mid - 1
    end
  end
  text = vim.fn.strcharpart(text, 0, lo, true) .. suffix
  return text, vim.fn.strdisplaywidth(text)
end

local function cell(text, width)
  local clipped, size = fit(text, width)
  return clipped .. string.rep(" ", width - size)
end

local function paint(self)
  local width = api.nvim_win_get_width(self.win)
  local t = math.min(math.floor(width / 4), math.max(0, width - 36))
  if t < 5 then
    t = 0
  end
  local e = math.floor((width - t) * 0.45)
  local v = width - t - e
  local lines = { cell("Expression", e) .. cell("Value", v) .. cell("Type", t) }
  local marks = {}
  local function mark(line, first, last, group)
    if first < last then
      table.insert(marks, { line, first, last, group })
    end
  end
  for _, row in ipairs(self.rows) do
    local indent = string.rep(" ", math.min(row.depth * 2, math.max(0, e - 5)))
    local node = row.node
    if not node then
      lines[#lines + 1] = fit(indent .. row.message, width)
    else
      local glyph = "  "
      if row.expandable and e >= 3 then
        glyph = row.expanded and "- " or "+ "
        row.disclosure = #indent
      end
      local prefix = cell(indent .. glyph .. node.name, math.max(0, e - 1)) .. (e > 0 and " " or "")
      local value = node.error or (node.loading and "Loading…") or node.value
      local marker = row.changed and "* " or "  "
      local body, size = fit(marker .. (value or ""), v - (t > 0 and 1 or 0))
      local line = prefix .. body
      row.value_col, row.value_end = #prefix, #line
      if node.error or row.changed then
        mark(row.line, #prefix, #line, node.error and "RdbgError" or "RdbgChanged")
      end
      if t > 0 and node.type then
        line = line .. string.rep(" ", v - size)
        local start = #line
        line = line .. fit(node.type, t)
        mark(row.line, start, #line, "RdbgType")
      end
      lines[#lines + 1] = line
    end
  end
  if self.truncated then
    lines[#lines + 1] = fit("… more rows omitted", width)
  end
  if #lines == 1 then
    lines[2] = fit(self.opts.empty or "No values", width)
  end
  local buf = self.buf
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, self.ns, m[1] - 1, m[2], { end_col = m[3], hl_group = m[4] })
  end
  restore(self)
end

function Tree:render(win, nodes, ctx)
  assert(not self.disposed)
  remember(self)
  attach(self, win == 0 and api.nvim_get_current_win() or win)
  self.record = begin_stop(self, ctx)
  self.nodes, self.ctx = nodes, ctx
  self.rows, self.index, self.loading, self.truncated = {}, {}, false, false
  flatten(self, nodes, nil, 0)
  paint(self)
  return self.rows
end

local function target(self, row)
  if not attached(self) then
    return
  end
  if row then
    return self.index[row.id]
  end
  return self:row(api.nvim_win_get_cursor(self.win)[1])
end

function Tree:expand(row)
  row = target(self, row)
  if not row or not row.expandable or row.expanded then
    return false
  end
  self.expanded[row.id] = true
  self:render(self.win, self.nodes, self.ctx)
  if not row.node.children and self.opts.on_expand then
    self.opts.on_expand(self.index[row.id])
  end
  return true
end

function Tree:collapse(row)
  row = target(self, row)
  if not row then
    return false
  end
  if row.expanded then
    self.expanded[row.id] = nil
    self:render(self.win, self.nodes, self.ctx)
  elseif row.parent_id then
    api.nvim_win_set_cursor(self.win, { self.index[row.parent_id].line, 0 })
  else
    return false
  end
  return true
end

function Tree:open(row)
  if self.inspector and api.nvim_win_is_valid(self.inspector) then
    return false
  end
  row = target(self, row)
  if not row or row.node.loading then
    return false
  end
  local value = row.node.error or row.node.value
  if value == nil then
    return false
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "rdbg_value"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(value, "\n", { plain = true }))
  vim.bo[buf].modifiable = false
  local width, height = math.max(1, vim.o.columns - 8), math.max(1, vim.o.lines - 8)
  local origin = api.nvim_get_current_win()
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = 2,
    col = 3,
    width = width,
    height = height,
    style = "minimal",
    border = "single",
    title = " Value · y copy · Esc close ",
  })
  self.inspector = win
  vim.wo[win].wrap = true
  local function close()
    api.nvim_win_close(win, true)
    if api.nvim_win_is_valid(origin) then
      api.nvim_set_current_win(origin)
    end
  end
  local opts = { buffer = buf, silent = true }
  vim.keymap.set("n", "<Esc>", close, opts)
  vim.keymap.set("n", "q", close, opts)
  vim.keymap.set("n", "y", function()
    vim.fn.setreg('"', value, "v")
  end, opts)
  vim.keymap.set("n", "j", "gj", opts)
  vim.keymap.set("n", "k", "gk", opts)
  return true
end

function Tree:detach()
  remember(self)
  self.win = nil
  if self.inspector and api.nvim_win_is_valid(self.inspector) then
    api.nvim_win_close(self.inspector, true)
  end
  self.inspector = nil
end

function Tree:dispose()
  if self.disposed then
    return
  end
  self:detach()
  self.disposed = true
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    api.nvim_buf_delete(self.buf, { force = true })
  end
end

return Tree
