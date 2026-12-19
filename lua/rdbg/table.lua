-- One tree per inspector view. The provider owns data and requests; render never fetches.
-- new({id='locals'|'registers'|'watch', empty?, limit?, frame_key?, on_expand?})
-- :render(win, nodes, ctx) attaches an owned scratch buffer and returns visible rows.
-- Node: {name, key?, value?, type?, data?, expandable?, children?, loading?, error?}.
-- key overrides name for identity (e.g. raw watch expression); children=nil means
-- not fetched, {} means fetched and empty. Keep nodes immutable between renders.
-- opts.grid (Registers): top-level expandable nodes are collapsible groups
-- (first open by default, state kept across stops); their plain values reflow
-- into a "name = value" grid, one row per cell (row.grid, row.col..col_end).
-- :row(line) skips header/status lines and returns a line's first cell;
-- :row_at(line, col) resolves the cell under a 0-based byte column. Rows carry node, data, id, parent_id, line,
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

-- First actionable row on a buffer line (the first cell of a register grid line).
function Tree:row(line)
  local rows = self.lines and self.lines[line]
  local row = rows and rows[1]
  if row and row.node then
    return row
  end
end

-- Column-aware lookup: the grid cell under 0-based byte `col` (nearest cell
-- to the left; the first cell for nil or columns before it).
function Tree:row_at(line, col)
  local rows = self.lines and self.lines[line]
  if not rows or not col or #rows < 2 then
    return self:row(line)
  end
  local hit = rows[1]
  for _, row in ipairs(rows) do
    if row.col and col >= row.col then
      hit = row
    end
  end
  return hit
end

