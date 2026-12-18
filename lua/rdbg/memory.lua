-- DAP memoryReference is opaque. Only page offsets go through Lua numbers;
-- label bytes relative to the exact base returned by readMemory.
local api = vim.api
local Panel = {}
Panel.__index = Panel
local count = 128
local prompt = "Press m on a variable or register to inspect memory"

function Panel.new(opts)
  return setmetatable({ id = opts.id, layout = opts.layout, session = opts.session, refresh = opts.refresh }, Panel)
end

local function attached(self)
  return self.win
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_tabpage(self.win) == self.tab
    and self.layout:win(self.id) == self.win
    and api.nvim_win_get_buf(self.win) == self.buf
end

local function cancel(self)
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

function Panel:can_page(ctx, delta)
  if not attached(self) or not current(self, ctx) then
    return false, "Select a current memory reference first"
  end
  return math.abs(self.offset + delta * count) < 2 ^ 31, "Memory offset outside DAP range"
end

function Panel:inspect(ctx, ref, offset)
  cancel(self)
  self.run, self.generation = ctx.session_id, ctx.generation
  self.ref, self.offset = ref, offset or 0
  self.result, self.view = nil, nil
  self.refresh()
end

function Panel:page(ctx, delta)
  self:inspect(ctx, self.ref, self.offset + delta * count)
end

local function decode(err, body)
  if err then
    local message = type(err) == "table" and err.message or err
    return { message = "Read failed: " .. tostring(message):sub(1, 256):gsub("%c", " ") }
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

-- Zero-based columns: '+0x00  ', groups of four bytes, then '  |ASCII|'.
local function hex_col(i)
  return 7 + 3 * i + math.floor(i / 4)
end

local function ascii_col(size)
  return hex_col(size - 1) + 5
end

local function density(width)
  for _, size in ipairs({ 32, 16, 8, 4, 2 }) do
    if ascii_col(size) + size + 1 <= width then
      return size
    end
  end
  return 1
end

local function dump(result, size)
  if result.message then
    return { result.message }
  end
  local lines, rows = { result.address }, {}
  local total, missing = result.total, result.missing
  for offset = 0, total - 1, size do
    local hex, ascii = {}, {}
    for i = offset + 1, math.min(offset + size, total) do
      local b = result.bytes:byte(i)
      local gap = i > offset + 1 and (i - 1) % 4 == 0 and " " or ""
      hex[#hex + 1] = gap .. (b and ("%02X"):format(b) or "??")
      ascii[#ascii + 1] = not b and "?" or (b >= 32 and b <= 126 and string.char(b) or ".")
    end
    local prefix = ("+0x%02X  %s"):format(offset, table.concat(hex, " "))
    local padding = string.rep(" ", ascii_col(size) - 1 - #prefix)
    lines[#lines + 1] = prefix .. padding .. "|" .. table.concat(ascii) .. "|"
    rows[#lines] =
      { id = result.address .. ":" .. offset, line = #lines, data = { base = result.address, offset = offset } }
  end
  if missing > 0 then
    lines[#lines + 1] = "?? unreadable bytes: " .. missing
  elseif total == 0 then
    lines[#lines + 1] = "No readable bytes"
  end
  return lines, rows
end

-- Keep the same byte under the cursor, including in the ASCII column.
local function remap(self, size, first)
  local old = self.drawn
  if not old or old.result ~= self.result or not self.result or not self.result.total then
    return { 1, 0 }
  end
  local line, col = unpack(api.nvim_win_get_cursor(self.win))
  local offset = (line - old.first) * old.size
  if offset < 0 then
    return { line, col }
  end
  if offset >= self.result.total then
    return { first + math.ceil(self.result.total / size), col }
  end
  local ascii = col >= ascii_col(old.size)
  local i = 0
  if ascii then
    i = math.min(col - ascii_col(old.size), old.size - 1)
  else
    while i + 1 < old.size and hex_col(i + 1) <= col do
      i = i + 1
    end
  end
  local byte = math.min(offset + i, self.result.total - 1)
  return { first + math.floor(byte / size), ascii and ascii_col(size) + byte % size or hex_col(byte % size) }
end

function Panel:render(ctx)
  if not attached(self) then
    return
  end
  local live = current(self, ctx)
  if not live then
    cancel(self)
    self.ref = nil
    if self.run ~= ctx.session_id then
      self.result = nil
    end
  elseif not self.result and not self.token then
    local token = {}
    self.token = token
    local args = { memoryReference = self.ref, offset = self.offset, count = count }
    self.cancel = self.session:request(ctx, "readMemory", args, function(err, body)
      if self.token ~= token then
        return
      end
      self.token, self.cancel = nil, nil
      if attached(self) and current(self, self.session:context()) then
        self.result = decode(err, body)
        self.refresh()
      end
    end)
  end
  local size = density(api.nvim_win_get_width(self.win))
  local first = live and 2 or 3
  local old = self.drawn
  if old and old.result == self.result and old.size == size and old.first == first then
    return
  end
  local cursor = remap(self, size, first)
  local lines, rows
  if self.result then
    lines, rows = dump(self.result, size)
    if not live then
      table.insert(lines, 1, "Stale snapshot · " .. prompt)
    end
  else
    lines = { live and "Reading memory…" or prompt }
  end
  self.rows = live and rows or nil
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
  vim.bo[self.buf].modifiable = false
  self.drawn = { result = self.result, size = size, first = first }
  api.nvim_win_set_cursor(self.win, cursor)
  self.view = nil
end

return Panel
