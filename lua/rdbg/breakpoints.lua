-- Integration: F9 -> toggle_source(buf,line) or toggle_instruction(assemblyRow.address).
-- Route leader D through clear(); native clear only knows enabled source signs.
-- Enter/d/t/e -> open/delete/enable/edit(row). Inject jump_source(buf,line) to route
-- through the editable Source panel. Call decorate() after Assembly renders,
-- including when Breakpoints is hidden. Actions return ok, reason?.
-- Source lines edit settings via edit_source(buf,line); editable_fields(ctx) guards.
-- add_data(spec) adds a data breakpoint from variables:watchpoint(row, add).
local api = vim.api
local Panel = {}
Panel.__index = Panel

local function key(address)
  local hex = address:match("^0[xX](%x+)$") or address:match("^(%x+)$")
  return hex and hex:lower():gsub("^0+(%x)", "%1") or address
end

local function temporary(self)
  -- Pinned dap installs this restore hook while it owns the source sign set.
  return rawget(self.dap.listeners.before.event_stopped, "dap.run_to_cursor") ~= nil
end

local function source_id(buf, line)
  return ("source:%d:%d"):format(buf, line)
end

local function forget(self, item)
  if api.nvim_buf_is_valid(item.buf) then
    api.nvim_buf_del_extmark(item.buf, self.ns, item.mark)
  end
  self.disabled[item] = nil
end

local function sources(self)
  if temporary(self) then
    return self.snapshot
  end
  local items = {}
  for buf, entries in pairs(self.bp.get()) do
    for _, bp in ipairs(entries) do
      items[source_id(buf, bp.line)] = bp
    end
  end
  for item in pairs(self.disabled) do
    local pos = api.nvim_buf_is_valid(item.buf) and api.nvim_buf_get_extmark_by_id(item.buf, self.ns, item.mark, {})
    local line = pos and pos[1] and pos[1] + 1
    if line and not items[source_id(item.buf, line)] then
      item.line = line
      items[source_id(item.buf, line)] = item
    else
      -- A native leader action at the same location supersedes our copy.
      forget(self, item)
    end
  end
  self.snapshot = items
  return items
end

local function source_toggle(self, buf, line, restore)
  if temporary(self) then
    return false, "Run to cursor is using temporary breakpoints"
  end
  if not api.nvim_buf_is_loaded(buf) or line < 1 or line > api.nvim_buf_line_count(buf) then
    return false, "Source line is unavailable"
  end
  -- Public dap actions broadcast to all sessions and update its quickfix list.
  -- No sign/extmark cloning or line text checks (an empty line is valid).
  api.nvim_buf_call(buf, function()
    local view = vim.fn.winsaveview()
    api.nvim_win_set_cursor(0, { line, 0 })
    local ok, err
    if restore then
      ok, err = pcall(self.dap.set_breakpoint, restore.condition, restore.hitCondition, restore.logMessage)
    else
      ok, err = pcall(self.dap.toggle_breakpoint)
    end
    vim.fn.winrestview(view)
    if not ok then
      error(err)
    end
  end)
  if restore and restore.disabled then
    forget(self, restore)
  end
  sources(self)
  self.refresh()
  return true
end

function Panel:toggle_source(buf, line)
  local item = sources(self)[source_id(buf, line)]
  return source_toggle(self, buf, line, item and item.disabled and item or nil)
end

-- A replacement is a session mutation, not a frame read. Serialize writes so
-- the adapter cannot apply an older list last. Even on error, send a queued
-- newer intent; otherwise roll back to the last acknowledged list.
local function send(self, s, run)
  if run.pending then
    return
  end
  local sent, args, active = run.items, { breakpoints = {} }, {}
  for _, item in ipairs(sent) do
    if not item.disabled then
      table.insert(active, item)
      local entry = run.data and { dataId = item.dataId, accessType = item.accessType }
      table.insert(args.breakpoints, entry or { instructionReference = item.address })
    end
  end
  run.pending, run.error = true, nil
  local function done(err, body)
    if self.disposed or (run.data and self.data_runs or self.runs)[s] ~= run then
      return
    end
    run.pending = false
    if err then
      if run.items == sent then
        run.items = run.accepted
        run.error = tostring(type(err) == "table" and err.message or err)
      end
    else
      for i, item in ipairs(active) do
        item.state = (body and body.breakpoints or {})[i] or { verified = false, message = "Missing response" }
      end
      run.accepted = sent
    end
    if run.items ~= sent and not run.error then
      send(self, s, run)
    end
    self.refresh()
  end
  local command = run.data and "setDataBreakpoints" or "setInstructionBreakpoints"
  local ok, err = pcall(s.request, s, command, args, done)
  if not ok then
    done(err)
  end
