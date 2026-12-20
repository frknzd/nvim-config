local api = vim.api
local Panel = {}
Panel.__index = Panel

-- Never pass an address through a Lua number (even for the comparison key).
local function key(address)
  if type(address) ~= "string" or address == "" then
    return nil
  end
  local hex = address:match("^0[xX](%x+)$") or address:match("^(%x+)$")
  return hex and hex:lower():gsub("^0+(%x)", "%1") or address
end

-- Keep exactly two tabs in instruction rows and none in comments (asmdoc).
local function text(value)
  return type(value) == "string" and value:gsub("%c", " ") or ""
end

local function canonical(path, root)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if path:sub(1, 1) ~= "/" then
    if not root then
      return nil
    end
    path = vim.fs.joinpath(root, path)
  end
  return vim.uv.fs_realpath(path) or vim.fs.normalize(path, { expand_env = false })
end

-- Prefer the editor's copy. Read each unopened local file at most once per reply.
local function source_reader(path)
  local buf = vim.fn.bufnr(path)
  if buf >= 0 and api.nvim_buf_is_loaded(buf) and canonical(api.nvim_buf_get_name(buf)) == path then
    return function(line)
      return api.nvim_buf_get_lines(buf, line - 1, line, false)[1]
    end
  end
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == "file" and stat.size <= 2 * 1024 * 1024 then
    local ok, lines = pcall(vim.fn.readfile, path)
    if ok then
      return function(line)
        return lines[line]
      end
    end
  end
  return function() end
end

local page_size = 64

-- Expand sparse source data within each reply, before dropping overlaps. A
-- page starting without a Source must not inherit the previous page's file.
local function decode(body, existing)
  local raw = type(body) == "table" and body.instructions
  local result, seen = {}, {}
  local location, line
  for _, inst in ipairs(type(raw) == "table" and raw or {}) do
    inst = type(inst) == "table" and inst or {}
    local addr, op = key(inst.address), vim.trim(text(inst.instruction))
    if not addr or inst.presentationHint == "invalid" or op == "" or op:sub(1, 1) == "<" then
      location, line = nil, nil
      table.insert(result, { address = inst.address })
    else
      if inst.location ~= nil then
        location, line = inst.location, nil
      end
      if inst.line ~= nil then
        line = inst.line
      end
      if not seen[addr] and not (existing and existing[addr]) then
        seen[addr] = true
        local item = vim.tbl_extend("force", {}, inst)
        item.location, item.line, item.op = location, line, op
        table.insert(result, item)
      end
    end
  end
  return result
end

