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
    self.view, self.drawn = nil, nil
  end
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
  self.result, self.result_rows, self.view = nil, nil, nil
  self.refresh()
end

function Panel:page(ctx, delta)
  self:inspect(ctx, self.ref, self.offset + delta * count)
end

local function decode(err, body)
  if err then
    local message = type(err) == "table" and err.message or err
    return { "Read failed: " .. tostring(message):sub(1, 256):gsub("%c", " ") }
  end
  local invalid = { "Invalid readMemory response" }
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
  local lines, rows = { body.address }, {}
  local total = math.min(count, #bytes + missing)
  for offset = 0, total - 1, 4 do
    local hex, ascii = {}, {}
    for i = offset + 1, math.min(offset + 4, total) do
      local b = bytes:byte(i)
      hex[#hex + 1] = b and ("%02X"):format(b) or "??"
      ascii[#ascii + 1] = not b and "?" or (b >= 32 and b <= 126 and string.char(b) or ".")
    end
    lines[#lines + 1] = ("+0x%02X  %-11s  |%s|"):format(offset, table.concat(hex, " "), table.concat(ascii))
    rows[#lines] =
      { id = body.address .. ":" .. offset, line = #lines, data = { base = body.address, offset = offset } }
  end
  if missing > 0 then
    lines[#lines + 1] = "?? unreadable bytes: " .. missing
  elseif total == 0 then
    lines[#lines + 1] = "No readable bytes"
  end
  return lines, rows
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
      self.result, self.result_rows = nil, nil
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
        self.result, self.result_rows = decode(err, body)
        self.refresh()
      end
    end)
  end
  local lines = self.result or { live and "Reading memory…" or prompt }
  if not live and self.result then
    lines = vim.list_extend({ "Stale snapshot · " .. prompt }, self.result)
  end
  self.rows = live and self.result and self.result_rows or nil
  if not vim.deep_equal(self.drawn, lines) then
    vim.bo[self.buf].modifiable = true
    api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
    vim.bo[self.buf].modifiable = false
    self.drawn = lines
    api.nvim_win_set_cursor(self.win, { 1, 0 })
  end
end

return Panel