end

local function replace(self, address, action)
  local ctx = self.session:context()
  if not ctx.session or ctx.phase ~= "paused" then
    return false, "Pause before editing instruction breakpoints"
  end
  if not ctx.capabilities.supportsInstructionBreakpoints then
    return false, "Adapter does not support instruction breakpoints"
  end
  local run = self.runs[ctx.session]
  if not run then
    self.serial = self.serial + 1
    run = { items = {}, accepted = {}, prefix = "instruction:" .. self.serial .. ":" }
    self.runs[ctx.session] = run
  end
  local items = vim.deepcopy(run.items)
  if action == "clear" then
    items = {}
  else
    local found
    for i, item in ipairs(items) do
      if key(item.address) == key(address) then
        found = true
        if action == "enable" or (action == "toggle" and item.disabled) then
          item.disabled = not item.disabled
          item.state = nil
        else
          table.remove(items, i)
        end
        break
      end
    end
    if not found then
      if action ~= "toggle" then
        return false, "Breakpoint no longer exists"
      end
      table.insert(items, { address = address })
    end
  end
  run.items = items
  send(self, ctx.session, run)
  self.refresh()
  return true
end

function Panel:toggle_instruction(address)
  if type(address) ~= "string" or address == "" then
    return false, "Select an instruction"
  end
  return replace(self, address, "toggle")
end

-- Data breakpoints (setDataBreakpoints) replace their own per-run list. A
-- dataId is only valid in the session that produced it: drop the list when
-- the run ends or restarts, and never send an ID from another session.
local function data_key(item)
  return (item.accessType or "") .. "|" .. item.dataId
end

local function data_replace(self, id, action, added)
  local ctx = self.session:context()
  if not ctx.session or (ctx.phase ~= "paused" and ctx.phase ~= "running") then
    return false, "No running debug session"
  end
  if added and added.session ~= ctx.session then
    return false, "Debug session changed; data breakpoint expired"
  end
  if not ctx.capabilities.supportsDataBreakpoints then
    return false, "Adapter does not support data breakpoints"
  end
  local run = self.data_runs[ctx.session]
  if not run then
    self.serial = self.serial + 1
    run = { items = {}, accepted = {}, prefix = "data:" .. self.serial .. ":", data = true }
    self.data_runs[ctx.session] = run
  end
  local items = vim.deepcopy(run.items)
  if action == "clear" then
    items = {}
  elseif added then
    local item = {
      dataId = added.dataId,
      accessType = added.accessType,
      description = added.description,
      name = added.name,
      canPersist = added.canPersist,
    }
    for _, existing in ipairs(items) do
      if data_key(existing) == data_key(item) then
        return false, "Data breakpoint already exists"
      end
    end
    table.insert(items, item)
  else
    local found
    for i, item in ipairs(items) do
      if run.prefix .. data_key(item) == id then
        found = true
        if action == "enable" then
          item.disabled = not item.disabled
          item.state = nil
        else
          table.remove(items, i)
        end
        break
      end
    end
    if not found then
      return false, "Breakpoint no longer exists"
    end
  end
  run.items = items
  send(self, ctx.session, run)
  self.refresh()
  return true
end

-- spec = { session, dataId, description, name?, accessType?, canPersist? } from a
-- dataBreakpointInfo reply in that session (see variables:watchpoint).
function Panel:add_data(spec)
  if type(spec) ~= "table" or type(spec.dataId) ~= "string" then
    return false, "Value cannot be watched"
  end
  return data_replace(self, nil, "add", spec)
end