local function remember(self)
  if not attached(self) then
    return
  end
  local view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  local row = self:row_at(view.lnum, view.col)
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
  if not selected then
    for _, row in ipairs(self.rows) do
      if row.node and row.line then
        selected = row
        break
      end
    end
  end
  self.fallback = nil
  if selected and self.path and selected.id ~= self.path[1] then
    self.fallback = selected.id
    if not self.loading then
      self.path, self.fallback = nil, nil
    end
  end
  local line = selected and selected.line or (self.header + 1)
  local col = selected and selected.grid and selected.col + 1 or 0
  api.nvim_win_call(self.win, function()
    vim.fn.winrestview({ lnum = line, col = col, topline = math.max(1, line - (self.offset or 1)) })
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
  if not self.resized then
    self.resized = api.nvim_create_autocmd("WinResized", {
      callback = function()
        self:_reflow()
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

local function record(self, row, node)
  local id = row.id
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
end

-- Registers grid: only plain values become cells; compound values stay rows.
local function leaf(node)
  return not node.expandable
    and not (node.children and #node.children > 0)
    and node.value ~= nil
    and not node.error
    and not node.loading
    and not node.retry
end

local flag_bits = {
  cpsr = { { "N", 31 }, { "Z", 30 }, { "C", 29 }, { "V", 28 } },
  eflags = {
    { "CF", 0 }, { "PF", 2 }, { "AF", 4 }, { "ZF", 6 }, { "SF", 7 },
    { "TF", 8 }, { "IF", 9 }, { "DF", 10 }, { "OF", 11 },
  },
}
flag_bits.rflags = flag_bits.eflags

-- Decode a flags register value ("0x60001000" or decimal) into "N=0 Z=1 …".
function Tree.flags(name, value)
  local bits = flag_bits[tostring(name or ""):lower()]
  local text = tostring(value or ""):gsub("%s", "")
  local n = bits and (text:match("^0[xX]%x+$") and tonumber(text:sub(3), 16) or tonumber(text:match("^%d+$") or ""))
  if not n then
    return
  end
  local out = {}
  for _, bit in ipairs(bits) do
    table.insert(out, ("%s=%d"):format(bit[1], math.floor(n / 2 ^ bit[2]) % 2))
  end
  return table.concat(out, " ")
end

local function flatten(self, nodes, parent, depth)
  local counts = {}
  local entries = self.entries
  local function add(entry)
    table.insert(entries, entry)
    return self.header + #entries
  end
  local function make(node)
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
      expandable = expandable,
    }
    self.index[id] = row
    table.insert(self.rows, row)
    if node.loading then
      self.loading = true
    end
    record(self, row, node)
    return row
  end
  local function full()
    if #self.rows >= (self.opts.limit or 1000) then
      self.truncated = true
      return true
    end
  end
  local grid = self.opts.grid and parent ~= nil and self.index[parent].group
  local cells, flags = {}, {}
  for i, node in ipairs(nodes) do
    if full() then
      return
    end
    if grid and leaf(node) then
      local row = make(node)
      row.expanded, row.grid = false, true
      table.insert(cells, row)
      local decoded = Tree.flags(node.name, node.value)
      if decoded then
        table.insert(flags, { row = row, text = decoded })
      end
    else
      local row = make(node)
      local expanded = self.expanded[row.id]
      if self.opts.grid and not parent and row.expandable then
        row.group = true
        if expanded == nil then
          expanded = i == 1 -- default: first group open
        end
      end
      row.expanded = row.expandable and expanded or false
      row.line = add({ row = row })
      self.lines[row.line] = { row }
      if row.expanded then
        if node.children then
          flatten(self, node.children, row.id, depth + 1)
        elseif not node.error then
          self.loading = true
          local message = { message = "Loading…", depth = depth + 1 }
          table.insert(self.rows, message)
          add(message)
        end
      end
    end
  end
  if #cells == 0 then
    return
  end
  -- Reflow cells into as many columns as fit: "●name = value" plus a space.
  local width = api.nvim_win_get_width(self.win)
  -- Size columns by the most common value width (e.g. 0x + 16 hex digits).
  -- Values with appended symbols (pc/lr in CodeLLDB) get their own line below.
  local nw, counts, vw = 1, {}, 1
  for _, row in ipairs(cells) do
    nw = math.max(nw, vim.fn.strdisplaywidth(row.node.name))
    local w = vim.fn.strdisplaywidth(row.node.value or "")
    counts[w] = (counts[w] or 0) + 1
    if counts[w] > (counts[vw] or 0) or (counts[w] == counts[vw] and w > vw) then
      vw = w
    end
  end
  local wide = {}
  cells = vim.tbl_filter(function(row)
    if vim.fn.strdisplaywidth(row.node.value or "") > vw then
      table.insert(wide, row)
      return false
    end
    return true
  end, cells)
  local indent = 2
  local avail = math.max(1, width - indent)
  nw = math.min(nw, math.max(1, math.floor(avail / 3)))
  vw = math.max(1, math.min(vw, avail - nw - 4))
  local cw = 1 + nw + 3 + vw
  local cols = math.max(1, math.floor((avail + 1) / (cw + 1)))
  local entry
  for i, row in ipairs(cells) do
    if (i - 1) % cols == 0 then
      entry = { cells = {}, nw = nw, vw = vw, indent = indent }
      row.line = add(entry)
      self.lines[row.line] = entry.cells
    end
    row.line = self.header + #entries
    table.insert(entry.cells, row)
  end
  for _, row in ipairs(wide) do
    local own = math.max(1, math.min(vim.fn.strdisplaywidth(row.node.value), avail - nw - 4))
    entry = { cells = { row }, nw = nw, vw = own, indent = indent }
    row.line = add(entry)
    self.lines[row.line] = entry.cells
  end
  for _, flag in ipairs(flags) do
    add({ message = flag.row.node.name .. "  " .. flag.text, depth = 1, dim = true })
  end
  -- Compound rows (vectors) were emitted in place; plain values follow as a grid.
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
  -- One gutter cell carries the changed marker (paired with RdbgChanged).
  local w = math.max(0, width - 1)
  local t = math.min(math.floor(w / 4), math.max(0, w - 36))
  if t < 5 then
    t = 0
  end
  local e = math.floor((w - t) * 0.45)
  local v = w - t - e
  local lines, marks = {}, {}
  local function mark(line, first, last, group)
    if first < last then
      table.insert(marks, { line, first, last, group })
    end
  end
  if self.header > 0 then
    -- No trailing padding: listchars trail would paint it as "---".
    lines[1] = (" " .. cell("Name", e) .. cell("Value", v) .. cell("Type", t)):gsub("%s+$", "")
    mark(1, 0, #lines[1], "RdbgHeader")
  end
  local function gutter(row)
    return row.changed and "●" or " "
  end
  for _, entry in ipairs(self.entries) do
    local n = #lines + 1
    local row = entry.row
    if entry.message then
      local indent = string.rep(" ", math.min(entry.depth * 2, math.max(0, e - 5)))
      lines[n] = fit(" " .. indent .. entry.message, width)
      if entry.dim then
        mark(n, 0, #lines[n], "RdbgDim")
      end
    elseif entry.cells then
      local line = string.rep(" ", entry.indent - 1)
      for i, c in ipairs(entry.cells) do
        if i > 1 then
          line = line .. " "
        end
        c.col = #line
        line = line .. gutter(c)
        if c.changed then
          mark(n, c.col, #line, "RdbgChanged")
        end
        line = line .. cell(c.node.name, entry.nw) .. " = "
        local value, size = fit(c.node.value, entry.vw)
        c.value_col = #line
        line = line .. value
        c.value_end = #line
        if c.changed then
          mark(n, c.value_col, c.value_end, "RdbgChanged")
        end
        line = line .. string.rep(" ", entry.vw - size)
        c.col_end = #line
      end
      lines[n] = line:gsub("%s+$", "")
      for _, c in ipairs(entry.cells) do
        c.value_end = math.min(c.value_end, #lines[n])
      end
    else
      local node = row.node
      local indent = string.rep(" ", math.min(row.depth * 2, math.max(0, e - 5)))
      local glyph = "  "
      row.disclosure = nil
      if row.expandable and e >= 3 then
        glyph = row.expanded and "▾ " or "▸ "
        row.disclosure = 1 + #indent
      end
      local mark_ = gutter(row)
      local line
      if row.group then
        line = fit(mark_ .. indent .. glyph .. node.name, width)
        mark(n, 1 + #indent + #glyph, #line, "RdbgHeader")
      else
        local prefix = mark_ .. cell(indent .. glyph .. node.name, math.max(0, e - 1)) .. (e > 0 and " " or "")
        local value = node.error or (node.loading and "Loading…") or node.value
        local body, size = fit(value or "", v - (t > 0 and 1 or 0))
        line = prefix .. body
        row.value_col, row.value_end = #prefix, #line
        if node.error or row.changed then
          mark(n, #prefix, #line, node.error and "RdbgError" or "RdbgChanged")
        end
        if row.changed then
          mark(n, 0, #mark_, "RdbgChanged")
        end
        if t > 0 and node.type then
          line = line .. string.rep(" ", v - size)
          local start = #line
          line = line .. fit(node.type, t)
          mark(n, start, #line, "RdbgDim")
        end
      end
      lines[n] = line:gsub("%s+$", "")
      if row.value_end then
        row.value_end = math.min(row.value_end, #lines[n])
      end
    end
  end
  if self.truncated then
    lines[#lines + 1] = fit(" … more rows omitted", width)
  end
  if #lines == self.header then
    lines[#lines + 1] = fit(self.opts.empty or "No values", width)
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

local function layout(self)
  self.rows, self.index, self.loading, self.truncated = {}, {}, false, false
  self.entries, self.lines, self.header = {}, {}, self.opts.grid and 0 or 1
  flatten(self, self.nodes, nil, 0)
  paint(self)
  self.width = api.nvim_win_get_width(self.win)
end

function Tree:render(win, nodes, ctx)
  assert(not self.disposed)
  remember(self)
  attach(self, win == 0 and api.nvim_get_current_win() or win)
  self.record = begin_stop(self, ctx)
  self.nodes, self.ctx = nodes, ctx
  layout(self)
  return self.rows
end

-- Column widths and the register grid depend on the window width; redo the
-- layout from the same nodes when the window is resized (no new requests).
function Tree:_reflow()
  if self.disposed or not self.nodes or not attached(self) then
    return
  end
  if api.nvim_win_get_width(self.win) ~= self.width then
    remember(self)
    layout(self)
  end
end

local function target(self, row)
  if not attached(self) then
    return
  end
  if row then
    return self.index[row.id]
  end
  local cursor = api.nvim_win_get_cursor(self.win)
  return self:row_at(cursor[1], cursor[2])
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
    self.expanded[row.id] = false -- explicit: overrides a group's default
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
    border = require("config.popup").border(),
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

-- Copy a value to the unnamed and clipboard registers.
function Tree:yank(row)
  row = target(self, row)
  local value = row and not row.node.loading and (row.node.error or row.node.value)
  if value == nil then
    return false
  end
  vim.fn.setreg('"', value, "v")
  pcall(vim.fn.setreg, "+", value, "v")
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
  if self.resized then
    pcall(api.nvim_del_autocmd, self.resized)
    self.resized = nil
  end
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    api.nvim_buf_delete(self.buf, { force = true })
  end
end

return Tree