local function build(instructions, root)
  local model = { instructions = instructions, rows = {}, lines = {}, sources = {}, addresses = {} }
  local paths, readers = {}, {}
  local previous
  model.label_width = 0
  for i, inst in ipairs(instructions) do
    local addr, op = key(inst.address), inst.op
    if not op then
      previous = nil
      table.insert(model.lines, "; " .. text(inst.address) .. " <unavailable>")
      table.insert(model.rows, { id = "invalid:" .. i, data = { kind = "invalid" } })
    else
      model.first = model.first or i
      model.last = i
      local raw = type(inst.location) == "table" and inst.location.path
      if raw and not paths[raw] then
        paths[raw] = canonical(raw, root)
      end
      local path = paths[raw]
      local line = type(inst.line) == "number" and inst.line > 0 and inst.line or nil
      local id = addr .. ":1"
      local location
      if path and line then
        location = { path = path, line = line, column = inst.column }
        model.label_width = math.max(model.label_width, #("L%d"):format(line))
        model.sources[path] = model.sources[path] or {}
        local index = model.sources[path]
        index[line] = index[line] or {}
        if not previous or previous.path ~= path or previous.line ~= line then
          readers[path] = readers[path] or source_reader(path)
          local source = readers[path](line) or "<source unavailable>"
          table.insert(model.lines, ("; %s:%d  %s"):format(text(vim.fs.basename(path)), line, vim.trim(text(source))))
          table.insert(model.rows, { id = "source:" .. id, location = location, data = { kind = "source" } })
        end
        table.insert(index[line], #model.lines + 1)
      end
      previous = location
      model.addresses[addr] = model.addresses[addr] or #model.lines + 1
      table.insert(model.lines, (" %s:\t%s\t%s"):format(text(inst.address), vim.trim(text(inst.instructionBytes)), op))
      table.insert(model.rows, {
        id = "instruction:" .. id,
        address = inst.address,
        location = location,
        data = { kind = "instruction", symbol = inst.symbol },
      })
    end
  end
  return model
end

function Panel:row(line)
  return self.model.rows[line]
end

function Panel:lines_for(path, line)
  local file = self.model.sources[path]
  return file and file[line] or {}
end

function Panel:line_for_address(address)
  return self.model.addresses[key(address)]
end

function Panel:pc_line()
  return self.model.pc
end

function Panel:selected_line()
  return self.model.selected
end

local function attached(self)
  return self.win
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_tabpage(self.win) == self.tab
    and api.nvim_win_get_buf(self.win) == self.buf
    and self.layout:win(self.id) == self.win
end

local function cancel(self)
  self.pending, self.paging = nil, nil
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
    bo.bufhidden, bo.swapfile, bo.modifiable = "hide", false, false
    bo.filetype = "dap-disassembly"
    self.completed, self.view, self.model = nil, nil, build({})
  end
  self.win, self.tab = win, api.nvim_win_get_tabpage(win)
  api.nvim_win_set_buf(win, self.buf)
  -- Keep raw tabs for asmdoc, but don't render the editor's listchars between columns.
  vim.wo[win][0].list = false
  -- The number column held buffer positions unrelated to source lines; the
  -- L<line> labels are the shared key. Signs (breakpoints) stay visible.
  vim.wo[win][0].number, vim.wo[win][0].relativenumber = false, false
  if self.view then
    api.nvim_win_call(win, function()
      vim.fn.winrestview(self.view)
    end)
  end
end

local function mix(c1, c2, t)
  local r1, g1, b1 = c1:match("^#(%x%x)(%x%x)(%x%x)$")
  local r2, g2, b2 = c2:match("^#(%x%x)(%x%x)(%x%x)$")
  local function blend(a, b)
    return math.floor(tonumber(a, 16) * (1 - t) + tonumber(b, 16) * t + 0.5)
  end
  return ("#%02x%02x%02x"):format(blend(r1, r2), blend(g1, g2), blend(b1, b2))
end

-- Source-row palette derived from Groove when available, so every instruction
-- takes a subtle tone of its source line (weak/strong alternating by line number).
local fallback_palette = {
  { weak = "#9b8bb0", strong = "#bdb0cd" },
  { weak = "#8ba2bf", strong = "#aec6de" },
  { weak = "#7baead", strong = "#9fd0cf" },
  { weak = "#b09d7d", strong = "#d2bea0" },
  { weak = "#b08a99", strong = "#d1afbc" },
  { weak = "#89ad91", strong = "#aed2b5" },
}

local function active_palette()
  if vim.g.colors_name == "groove" then
    local ok, gp = pcall(require, "groove.palette")
    if ok then
      return vim.tbl_map(function(color)
        return { weak = mix(color, gp.fg_dim, 0.4), strong = color }
      end, { gp.purple, gp.blue, gp.aqua, gp.yellow, gp.orange, gp.green }),
        gp.bg,
        gp.fg_bright
    end
  end
  return fallback_palette, "#1a1a1a", "#f2f2f2"
end

local function hash(s)
  local h = 2166136261
  for i = 1, #s do
    h = (bit.bxor(h, s:byte(i)) * 16777619) % 4294967296
  end
  return h
end

local function darken(color)
  local r, g, b = color:match("^#(%x%x)(%x%x)(%x%x)$")
  return ("#%02x%02x%02x"):format(
    math.max(0, tonumber(r, 16) - 24),
    math.max(0, tonumber(g, 16) - 24),
    math.max(0, tonumber(b, 16) - 24)
  )
end

local function contrast(color, dark, light)
  local r, g, b = color:match("^#(%x%x)(%x%x)(%x%x)$")
  local y = 0.299 * tonumber(r, 16) + 0.587 * tonumber(g, 16) + 0.114 * tonumber(b, 16)
  return y >= 140 and dark or light
end

-- Colorschemes clear highlights; (re)define as defaults on every display.
local function define_row_groups()
  local palette, dark, light = active_palette()
  for i, entry in ipairs(palette) do
    for tone, color in pairs({ Weak = entry.weak, Strong = entry.strong }) do
      api.nvim_set_hl(0, ("RdbgAsmRow%d%s"):format(i, tone), { fg = color, default = true })
      api.nvim_set_hl(0, ("RdbgAsmRow%d%sNumber"):format(i, tone), {
        fg = contrast(color, dark, light),
        bg = darken(color),
        default = true,
      })
    end
  end
end

local function row_group(location)
  local i = hash(("%s:%d"):format(location.path, location.line)) % #fallback_palette + 1
  local name = ("RdbgAsmRow%d%s"):format(i, location.line % 2 == 0 and "Strong" or "Weak")
  return name, name .. "Number"
end

-- Shared with the Source window's line-number swatches.
function Panel:line_groups(location)
  define_row_groups()
  return row_group(location)
end

local function mark(self, line, group, prefix)
  if line then
    api.nvim_buf_set_extmark(self.buf, self.ns, line - 1, 0, {
      line_hl_group = group,
      priority = prefix and 100 or 0, -- keep PC and selection above cursor sync
      virt_text = prefix and { { prefix, group } } or nil,
      virt_text_pos = "inline",
    })
  end
end

local function display(self, ctx, model, message, view)
  self.model = model
  self.notice = nil
  if message then
    model.lines = { "; " .. text(message) }
  end
  api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  api.nvim_buf_clear_namespace(self.buf, self.row_ns, 0, -1)
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, model.lines)
  vim.bo[self.buf].modifiable = false
  define_row_groups()
  model.pc = self:line_for_address(ctx.stopped_frame and ctx.stopped_frame.instructionPointerReference)
  model.selected = self:line_for_address(ctx.frame and ctx.frame.instructionPointerReference)
  local previous_symbol
  for i, row in ipairs(model.rows) do
    if row.data.kind == "source" then
      mark(self, i, "RdbgSource")
    else
      -- Source comments don't interrupt a symbol run; unknown instructions do.
      local symbol = vim.trim(text(row.data.symbol))
      if symbol ~= "" and symbol ~= previous_symbol then
        local first = i
        while first > 1 and model.rows[first - 1].data.kind == "source" do
          first = first - 1
        end
        api.nvim_buf_set_extmark(self.buf, self.row_ns, first - 1, 0, {
          virt_lines = { { { symbol .. ":", "Function" } } },
          virt_lines_above = true,
        })
      end
      previous_symbol = symbol
    end
    if row.location and model.lines[i] then
      local text_group, number_group = row_group(row.location)
      -- The source header may be offscreen. Keep the exact line visible
      -- without changing instruction text (used by asmdoc and yanks).
      local gutter
      if row.address then
        local label = ("L%d"):format(row.location.line)
        local marker_width = i == model.pc and 2 or i == model.selected and 1 or 0
        local padding = (" "):rep(2 + model.label_width - marker_width - #label)
        gutter = { { padding }, { label, number_group } }
      end
      api.nvim_buf_set_extmark(self.buf, self.row_ns, i - 1, 0, {
        end_col = #model.lines[i],
        hl_group = text_group,
        number_hl_group = number_group,
        virt_text = gutter,
        virt_text_pos = "inline",
        priority = 140,
      })
    end
  end
  mark(self, model.pc, "RdbgPC", "->")
  if model.selected ~= model.pc then
    mark(self, model.selected, "RdbgSelected", "^")
  end
  if view then
    api.nvim_win_call(self.win, function()
      vim.fn.winrestview(view)
    end)
  else
    api.nvim_win_set_cursor(self.win, { model.selected or 1, 0 })
  end
end

local function epoch_for(ctx)
  return {
    ctx.generation,
    ctx.session_id,
    ctx.frame.instructionPointerReference,
    ctx.capabilities.supportsDisassembleRequest,
    ctx.stopped_frame and ctx.stopped_frame.instructionPointerReference,
  }
end

function Panel:can_page(ctx)
  if ctx.phase ~= "paused" or not ctx.frame then
    return false, "Pause before loading instructions"
  end
  if self.pending or self.paging then
    return false, "Disassembly request pending"
  end
  if not attached(self) or not self.model.first or not vim.deep_equal(self.completed, epoch_for(ctx)) then
    return false, "No current disassembly"
  end
  return true
end

function Panel:source_run(ctx, line, direction)
  local ok, reason = self:can_page(ctx)
  if not ok then
    return nil, reason
  end
  -- Each header starts one run, even when a file:line recurs after a gap.
  -- Going backwards from an instruction, pass its own header first.
  local row = self:row(line)
  local skip = direction < 0 and row and row.address and row.location
  for i = line + direction, direction < 0 and 1 or #self.model.rows, direction do
    if self:row(i).data.kind == "source" then
      if not skip then
        return i + 1 -- first instruction, not the comment
      end
      skip = false
    end
  end
  return nil, direction < 0 and "No earlier source run loaded; use [a to load instructions"
    or "No later source run loaded; use ]a to load instructions"
end

-- Reject backwards/wrapped ranges without rounding 64-bit addresses. Opaque
-- adapter references can only be checked for equality (already deduplicated).
local function ordered(a, b)
  if not a:match("^%x+$") or not b:match("^%x+$") then
    return true
  end
  return #a < #b or (#a == #b and a < b)
end

local function extend(self, ctx, page, before)
  local old = self.model
  local first, last = 1, #page
  while first <= last and not page[first].op do
    first = first + 1
  end
  while last >= first and not page[last].op do
    last = last - 1
  end
  if first > last then
    return false
  end
  local previous = not before and key(old.instructions[old.last].address)
  for i = first, last do
    if page[i].op then
      local addr = key(page[i].address)
      if previous and not ordered(previous, addr) then
        return false
      end
      previous = addr
    end
  end
  if before and not ordered(previous, key(old.instructions[old.first].address)) then
    return false
  end
  -- Discard unavailable padding at the join, never holes inside a range.
  local instructions = {}
  if before then
    vim.list_extend(instructions, page, first, last)
    vim.list_extend(instructions, old.instructions, old.first)
  else
    vim.list_extend(instructions, old.instructions, 1, old.last)
    vim.list_extend(instructions, page, first, last)
  end
  local model = build(instructions, ctx.root)
  -- Capture browsing at reply time, not when the request was sent.
  local view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  local row = old.rows[view.lnum]
  local addr = key(row.address or (row.location and old.rows[view.lnum + 1].address))
  if addr then
    local target = model.addresses[addr]
    if not row.address and model.rows[target - 1] and model.rows[target - 1].id == row.id then
      target = target - 1
    end
    view.topline = math.max(1, view.topline + target - view.lnum)
    view.lnum = target
  end
  display(self, ctx, model, nil, view)
  return true
end

function Panel:page(ctx, direction)
  local ok, reason = self:can_page(ctx)
  if not ok then
    return false, reason
  end
  local before = direction < 0
  local edge = self.model.instructions[before and self.model.first or self.model.last]
  local token = {}
  self.paging = token
  self.cancel = self.session:request(ctx, "disassemble", {
    memoryReference = edge.address,
    instructionOffset = before and -page_size or 1,
    -- CodeLLDB rejects a backwards range ending before its anchor. Include it;
    -- decode drops the overlap against the existing address index.
    instructionCount = before and page_size + 1 or page_size,
    resolveSymbols = true,
  }, function(err, body)
    if self.paging ~= token then
      return
    end
    self.paging, self.cancel = nil, nil
    if not attached(self) then
      return
    end
    if err or not extend(self, ctx, decode(body, self.model.addresses), before) then
      local message = err and tostring(type(err) == "table" and err.message or err) or "No more instructions"
      self.notice = api.nvim_buf_set_extmark(self.buf, self.ns, self:line_for_address(edge.address) - 1, 0, {
        id = self.notice,
        virt_text = { { text(message), "RdbgError" } },
      })
    end
    self.refresh()
  end)
  return true
end

function Panel:render(ctx)
  if not attached(self) then
    return
  end
  -- Terminal snapshots can outlive the adapter identity.
  if self.run ~= ctx.session_id and (ctx.session_id or ctx.phase == "idle") then
    cancel(self)
    self.run, self.completed = ctx.session_id, nil
    display(self, ctx, build({}), "Waiting for a paused frame")
  end
  if ctx.phase ~= "paused" or not ctx.frame then
    -- event_stopped can precede stackTrace; keep the previous snapshot.
    cancel(self)
    return
  end
  local ref = ctx.frame.instructionPointerReference
  local supported = ctx.capabilities.supportsDisassembleRequest
  local epoch = epoch_for(ctx)
  if vim.deep_equal(self.pending or self.completed, epoch) then
    return
  end
  cancel(self)
  if not supported or not key(ref) then
    self.completed = epoch
    display(
      self,
      ctx,
      build({}),
      not supported and "Adapter does not support disassembly" or "No instruction pointer for this frame"
    )
    return
  end
  self.pending = epoch
  self.cancel = self.session:request(ctx, "disassemble", {
    memoryReference = ref,
    instructionOffset = -page_size / 2,
    instructionCount = page_size,
    resolveSymbols = true,
  }, function(err, body)
    if self.pending ~= epoch then
      return
    end
    self.pending, self.cancel = nil, nil
    if not attached(self) then
      return
    end
    self.completed = epoch
    local model = build(decode(not err and body), ctx.root)
    local message
    if err then
      message = "Disassembly failed: "
        .. tostring(type(err) == "table" and err.message or err)
        .. " (retry on next stop)"
    elseif #model.lines == 0 then
      message = "No instructions available"
    end
    display(self, ctx, model, message)
    self.refresh()
  end)
end

function Panel:dispose()
  self:detach()
  self.disposed = true
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    api.nvim_buf_delete(self.buf, { force = true })
  end
end

local M = {}
function M.new(opts)
  return setmetatable({
    id = "assembly",
    session = opts.session,
    layout = opts.layout,
    refresh = opts.refresh,
    ns = api.nvim_create_namespace("rdbg.assembly"),
    row_ns = api.nvim_create_namespace("rdbg.assembly.rows"),
    model = build({}),
  }, Panel)
end

return M