function Panel:clear()
  if temporary(self) then
    return false, "Run to cursor is using temporary breakpoints"
  end
  local run = self.runs[self.session:context().session]
  if run and (#run.items > 0 or run.pending or run.error) then
    local ok, reason = replace(self, nil, "clear")
    if not ok then
      return false, reason
    end
  end
  local data = self.data_runs[self.session:context().session]
  if data and (#data.items > 0 or data.pending or data.error) then
    local ok, reason = data_replace(self, nil, "clear")
    if not ok then
      return false, reason
    end
  end
  self.dap.clear_breakpoints()
  for item in pairs(self.disabled) do
    forget(self, item)
  end
  self.snapshot = {}
  self.refresh()
  return true
end

local function status(item, run)
  if item.disabled then
    return "disabled", "RdbgBreakpointDisabled"
  elseif run and run.pending then
    return "pending", "RdbgBreakpointPending"
  elseif item.state and item.state.verified == false then
    return "unverified", "RdbgBreakpointRejected"
  end
  return "enabled", "RdbgBreakpointEnabled"
end

local ACCESS = { read = "read", write = "write", readWrite = "read/write" }
local function access_label(access)
  return ACCESS[access] or access or "default"
end

-- Watchpoint label for narrow rails: access and variable lead, the adapter's
-- description (often an address) trails; <CR> shows everything unclipped.
local NAME_CELLS = 24
local function data_label(item)
  local name = item.name or item.description
  if vim.fn.strdisplaywidth(name) > NAME_CELLS then
    local cut = vim.fn.strcharpart(name, 0, NAME_CELLS - 1)
    while vim.fn.strdisplaywidth(cut) > NAME_CELLS - 1 do
      cut = vim.fn.strcharpart(cut, 0, vim.fn.strchars(cut) - 1)
    end
    name = cut .. "…"
  end
  local parts = { access_label(item.accessType) .. " " .. name }
  if item.description ~= (item.name or item.description) then
    parts[#parts + 1] = item.description
  end
  return table.concat(parts, " · ")
end

function Panel:decorate()
  local asm = self.assembly
  local win = self.layout:win("assembly")
  if not asm or not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= asm.buf then
    return
  end
  api.nvim_buf_clear_namespace(asm.buf, self.ns, 0, -1)
  local ctx = self.session:context()
  if asm.run ~= ctx.session_id then
    return
  end
  local run = self.runs[ctx.session]
  local jump = self.jump
  self.jump = nil
  if jump and jump.run == run and jump.generation == ctx.generation and win == api.nvim_get_current_win() then
    local line = asm:line_for_address(jump.address)
    if line then
      api.nvim_win_set_cursor(win, { line, 0 })
    end
  end
  for _, item in ipairs(run and run.items or {}) do
    local line = asm:line_for_address(item.address)
    if line then
      local state, group = status(item, run)
      local symbol = ({ disabled = "-", pending = "?", unverified = "!", enabled = "*" })[state]
      api.nvim_buf_set_extmark(asm.buf, self.ns, line - 1, 0, { sign_text = symbol, sign_hl_group = group })
    end
  end
end

local function rows(self)
  local result = {}
  for id, item in pairs(sources(self)) do
    local path = api.nvim_buf_get_name(item.buf)
    table.insert(result, { id = id, location = { path = path, line = item.line }, data = item })
  end
  table.sort(result, function(a, b)
    if a.data.buf == b.data.buf then
      return a.data.line < b.data.line
    end
    return a.data.buf < b.data.buf
  end)
  local run = self.runs[self.session:context().session]
  for _, item in ipairs(run and run.items or {}) do
    table.insert(result, { id = run.prefix .. key(item.address), address = item.address, data = item })
  end
  local data = self.data_runs[self.session:context().session]
  for _, item in ipairs(data and data.items or {}) do
    table.insert(result, { id = data.prefix .. data_key(item), watchpoint = true, data = item })
  end
  return result, run, data
end

local function resolve(self, row)
  for _, current in ipairs(rows(self)) do
    if row and row.id == current.id then
      return current
    end
  end
end

local function change(self, row, action)
  row = resolve(self, row)
  if not row then
    return false, "Breakpoint no longer exists"
  end
  if row.watchpoint then
    return data_replace(self, row.id, action)
  end
  if row.fn_name then
    if action == "delete" then
      for i, fn in ipairs(self.fn_bps or {}) do
        if fn.name == row.fn_name then
          table.remove(self.fn_bps, i)
          break
        end
      end
      self:sync_function_breakpoints()
      self.refresh()
      return true
    end
    return false, "Function breakpoints only support deletion"
  end
  if row.address then
    return replace(self, row.address, action)
  end
  local item = row.data
  if temporary(self) then
    return false, "Run to cursor is using temporary breakpoints"
  end
  if item.disabled and action == "delete" then
    forget(self, item)
    self.refresh()
    return true
  end
  local ok, reason = source_toggle(self, item.buf, item.line, item.disabled and item or nil)
  if ok and action == "enable" and not item.disabled then
    local copy = {
      buf = item.buf,
      line = item.line,
      condition = item.condition,
      hitCondition = item.hitCondition,
      logMessage = item.logMessage,
      disabled = true,
      mark = api.nvim_buf_set_extmark(item.buf, self.ns, item.line - 1, 0, {}),
    }
    self.disabled[copy] = true
    sources(self)
    self.refresh()
  end
  return ok, reason
end

function Panel:enable(row)
  return change(self, row, "enable")
end

function Panel:delete(row)
  return change(self, row, "delete")
end

-- Source breakpoint settings, in prompt order. Before initialization (no
-- session, or starting) every field is offered; afterwards only those the
-- adapter advertises. Unsupported values are preserved, never cleared.
local settings = {
  { key = "condition", label = "Condition", capability = "supportsConditionalBreakpoints" },
  { key = "hitCondition", label = "Hit count", capability = "supportsHitConditionalBreakpoints" },
  { key = "logMessage", label = "Log message", capability = "supportsLogPoints" },
}

function Panel:editable_fields(ctx)
  if temporary(self) then
    return nil, "Run to cursor is using temporary breakpoints"
  end
  ctx = ctx or self.session:context()
  local known = ctx.session and ctx.phase ~= "starting"
  local result = {}
  for _, field in ipairs(settings) do
    if not known or (ctx.capabilities or {})[field.capability] == true then
      table.insert(result, field)
    end
  end
  if #result == 0 then
    return nil, "Adapter does not support conditions, hit counts or log messages"
  end
  return result
end

-- Apply one field at prompt completion. Re-resolve the breakpoint: it may have
-- been deleted, re-enabled or moved while the prompt was open.
local function commit(self, buf, line, original, key, text)
  if temporary(self) then
    return false, "Run to cursor is using temporary breakpoints"
  end
  local value = vim.trim(text)
  value = value ~= "" and value or nil
  local current
  if original and original.disabled then
    sources(self)
    current = self.disabled[original] and original
  else
    current = api.nvim_buf_is_valid(buf) and sources(self)[source_id(buf, line)] or nil
    current = not (current and current.disabled) and current or nil
  end
  if original and not current then
    return false, "Breakpoint no longer exists"
  end
  if (current and current[key]) == value then
    return true
  end
  if current and current.disabled then
    -- Disabled copies keep their settings until re-enabled.
    current[key] = value
    sources(self)
    self.refresh()
    return true
  end
  local restore = {
    condition = current and current.condition,
    hitCondition = current and current.hitCondition,
    logMessage = current and current.logMessage,
  }
  restore[key] = value
  return source_toggle(self, buf, current and current.line or line, restore)
end

-- Prompt for one supported field (vim.ui.select, then vim.ui.input). Empty
-- input clears the field, cancel (nil) leaves everything unchanged. Editing a
-- line without a breakpoint creates one; disabled breakpoints stay disabled.
function Panel:edit_source(buf, line)
  local fields, reason = self:editable_fields()
  if not fields then
    return false, reason
  end
  if not api.nvim_buf_is_loaded(buf) or line < 1 or line > api.nvim_buf_line_count(buf) then
    return false, "Source line is unavailable"
  end
  local original = sources(self)[source_id(buf, line)]
  local where = vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ":t") .. ":" .. line
  local token = {}
  self.prompt = token
  local function ask(field)
    if self.prompt ~= token or self.disposed then
      return
    end
    if not field then
      self.prompt = nil
      return
    end
    local default = original and original[field.key] or ""
    vim.ui.input({ prompt = field.label .. " at " .. where .. " (empty clears): ", default = default }, function(text)
      if self.prompt ~= token or self.disposed then
        return
      end
      self.prompt = nil
      if text == nil then
        return
      end
      local ok, why = commit(self, buf, line, original, field.key, text)
      if not ok then
        self.notify(why, vim.log.levels.WARN)
      end
    end)
  end
  if #fields == 1 then
    ask(fields[1])
  else
    vim.ui.select(fields, {
      prompt = "Edit breakpoint " .. where,
      format_item = function(field)
        local value = original and original[field.key]
        return field.label .. (value and ": " .. value:gsub("[\r\n]", " ") or "")
      end,
    }, ask)
  end
  return true
end

function Panel:exception_filters()
  local ctx = self.session:context()
  local caps = ctx.capabilities or {}
  local filters = caps.exceptionBreakpointFilters or {}
  if not ctx.session or ctx.session.closed or #filters == 0 then
    return nil, "Adapter does not advertise exception breakpoint filters"
  end
  local active = self.exception_selected[ctx.session]
  if not active then
    active = {}
    for _, f in ipairs(filters) do
      if f.default then
        active[f.filter] = true
      end
    end
    self.exception_selected[ctx.session] = active
  end
  return filters, active
end

function Panel:toggle_exception_filter()
  local ctx = self.session:context()
  local filters, active = self:exception_filters()
  if not filters then
    return false, active
  end
  local function apply(choice)
    if not choice or self.disposed then
      return
    end
    active[choice.filter] = not active[choice.filter]
    local list = {}
    for _, f in ipairs(filters) do
      if active[f.filter] then
        list[#list + 1] = f.filter
      end
    end
    local s = ctx.session
    if s and not s.closed then
      pcall(s.request, s, "setExceptionBreakpoints", { filters = list }, function(err)
        if err then
          self.notify("Exception breakpoints: " .. (err.message or "failed"), vim.log.levels.WARN)
        end
        self.refresh()
      end)
    end
    self.refresh()
  end
  if #filters == 1 then
    apply(filters[1])
  else
    vim.ui.select(filters, {
      prompt = "Toggle exception filter",
      format_item = function(f)
        return (active[f.filter] and "☑ " or "☐ ") .. (f.label or f.filter)
      end,
    }, apply)
  end
  return true
end

function Panel:sync_function_breakpoints()
  local ctx = self.session:context()
  local s = ctx.session
  if not s or s.closed or not (ctx.capabilities and ctx.capabilities.supportsFunctionBreakpoints) then
    return false
  end
  local req = {}
  for _, item in ipairs(self.fn_bps or {}) do
    req[#req + 1] = { name = item.name }
  end
  pcall(s.request, s, "setFunctionBreakpoints", { breakpoints = req }, function(err)
    if err then
      self.notify("Function breakpoints: " .. (err.message or "failed"), vim.log.levels.WARN)
    end
    self.refresh()
  end)
  return true
end

function Panel:add_function_breakpoint(name)
  name = vim.trim(name or "")
  if name == "" then
    return false, "Enter a function name"
  end
  local ctx = self.session:context()
  if not ctx.session or ctx.session.closed then
    return false, "Start a debug session first"
  end
  if not (ctx.capabilities and ctx.capabilities.supportsFunctionBreakpoints) then
    return false, "Adapter does not support function breakpoints"
  end
  self.fn_bps = self.fn_bps or {}
  for _, item in ipairs(self.fn_bps) do
    if item.name == name then
      return true
    end
  end
  self.fn_bps[#self.fn_bps + 1] = { name = name }
  self:sync_function_breakpoints()
  self.refresh()
  return true
end

function Panel:edit(row)
  row = resolve(self, row)
  if not row then
    return false, "Breakpoint no longer exists"
  end
  if not row.location then
    return false, "Only source breakpoints have editable settings"
  end
  return self:edit_source(row.data.buf, row.data.line)
end

function Panel:open(row)
  row = resolve(self, row)
  if not row then
    return false, "Breakpoint no longer exists"
  end
  if row.location then
    return self.jump_source(row.data.buf, row.location.line)
  end
  if row.watchpoint then
    -- Narrow rails clip the address/description and rejection: show them whole.
    local item = row.data
    local state = status(item, select(3, rows(self)))
    local message = state == "unverified" and item.state.message
    self.notify(
      table.concat({
        "Data breakpoint: " .. (item.name or item.description),
        "Break on: " .. access_label(item.accessType),
        "Target: " .. item.description,
        "Status: " .. state .. (message and (" - " .. message) or ""),
      }, "\n"),
      vim.log.levels.INFO
    )
    return true
  end
  local asm, ctx = self.assembly, self.session:context()
  if not asm or asm.run ~= ctx.session_id or not asm:line_for_address(row.address) then
    return false, "Address outside current disassembly"
  end
  -- Compact layouts may not attach the assembly buffer until reconciliation.
  self.jump = { run = self.runs[ctx.session], generation = ctx.generation, address = row.address }
  self.layout:show_view("assembly")
  self:decorate()
  return true
end

function Panel:row(line)
  return self.rows[line]
end

function Panel:detach()
  if self.win and api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf then
    self.view = api.nvim_win_call(self.win, vim.fn.winsaveview)
  end
  self.win = nil
end

function Panel:attach(win)
  self:detach()
  if not self.buf or not api.nvim_buf_is_valid(self.buf) then
    self.buf = api.nvim_create_buf(false, true)
    local bo = vim.bo[self.buf]
    bo.bufhidden, bo.modifiable, bo.filetype = "hide", false, "rdbg_breakpoints"
  end
  self.win = win
  api.nvim_win_set_buf(win, self.buf)
  -- As in Stack, inherited editor gutters steal space from the actual locations.
  local wo = vim.wo[win][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn, wo.statuscolumn = false, false, "no", "0", ""
  if self.view then
    api.nvim_win_call(win, function()
      vim.fn.winrestview(self.view)
    end)
  end
end

-- VS Breakpoints window: enabled checkbox, state glyph, then aligned
-- Location / Condition / Hit Count / Log columns (always shown, like VS) and
-- the adapter's rejection message, dimmed.
local GLYPHS = { enabled = "●", pending = "◌", unverified = "", disabled = "○" }
local COLUMNS = {
  { key = "location", title = "Location" },
  { key = "condition", title = "Condition" },
  { key = "hitCondition", title = "Hit Count" },
  { key = "logMessage", title = "Log" },
}

local function oneline(text)
  return text and (tostring(text):gsub("[\r\n]", " ")) or ""
end

local function pad(text, width)
  return text .. string.rep(" ", width - vim.fn.strdisplaywidth(text))
end

function Panel:render()
  local win = self.win
  if
    not win
    or not api.nvim_win_is_valid(win)
    or self.layout:win(self.id) ~= win
    or api.nvim_win_get_buf(win) ~= self.buf
  then
    return
  end
  local view = api.nvim_win_call(win, vim.fn.winsaveview)
  local selected = self.rows[view.lnum]
  local list, run, data = rows(self)
  local cells = {}
  for i, row in ipairs(list) do
    local item = row.data
    local state, group = status(item, row.address and run or row.watchpoint and data or nil)
    local cell = {
      state = state,
      group = group,
      location = oneline(
        row.address
          or row.watchpoint and data_label(item)
          or (vim.fn.fnamemodify(row.location.path, ":~:.") .. ":" .. item.line)
      ),
      path = not row.address and not row.watchpoint,
      exact = row.address ~= nil, -- instruction addresses are never truncated
      condition = oneline(item.condition),
      hitCondition = oneline(item.hitCondition),
      logMessage = oneline(item.logMessage),
      message = state == "unverified" and oneline(item.state.message) or "",
    }
    cells[i] = cell
  end
  local shown, widths = {}, {}
  for _, column in ipairs(COLUMNS) do
    shown[#shown + 1] = column
    widths[column.key] = vim.fn.strdisplaywidth(column.title)
    for _, cell in ipairs(cells) do
      widths[column.key] = math.max(widths[column.key], vim.fn.strdisplaywidth(cell[column.key]))
    end
  end
  -- Long locations (data breakpoint labels) must not push setting columns off
  -- a narrow rail; truncate them, Enter still shows the full details.
  if #shown > 1 then
    local cap = math.max(16, math.floor((api.nvim_win_get_width(win) - 4) * 0.5))
    for _, cell in ipairs(cells) do
      if cell.exact then
        cap = math.max(cap, vim.fn.strdisplaywidth(cell.location))
      end
    end
    if widths.location > cap then
      widths.location = cap
      for _, cell in ipairs(cells) do
        local text = cell.location
        if vim.fn.strdisplaywidth(text) > cap then
          -- Paths keep their file:line tail; labels keep their head.
          local tail = cell.path
          local n = vim.fn.strchars(text)
          local keep = cap - 1
          local cut
          repeat
            cut = tail and vim.fn.strcharpart(text, n - keep) or vim.fn.strcharpart(text, 0, keep)
            keep = keep - 1
          until vim.fn.strdisplaywidth(cut) <= cap - 1
          cell.location = tail and ("…" .. cut) or (cut .. "…")
        end
      end
    end
  end
  local function columns(get)
    local parts = {}
    for _, column in ipairs(shown) do
      parts[#parts + 1] = pad(get(column), widths[column.key])
    end
    return (table.concat(parts, "  "):gsub("%s+$", ""))
  end
  local lines, marks, by_line = {}, {}, {}
  if #list > 0 then
    lines[1] = "    " .. columns(function(column)
      return column.title
    end)
    marks[#marks + 1] = { line = 1, col = 0, end_col = #lines[1], group = "RdbgHeader" }
  end
  for i, row in ipairs(list) do
    local cell = cells[i]
    local box = cell.state == "disabled" and "☐" or "☑"
    local glyph = GLYPHS[cell.state]
    local line = box .. " " .. glyph .. " " .. columns(function(column)
      return cell[column.key]
    end)
    local n = #lines + 1
    marks[#marks + 1] = { line = n, col = #box + 1, end_col = #box + 1 + #glyph, group = cell.group }
    if cell.message ~= "" then
      line = line .. "  "
      marks[#marks + 1] = { line = n, col = #line, end_col = #line + #cell.message, group = "RdbgDim" }
      line = line .. cell.message
    end
    lines[n] = line
    row.line, row.checkbox_col, row.checkbox_end = n, 0, #box
    by_line[n] = row
    if selected and selected.id == row.id then
      view.lnum = n
    end
  end
  local function error_line(text)
    lines[#lines + 1] = oneline(text)
    marks[#marks + 1] = { line = #lines, col = 0, end_col = #lines[#lines], group = "RdbgError" }
  end
  if run and run.error then
    error_line("Instruction update failed: " .. run.error .. " (retry action)")
  elseif run and run.pending and #run.items == 0 then
    table.insert(lines, "Clearing instruction breakpoints...")
  end
  if data and data.error then
    error_line("Data breakpoint update failed: " .. data.error .. " (retry action)")
  end
  for _, item in ipairs(self.fn_bps or {}) do
    local n = #lines + 1
    lines[n] = "fn " .. item.name
    marks[#marks + 1] = { line = n, col = 0, end_col = 2, group = "RdbgDim" }
    by_line[n] = { id = "fn:" .. item.name, line = n, fn_name = item.name, data = item }
  end
  if #lines == 0 then
    lines[1] = "No breakpoints (F9 to add)"
  end
  self.rows = by_line
  local ctx = self.session:context()
  if self.persist ~= false and ctx.root and ctx.root ~= self.store_root then
    self.store_root = ctx.root
    local Store = require("rdbg.bp_store")
    local store, saved = Store.new(ctx.root)
    self.store = store
    if #saved > 0 and #sources(self) == 0 and vim.tbl_isempty(self.disabled) then
      for _, entry in ipairs(saved) do
        if vim.fn.filereadable(entry.path) == 1 then
          local buf = vim.fn.bufadd(entry.path)
          vim.fn.bufload(buf)
          if entry.enabled == false then
            local copy = {
              buf = buf,
              line = entry.line,
              condition = entry.condition,
              hitCondition = entry.hitCondition,
              logMessage = entry.logMessage,
              disabled = true,
              mark = api.nvim_buf_set_extmark(buf, self.ns, math.max(0, entry.line - 1), 0, {}),
            }
            self.disabled[copy] = true
          else
            self.bp.set({
              condition = entry.condition,
              hitCondition = entry.hitCondition,
              logMessage = entry.logMessage,
            }, buf, entry.line)
          end
        end
      end
      sources(self)
    end
  end
  if self.store and not temporary(self) then
    local dump = {}
    for _, item in ipairs(sources(self)) do
      local path = api.nvim_buf_get_name(item.buf)
      if path ~= "" then
        dump[#dump + 1] = {
          path = path,
          line = item.line,
          condition = item.condition,
          hitCondition = item.hitCondition,
          logMessage = item.logMessage,
          enabled = true,
        }
      end
    end
    for item in pairs(self.disabled) do
      if api.nvim_buf_is_valid(item.buf) then
        local path = api.nvim_buf_get_name(item.buf)
        if path ~= "" then
          local pos = item.mark and api.nvim_buf_get_extmark_by_id(item.buf, self.ns, item.mark, {})
          local line = pos and pos[1] and (pos[1] + 1) or item.line
          dump[#dump + 1] = {
            path = path,
            line = line,
            condition = item.condition,
            hitCondition = item.hitCondition,
            logMessage = item.logMessage,
            enabled = false,
          }
        end
      end
    end
    local key = vim.json.encode(dump)
    if key ~= self.saved_key then
      self.saved_key = key
      self.store:save(dump)
    end
  end
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
  vim.bo[self.buf].modifiable = false
  api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(self.buf, self.ns, m.line - 1, m.col, { hl_group = m.group, end_col = m.end_col })
  end
  api.nvim_win_call(win, function()
    vim.fn.winrestview(view)
  end)
end

function Panel:dispose()
  if self.disposed then
    return
  end
  self.disposed = true
  self.prompt = nil
  self:detach()
  for _, listener in ipairs(self.listeners) do
    listener[self] = nil
  end
  api.nvim_del_autocmd(self.watch)
  for item in pairs(self.disabled) do
    forget(self, item)
  end
  self.runs = {}
  self.data_runs = {}
  if self.assembly and self.assembly.buf and api.nvim_buf_is_valid(self.assembly.buf) then
    api.nvim_buf_clear_namespace(self.assembly.buf, self.ns, 0, -1)
  end
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    api.nvim_buf_delete(self.buf, { force = true })
  end
end

local M = {}
function M.new(opts)
  local self = setmetatable({
    id = "breakpoints",
    session = opts.session,
    layout = opts.layout,
    refresh = opts.refresh,
    dap = opts.dap,
    bp = opts.breakpoints or require("dap.breakpoints"),
    assembly = opts.assembly,
    jump_source = opts.jump_source,
    notify = opts.notify or function(msg, level)
      vim.notify(msg, level, { title = "Debugger" })
    end,
    ns = api.nvim_create_namespace("rdbg.breakpoints"),
    disabled = {},
    snapshot = {},
    rows = {},
    listeners = {},
    serial = 0,
    runs = setmetatable({}, { __mode = "k" }),
    data_runs = setmetatable({}, { __mode = "k" }),
    exception_selected = setmetatable({}, { __mode = "k" }),
    fn_bps = {},
    persist = opts.persist,
  }, Panel)
  local function listen(event, fn)
    local listeners = self.dap.listeners.after[event]
    listeners[self] = fn
    table.insert(self.listeners, listeners)
  end
  for _, event in ipairs({ "restart", "event_initialized", "event_terminated", "event_exited", "disconnect" }) do
    listen(event, function(s, err)
      if event ~= "restart" or not err then
        self.runs[s] = nil
        self.data_runs[s] = nil
        self.jump = nil
        self.refresh()
      end
    end)
  end
  listen("setBreakpoints", function()
    self.refresh()
  end)
  listen("event_stopped", function()
    self.refresh()
  end)
  listen("event_breakpoint", function(s, body)
    local bp = body.breakpoint
    for _, run in ipairs({ self.runs[s] or {}, self.data_runs[s] or {} }) do
      for i, item in ipairs(run.items or {}) do
        if not run.pending and bp.id and item.state and item.state.id == bp.id then
          if body.reason == "removed" then
            table.remove(run.items, i)
          else
            item.state = bp
          end
          break
        end
      end
    end
    self.refresh()
  end)
  -- Offline native toggles have no DAP response to listen for.
  self.watch = api.nvim_create_autocmd({ "CursorHold", "TextChanged", "CmdlineLeave" }, {
    callback = function(ev)
      if self.win and ev.buf ~= self.buf and not temporary(self) then
        local previous = self.snapshot
        if not vim.deep_equal(previous, sources(self)) then
          self.refresh()
        end
      end
    end,
  })
  sources(self)
  return self
end

return M
