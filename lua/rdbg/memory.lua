-- DAP memoryReference is opaque. Only page offsets go through Lua numbers;
-- row addresses add the row offset to the exact base returned by readMemory
-- using nibble arithmetic, so 64-bit addresses never lose precision.
local api = vim.api
local Panel = {}
Panel.__index = Panel
local count = 128
local prompt = "Press m on a variable or register, or a to go to an address"
local ns = api.nvim_create_namespace("rdbg.memory")

-- `width` is the display cell width of one value.
local formats = {
  { name = "1-byte hex", unit = 1, kind = "hex", width = 2 },
  { name = "2-byte hex", unit = 2, kind = "hex", width = 4 },
  { name = "4-byte hex", unit = 4, kind = "hex", width = 8 },
  { name = "8-byte hex", unit = 8, kind = "hex", width = 16 },
  { name = "4-byte int", unit = 4, kind = "int", width = 11 },
  { name = "8-byte int", unit = 8, kind = "int", width = 20 },
  { name = "4-byte float", unit = 4, kind = "float", width = 14, fmt = "%.7g" },
  { name = "8-byte float", unit = 8, kind = "float", width = 23, fmt = "%.15g" },
}
Panel.formats = formats

-- Addresses as little-endian nibble arrays ("0x…" hex or plain decimal).
local function parse(address)
  if type(address) ~= "string" then
    return
  end
  local s = vim.trim(address)
  local digits = s:match("^0[xX](%x+)$")
  if digits then
    local n = {}
    for i = #digits, 1, -1 do
      n[#n + 1] = tonumber(digits:sub(i, i), 16)
    end
    return n
  end
  if not s:match("^%d+$") or #s > 64 then
    return
  end
  local n = { 0 }
  for i = 1, #s do
    local carry = tonumber(s:sub(i, i))
    for j = 1, #n do
      local v = n[j] * 10 + carry
      n[j], carry = v % 16, math.floor(v / 16)
    end
    while carry > 0 do
      n[#n + 1], carry = carry % 16, math.floor(carry / 16)
    end
  end
  return n
end

local function significant(n)
  local len = #n
  while len > 1 and n[len] == 0 do
    len = len - 1
  end
  return len
end

local function hex(n, width)
  local t = {}
  for i = significant(n), 1, -1 do
    t[#t + 1] = ("%X"):format(n[i])
  end
  local s = table.concat(t)
  return "0x" .. string.rep("0", (width or 0) - #s) .. s
end

-- Exact `base + offset` (offset: small non-negative integer) as "0x…" hex,
-- wrapping at 64 bits for 64-bit bases. nil when base is not an address.
function Panel.address(base, offset, digits)
  local n = parse(base)
  if not n then
    return
  end
  local wrap = significant(n) <= 16
  local carry = offset or 0
  for i = 1, #n do
    local v = n[i] + carry
    n[i], carry = v % 16, math.floor(v / 16)
  end
  while carry > 0 do
    n[#n + 1], carry = carry % 16, math.floor(carry / 16)
  end
  if wrap then
    for i = #n, 17, -1 do
      n[i] = nil
    end
  end
  return hex(n, digits)
end

local function unsigned(bytes)
  local be = {}
  for i = #bytes, 1, -1 do
    be[#be + 1] = bytes[i]
  end
  local digits = {}
  repeat
    local rem, more = 0, false
    for i = 1, #be do
      local v = rem * 256 + be[i]
      be[i], rem = math.floor(v / 10), v % 10
      more = more or be[i] ~= 0
    end
    digits[#digits + 1] = rem
  until not more
  return table.concat(digits):reverse()
end

local function signed(bytes)
  if bytes[#bytes] < 128 then
    return unsigned(bytes)
  end
  local neg, carry = {}, 1
  for i = 1, #bytes do
    local v = 255 - bytes[i] + carry
    neg[i], carry = v % 256, math.floor(v / 256)
  end
  return "-" .. unsigned(neg)
end

local function u32(b, i)
  return b[i] + b[i + 1] * 256 + b[i + 2] * 65536 + b[i + 3] * 16777216
end

local function float(bytes, fmt)
  local wide = #bytes == 8
  local hi, lo = u32(bytes, wide and 5 or 1), wide and u32(bytes, 1) or 0
  local ebits, mbits, hbits = wide and 11 or 8, wide and 52 or 23, wide and 20 or 23
  local negative = hi >= 2 ^ 31
  hi = hi % 2 ^ 31
  local exp = math.floor(hi / 2 ^ hbits)
  local mant = (hi % 2 ^ hbits) * (wide and 2 ^ 32 or 1) + lo
  local bias = 2 ^ (ebits - 1) - 1
  if exp == 2 ^ ebits - 1 then
    return mant ~= 0 and "nan" or negative and "-inf" or "inf"
  end
  local v = exp == 0 and math.ldexp(mant, 1 - bias - mbits) or math.ldexp(mant + 2 ^ mbits, exp - bias - mbits)
  return fmt:format(negative and -v or v)
end

-- One value from little-endian bytes (nil entries are unreadable).
local function cell(fmt, bytes, missing)
  if fmt.kind == "hex" then
    local t = {}
    for i = fmt.unit, 1, -1 do
      t[#t + 1] = bytes[i] and ("%02X"):format(bytes[i]) or "??"
    end
    return table.concat(t)
  end
  local text = missing and "??" or fmt.kind == "int" and signed(bytes) or float(bytes, fmt.fmt)
  return string.rep(" ", fmt.width - #text) .. text
end
Panel.cell = cell

function Panel.new(opts)
  return setmetatable({
    id = opts.id,
    layout = opts.layout,
    session = opts.session,
    refresh = opts.refresh,
    format = 1,
    snaps = {},
  }, Panel)
end

local function attached(self)
  return self.win
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_tabpage(self.win) == self.tab
    and self.layout:win(self.id) == self.win
    and api.nvim_win_get_buf(self.win) == self.buf
end

local function cancel(self)
  if self.evaluating then
    -- An interrupted evaluation is retried on the next render.
    self.generation, self.evaluating = nil, nil
  end
  self.token = nil
  if self.cancel then
    self.cancel()
    self.cancel = nil
  end
end

function Panel:detach()
  cancel(self)
  if self.resize then
    api.nvim_del_autocmd(self.resize)
    self.resize = nil
  end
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
    bo.filetype = "rdbg_memory"
    -- A terminal shrink can clamp the old cursor before layout rebuilds the split.
    api.nvim_create_autocmd("CursorMoved", {
      buffer = self.buf,
      callback = function()
        if attached(self) and api.nvim_get_current_win() == self.win then
          self.view = vim.fn.winsaveview()
        end
      end,
    })
    self.view, self.drawn = nil, nil
  end
  self.resize = api.nvim_create_autocmd("WinResized", {
    callback = function()
      if attached(self) and self.result then
        self.refresh()
      end
    end,
  })
  self.win, self.tab = win, api.nvim_win_get_tabpage(win)
  api.nvim_win_set_buf(win, self.buf)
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
  return self.rows and self.rows[line]
end

function Panel:supported(ctx)
  if ctx.phase ~= "paused" or not ctx.session then
    return false, "Pause to inspect memory"
  end
  if ctx.capabilities.supportsReadMemoryRequest ~= true then
    return false, "Adapter does not support memory reads"
  end
  return true
end

local function current(self, ctx)
  return self.ref and self.generation == ctx.generation and self:supported(ctx)
end

-- State (expression, reference, result) belongs to this run and generation.
local function fresh(self, ctx)
  return self.generation == ctx.generation and self.run == ctx.session_id and self:supported(ctx)
end

function Panel:can_page(ctx, delta)
  if not attached(self) or not current(self, ctx) then
    return false, "Select a current memory reference first"
  end
  return math.abs(self.offset + delta * count) < 2 ^ 31, "Memory offset outside DAP range"
end

local function own(self, ctx)
  if self.run ~= ctx.session_id then
    self.snaps, self.seen, self.result = {}, 0, nil
  end
  self.run, self.generation = ctx.session_id, ctx.generation
end

-- `expr` (optional) is remembered and re-evaluated on every new stop.
function Panel:inspect(ctx, ref, offset, expr)
  cancel(self)
  own(self, ctx)
  self.ref, self.offset, self.need = ref, offset or 0, true
  if expr ~= nil then
    self.expr = expr
  end
  self.result, self.view = nil, nil
  self.refresh()
end

function Panel:page(ctx, delta)
  self:inspect(ctx, self.ref, self.offset + delta * count)
end

-- Address literal (`0x…`) or any expression evaluated in the selected frame.
function Panel:go(ctx, text)
  text = type(text) == "string" and vim.trim(text) or ""
  if text == "" or text:find("[\r\n]") then
    return false, "Enter an address or expression"
  end
  local ok, reason = self:supported(ctx)
  if not ok then
    return false, reason
  end
  cancel(self)
  self.expr, self.generation, self.ref = text, nil, nil
  self.result, self.view = nil, nil
  self.refresh()
  return true
end

function Panel:cycle_format()
  self.format = self.format % #formats + 1
  self.refresh()
  return true
end

local function reference(body)
  if type(body) ~= "table" then
    return
  end
  local ref = body.memoryReference
  if type(ref) == "string" and ref:find("%S") and not ref:find("%c") and #ref <= 128 then
    return ref
  end
  local result = type(body.result) == "string" and body.result or ""
  local address = result:match("0[xX]%x+")
  if address then
    return address
  end
  local decimal = result:match("^%s*(%d+)%s*$")
  return decimal and Panel.address(decimal, 0)
end

local function clean(text)
  return (tostring(text):sub(1, 256):gsub("%c", " "))
end

local function evaluate(self, ctx)
  cancel(self)
  own(self, ctx)
  self.ref, self.offset, self.need = nil, 0, false
  local literal = self.expr:match("^0[xX]%x+$")
  if literal then
    self.ref, self.need = literal, true
    return
  end
  local token, expr = {}, self.expr
  self.token, self.evaluating = token, true
  local args = { expression = expr, context = "watch", frameId = ctx.frame and ctx.frame.id }
  self.cancel = self.session:request(ctx, "evaluate", args, function(err, body)
    if self.token ~= token then
      return
    end
    self.token, self.cancel, self.evaluating = nil, nil, nil
    if err then
      self.result = { message = "Cannot evaluate: " .. clean(type(err) == "table" and err.message or err) }
    else
      self.ref = reference(body)
      self.need = self.ref ~= nil
      if not self.ref then
        self.result = { message = "Expression has no memory address" }
      end
    end
    if attached(self) then
      self.refresh()
    end
  end)
end

local function decode(err, body)
  if err then
    return { message = "Read failed: " .. clean(type(err) == "table" and err.message or err) }
  end
  local invalid = { message = "Invalid readMemory response" }
  if
    type(body) ~= "table"
    or type(body.address) ~= "string"
    or #body.address > 128
    or not body.address:find("%S")
    or body.address:find("%c")
  then
    return invalid
  end
  local encoded, missing = body.data or "", body.unreadableBytes or 0
  if
    type(encoded) ~= "string"
    or #encoded > 4 * math.ceil(count / 3)
    or type(missing) ~= "number"
    or missing < 0
    or missing % 1 ~= 0
  then
    return invalid
  end
  local ok, bytes = pcall(vim.base64.decode, encoded)
  if not ok or #bytes > count then
    return invalid
  end
  return { address = body.address, bytes = bytes, missing = missing, total = math.min(count, #bytes + missing) }
end

-- Changed bytes compare with the last read of the same address in an earlier stop.
local function diff(self, ctx, result)
  if not result.total then
    return
  end
  local key = Panel.address(result.address, 0) or result.address
  local stop = ctx.stop_id or ctx.generation
  local seen = self.snaps[key]
  local baseline
  if seen and seen.stop ~= stop then
    baseline = seen.bytes
  elseif seen then
    baseline = seen.baseline
  end
  if not seen then
    self.seen = (self.seen or 0) + 1
    if self.seen > 64 then
      self.snaps, self.seen = {}, 1
    end
  end
  self.snaps[key] = { stop = stop, bytes = result.bytes, baseline = baseline }
  result.baseline = baseline
end

-- Zero-based columns: address, two spaces, value cells (1-byte hex groups of
-- four), two spaces, then '|ASCII|'.
local function geometry(fmt, prefix, size)
  local g = { fmt = fmt, size = size, cells = size / fmt.unit, prefix = prefix }
  function g.col(k)
    return prefix + 2 + k * (fmt.width + 1) + (fmt.unit == 1 and math.floor(k / 4) or 0)
  end
  g.ascii = g.col(g.cells - 1) + fmt.width + 3
  g.width = g.ascii + size + 1
  return g
end

local function density(fmt, prefix, width)
  for _, size in ipairs({ 32, 16, 8, 4, 2, 1 }) do
    if size >= fmt.unit then
      local g = geometry(fmt, prefix, size)
      if g.width <= width then
        return g
      end
    end
  end
  return geometry(fmt, prefix, fmt.unit)
end

-- Row labels: exact absolute addresses padded to one width, else (opaque
-- base) the relative offset.
local function labeler(result)
  local first = Panel.address(result.address, 0)
  if not first then
    return function(offset)
      return ("+0x%02X"):format(offset)
    end, 5
  end
  -- The last row may be longer (carry) or shorter (64-bit wrap).
  local digits = math.max(#first, #Panel.address(result.address, math.max(result.total - 1, 0))) - 2
  return function(offset)
    return Panel.address(result.address, offset, digits)
  end, digits + 2
end

local function header(self, result)
  local address = result and result.address and (Panel.address(result.address, 0) or result.address) or "?"
  local parts = { { "Address: ", "RdbgDim" }, { address, "RdbgHeader" } }
  if self.expr then
    parts[#parts + 1] = { " ▏ ", "RdbgDim" }
    parts[#parts + 1] = { clean(self.expr), "RdbgHeader" }
  end
  parts[#parts + 1] = { "   Fmt: ", "RdbgDim" }
  parts[#parts + 1] = { formats[self.format].name, "RdbgHeader" }
  local text, marks = "", {}
  for _, p in ipairs(parts) do
    marks[#marks + 1] = { col = #text, end_col = #text + #p[1], group = p[2] }
    text = text .. p[1]
  end
  return text, marks
end

local function dump(result, g, label)
  local lines, rows, marks = {}, {}, {}
  local total, fmt, baseline = result.total, g.fmt, result.baseline
  for offset = 0, total - 1, g.size do
    local line, ascii = label(offset), {}
    local n = #lines + 1
    marks[#marks + 1] = { line = n, col = 0, end_col = #line, group = "RdbgDim" }
    for k = 0, g.cells - 1 do
      local start = offset + k * fmt.unit
      if start >= total then
        break
      end
      local bytes, missing, changed = {}, false, false
      for j = 1, fmt.unit do
        local i = start + j
        local b = i <= total and result.bytes:byte(i) or nil
        bytes[j] = b
        missing = missing or not b
        local old = b and baseline and baseline:byte(i)
        local diff_byte = old ~= nil and old ~= b
        changed = changed or diff_byte
        if i <= math.min(total, offset + g.size) then
          ascii[#ascii + 1] = not b and "?" or (b >= 32 and b <= 126 and string.char(b) or ".")
          if diff_byte then
            local col = g.ascii + i - 1 - offset
            marks[#marks + 1] = { line = n, col = col, end_col = col + 1, group = "RdbgChanged" }
          end
        end
      end
      local text = cell(fmt, bytes, missing)
      line = line .. string.rep(" ", g.col(k) - #line) .. text
      if changed then
        marks[#marks + 1] = { line = n, col = g.col(k), end_col = g.col(k) + #text, group = "RdbgChanged" }
      end
    end
    lines[n] = line .. string.rep(" ", g.ascii - 1 - #line) .. "|" .. table.concat(ascii) .. "|"
    rows[n] = {
      id = result.address .. ":" .. offset,
      line = n,
      data = { base = result.address, offset = offset, address = label(offset) },
    }
  end
  if result.missing > 0 then
    lines[#lines + 1] = "?? unreadable bytes: " .. result.missing
  elseif total == 0 then
    lines[#lines + 1] = "No readable bytes"
  end
  return lines, rows, marks
end

-- Keep the same byte under the cursor across reflows, formats and re-reads.
local function remap(self, g, first)
  local old = self.drawn
  if not old or not old.total or not self.result or not self.result.total then
    return { 1, 0 }
  end
  local line, col = unpack(api.nvim_win_get_cursor(self.win))
  local offset = (line - old.first) * old.g.size
  if offset < 0 then
    return { line, col }
  end
  local total = self.result.total
  if offset >= old.total or total == 0 then
    return { first + math.ceil(total / g.size), col }
  end
  local ascii = col >= old.g.ascii
  local i = 0
  if ascii then
    i = math.min(col - old.g.ascii, old.g.size - 1)
  else
    local k = 0
    while k + 1 < old.g.cells and old.g.col(k + 1) <= col do
      k = k + 1
    end
    i = k * old.g.fmt.unit
  end
  local byte = math.min(offset + i, total - 1)
  local within = byte % g.size
  return { first + math.floor(byte / g.size), ascii and g.ascii + within or g.col(math.floor(within / g.fmt.unit)) }
end

function Panel:render(ctx)
  if not attached(self) then
    return
  end
  if self.expr and self:supported(ctx) and (self.generation ~= ctx.generation or self.run ~= ctx.session_id) then
    evaluate(self, ctx)
  end
  local live, here = current(self, ctx), fresh(self, ctx)
  if not here then
    cancel(self)
    self.ref = nil
    if self.run ~= ctx.session_id then
      self.result = nil
    end
  elseif live and self.need and not self.token then
    local token = {}
    self.token = token
    local args = { memoryReference = self.ref, offset = self.offset, count = count }
    self.cancel = self.session:request(ctx, "readMemory", args, function(err, body)
      if self.token ~= token then
        return
      end
      self.token, self.cancel = nil, nil
      local now = self.session:context()
      if attached(self) and current(self, now) then
        self.need = false
        self.result = decode(err, body)
        diff(self, now, self.result)
        self.refresh()
      end
    end)
  end
  local fmt, result = formats[self.format], self.result
  local label, prefix
  if result and result.total then
    label, prefix = labeler(result)
  end
  local g = density(fmt, prefix or 5, api.nvim_win_get_width(self.win))
  local first = here and 2 or 3
  local title, title_marks = header(self, result)
  local old = self.drawn
  if
    old
    and old.result == result
    and old.g.size == g.size
    and old.g.fmt == fmt
    and old.first == first
    and old.title == title
  then
    return
  end
  local cursor = remap(self, g, first)
  local lines, rows, marks = {}, nil, {}
  if result and result.total then
    lines, rows, marks = dump(result, g, label)
  elseif result then
    lines = { result.message }
  elseif here and (self.ref or self.token) then
    lines = { "Reading memory…" }
  end
  local banner = not here and result
  local top = banner and 1 or 0 -- 0-based header line
  if #lines > 0 then
    table.insert(lines, 1, title)
    if banner then
      table.insert(lines, 1, "Stale snapshot · " .. prompt)
    end
  else
    lines, title_marks = { prompt }, {}
  end
  self.rows = nil
  if live and rows then
    self.rows = {}
    for n, row in pairs(rows) do
      row.line = n + top + 1
      self.rows[row.line] = row
    end
  end
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
  vim.bo[self.buf].modifiable = false
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  for _, m in ipairs(title_marks) do
    api.nvim_buf_set_extmark(self.buf, ns, top, m.col, { end_col = m.end_col, hl_group = m.group })
  end
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(self.buf, ns, m.line + top, m.col, { end_col = m.end_col, hl_group = m.group })
  end
  self.drawn = { result = result, g = g, first = first, title = title, total = result and result.total }
  api.nvim_win_set_cursor(self.win, cursor)
  self.view = nil
end

function Panel:write(ctx, offset, hex_text)
  if not ctx or ctx.phase ~= "paused" or not ctx.session or ctx.session.closed then
    return false, "Pause before writing memory"
  end
  if not (ctx.capabilities and ctx.capabilities.supportsWriteMemoryRequest) then
    return false, "Adapter does not support memory writes"
  end
  if not self.ref then
    return false, "Inspect a memory region first"
  end
  local clean_hex = (hex_text or ""):gsub("[%s_]+", ""):gsub("^0[xX]", "")
  if clean_hex == "" or #clean_hex % 2 ~= 0 or clean_hex:find("[^%x]") then
    return false, "Enter an even number of hex digits (e.g. 2a or de ad be ef)"
  end
  local bytes = {}
  for i = 1, #clean_hex, 2 do
    bytes[#bytes + 1] = string.char(tonumber(clean_hex:sub(i, i + 1), 16))
  end
  local data = vim.base64.encode(table.concat(bytes))
  local off = (self.offset or 0) + (offset or 0)
  self.session:request(ctx, "writeMemory", { memoryReference = self.ref, offset = off, data = data }, function(err)
    if err then
      vim.notify("Write memory failed: " .. (err.message or "error"), vim.log.levels.WARN, { title = "Debugger" })
      return
    end
    self:inspect(self.session:context(), self.ref, self.offset or 0, self.expr)
  end)
  return true
end

return Panel
