local api = vim.api
local views = require("rdbg.types").views

local labels = {
  source = "Source",
  assembly = "Assembly",
  locals = "Locals",
  watch = "Watch",
  registers = "Registers",
  memory = "Memory",
  stack = "Stack",
  threads = "Threads",
  breakpoints = "Breakpoints",
  output = "Output",
  repl = "REPL",
}

local tool_mouse_views = {
  locals = true,
  watch = true,
  registers = true,
  stack = true,
  threads = true,
  breakpoints = true,
}

local view_priorities = {
  locals = { ["row.expand"] = 10, ["row.collapse"] = 11, ["row.open"] = 12, ["row.set"] = 13 },
  registers = { ["row.expand"] = 10, ["row.collapse"] = 11, ["row.open"] = 12, ["row.set"] = 13, ["row.yank"] = 14 },
  watch = {
    ["watch.add"] = 10,
    ["watch.edit"] = 11,
    ["watch.delete"] = 12,
    ["row.expand"] = 13,
    ["row.collapse"] = 14,
    ["row.open"] = 15,
  },
  memory = { ["memory.goto"] = 9, ["memory.format"] = 10, ["memory.previous"] = 11, ["memory.next"] = 12 },
  stack = { ["row.open"] = 10, return_to_pc = 11 },
  threads = { ["row.open"] = 10, return_to_pc = 11 },
  breakpoints = {
    ["row.open"] = 10,
    ["breakpoint.enable"] = 11,
    ["breakpoint.delete"] = 12,
    ["breakpoint.clear"] = 13,
    ["breakpoint.edit"] = 14,
  },
  assembly = { step_over = 10, step_into = 11, ["breakpoint.toggle"] = 12, return_to_pc = 13, continue = 14 },
  source = {
    continue = 10,
    step_over = 11,
    step_into = 12,
    step_out = 13,
    ["breakpoint.toggle"] = 14,
    run_to_cursor = 15,
    return_to_pc = 16,
  },
  output = { ["output.input"] = 10, ["repl.toggle"] = 11, continue = 12 },
  repl = { ["output.input"] = 10, ["repl.toggle"] = 11, continue = 12 },
}

local global_priorities = {
  pause = 9, -- Keep the interrupt shortcut visible even in narrow running panes.
  ["memory.inspect"] = 16,
  palette = 30,
  help = 31,
  continue = 50,
  step_over = 51,
  step_into = 52,
  step_out = 53,
  return_to_pc = 54,
  evaluate = 55,
  ["layout.zoom"] = 60,
  ["layout.move"] = 61,
  ["layout.reset"] = 62,
  terminate = 63,
  ["workspace.toggle"] = 64,
}

local next_id = 0
local Controls = {}
Controls.__index = Controls

local function clean(text)
  return (tostring(text or ""):gsub("%c", " "))
end

local function escape_stl(text)
  return (clean(text):gsub("%%", "%%%%"))
end

local function fit(text, width)
  if width <= 0 then
    return ""
  end
  text = clean(text)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  local suffix = vim.o.ambiwidth == "double" and "." or "…"
  local suffix_w = vim.fn.strdisplaywidth(suffix)
  if width < suffix_w then
    return ""
  end
  if width == suffix_w then
    return suffix
  end
  local lo, hi = 0, vim.fn.strchars(text)
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    local prefix = vim.fn.strcharpart(text, 0, mid, true)
    if vim.fn.strdisplaywidth(prefix) + suffix_w <= width then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return vim.fn.strcharpart(text, 0, lo, true) .. suffix
end

local function get_ctx(self)
  if self.session and type(self.session.context) == "function" then
    return self.session:context()
  end
  if self.actions and type(self.actions.context) == "function" then
    return self.actions:context()
  end
  if self.actions and self.actions.session and type(self.actions.session.context) == "function" then
    return self.actions.session:context()
  end
  return (self.layout and self.layout.ctx) or {}
end

local function current_target(self, win)
  win = win or api.nvim_get_current_win()
  if not api.nvim_win_is_valid(win) then
    return {}
  end
  if self.actions and type(self.actions.target) == "function" then
    return api.nvim_win_call(win, function()
      return self.actions:target()
    end) or {}
  end
  local buf = api.nvim_win_get_buf(win)
  local cursor = api.nvim_win_get_cursor(win)
  local view = self.layout:view(win)
  if not view then
    return { win = win, buf = buf, line = cursor[1], col = cursor[2] }
  end
  local panel = self.panels[view]
  local row = panel and type(panel.row_at) == "function" and panel:row_at(cursor[1], cursor[2])
    or panel and type(panel.row) == "function" and panel:row(cursor[1])
    or nil
  return { view = view, win = win, buf = buf, line = cursor[1], col = cursor[2], row = row }
end

local function eval_action(self, action, ctx, target, resolve_err)
  if resolve_err then
    return false, resolve_err
  end
  if action.needs == "view" and not target.view then
    return false, "Focus a debug view first"
  end
  if action.needs == "row" and not target.row then
    return false, "No row selected"
  end
  if not self.actions.resolve and type(self.actions.status) == "function" then
    local ok, reason = self.actions:status(action.id, target)
    return not not ok, reason
  end
  if type(action.enabled) ~= "function" then
    return true, nil
  end
  local ok, reason = action.enabled(ctx, target)
  return not not ok, reason
end

local function action_priority(action, view, multi_tab)
  local id = action.id
  local vp = view and view_priorities[view]
  if vp and vp[id] then
    return vp[id]
  end
  if id == "view.next" then
    return multi_tab and 32 or 80
  end
  if id == "view.prev" then
    return multi_tab and 33 or 81
  end
  if id == "workspace.hide" then
    return (view and view ~= "source") and 35 or 65
  end
  if id == "help" then
    return (view and view ~= "source") and 31 or 70
  end
  if global_priorities[id] then
    return global_priorities[id]
  end
  if vim.startswith(id, "view.") then
    return 90
  end
  return 75
end

local function fuzzy_score(query, haystack)
  local q = vim.trim(clean(query)):lower()
  if q == "" then
    return 0
  end
  local h = haystack:lower()
  local total = 0
  for token in q:gmatch("%S+") do
    local s = h:find(token, 1, true)
    if s then
      local bonus = s == 1 and 40 or (h:sub(s - 1, s - 1):match("[%s%._%-]") and 25 or 10)
      total = total + 100 + bonus - math.min(s, 50)
    else
      local pos, score, streak = 1, 0, 0
      for i = 1, #token do
        local ch = token:sub(i, i)
        local found = h:find(ch, pos, true)
        if not found then
          return nil
        end
        if found == pos then
          streak = streak + 1
          score = score + 8 + streak * 4
        else
          streak = 0
          local boundary = found == 1 or h:sub(found - 1, found - 1):match("[%s%._%-]")
          score = score + (boundary and 10 or 2)
        end
        pos = found + 1
      end
      total = total + score
    end
  end
  return total
end

local function stop_insert()
  -- Unconditional: also clears a pending startinsert (restart_edit) when the palette
  -- is confirmed/cancelled synchronously before insert mode actually began.
  vim.cmd("stopinsert")
end

local function restore_focus(win)
  if win and api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
end

function Controls:_close_ui(restore, skip_win)
  local ui = self.ui
  if not ui then
    return
  end
  self.ui = nil
  stop_insert()
  for _, win in ipairs(ui.wins or {}) do
    if win and win ~= skip_win and api.nvim_win_is_valid(win) then
      pcall(api.nvim_win_close, win, true)
    end
  end
  if restore then
    restore_focus(ui.origin)
  end
end

function Controls:_collect_entries(ctx, target)
  local eval_target, resolve_err = target, nil
  if type(self.actions.resolve) == "function" then
    local resolved, err = self.actions:resolve(target)
    if resolved then
      eval_target = resolved
    else
      resolve_err = err or "Stale target"
    end
  end
  local view = eval_target.view
  local pane = view and self.layout:pane(view)
  local multi_tab = pane and #(self.layout:views(pane) or {}) > 1 or false
  local entries = {}
  for idx, action in ipairs(self.actions:list() or {}) do
    local ok, reason = eval_action(self, action, ctx, eval_target, resolve_err)
    local keys = action.keys or {}
    local keys_text = clean(table.concat(keys, ", "))
    local label = clean(action.label)
    local hint = clean(action.hint or action.label)
    table.insert(entries, {
      kind = "action",
      action = action,
      id = action.id,
      label = label,
      hint = hint,
      keys = keys,
      keys_text = keys_text,
      enabled = ok,
      reason = reason and clean(reason) or nil,
      prio = action_priority(action, view, multi_tab),
      order = idx,
      search = label .. " " .. clean(action.id) .. " " .. hint .. " " .. keys_text,
    })
  end
  table.sort(entries, function(a, b)
    if a.prio ~= b.prio then
      return a.prio < b.prio
    end
    return a.order < b.order
  end)
  return entries
end

function Controls:footer(width)
  if self.disposed then
    return ""
  end
  local target = current_target(self)
  if not target.view then
    return ""
  end
  width = width or (target.win and api.nvim_win_get_width(target.win)) or vim.o.columns
  if width <= 0 then
    return ""
  end
  local ctx = get_ctx(self)
  local entries = self:_collect_entries(ctx, target)
  -- Source keeps native mappings, so point to the global palette there.
  local more_id = target.view == "source" and "palette" or "help"
  local items, more = {}, nil
  for _, entry in ipairs(entries) do
    if entry.enabled and entry.keys[1] and not vim.startswith(entry.id, "view.") then
      local key = clean(entry.keys[1])
      if entry.id == more_id then
        more = key .. " more"
      elseif entry.id ~= "palette" and entry.id ~= "help"
        and not (target.view == "source" and entry.id == "workspace.hide") then
        table.insert(items, { text = key .. " " .. entry.hint, key = key })
      end
    end
  end
  if #items == 0 then
    return fit(more or "", width)
  end
  local sep = " · "
  local sep_w = vim.fn.strdisplaywidth(sep)
  local chosen = {}
  local used = more and (vim.fn.strdisplaywidth(more) + sep_w) or 0
  if used + vim.fn.strdisplaywidth(items[1].text) > width then
    more, used = nil, 0
  end
  for _, item in ipairs(items) do
    local w = vim.fn.strdisplaywidth(item.text)
    local need = #chosen > 0 and (sep_w + w) or w
    if used + need <= width then
      table.insert(chosen, item.text)
      used = used + need
      if #chosen == 5 then
        break
      end
    end
  end
  if more then
    table.insert(chosen, more)
  end
  if #chosen > 0 then
    return table.concat(chosen, sep)
  end
  if items[1].key ~= "" and vim.fn.strdisplaywidth(items[1].key) <= width then
    return items[1].key
  end
  return fit(items[1].text, width)
end

-- Escaped statusline hint for the focused workspace pane, or nil outside it.
-- Used by a statusline plugin that owns the (global) statusline instead of the
-- window-local writes below, so the two never compete (rdbg.statusline).
function Controls:hint(width, win)
  local origin = self.ui and self.ui.origin
  win = win or (origin and api.nvim_win_is_valid(origin) and origin) or api.nvim_get_current_win()
  if self.disposed or not self.layout:visible() or not api.nvim_win_is_valid(win) then
    return nil
  end
  if not self.layout:view(win) then
    return nil
  end
  width = width or (vim.o.laststatus == 3 and vim.o.columns or api.nvim_win_get_width(win))
  return escape_stl(api.nvim_win_call(win, function()
    return self:footer(width)
  end))
end

function Controls:_update_footer()
  if self.disposed or self.ui or not self.layout:visible() then
    return
  end
  local external = package.loaded["rdbg.statusline"]
  if external and external.active() then
    local hint = self:hint(external.width())
    if hint ~= self.last_hint then
      self.last_hint = hint
      external.changed()
    end
    return
  end
  for win in pairs(self.status_wins) do
    if not api.nvim_win_is_valid(win) then
      self.status_wins[win] = nil
    end
  end
  local active_view = self.layout:active()
  local active_win = active_view and self.layout:win(active_view) or nil
  for _, pane in ipairs(self.layout:panes()) do
    for _, view in ipairs(self.layout:views(pane)) do
      local win = self.layout:win(view)
      if win and api.nvim_win_is_valid(win) then
        if self.status_wins[win] == nil then
          self.status_wins[win] = vim.wo[win][0].statusline
        end
        local stl = ""
        if win == active_win then
          stl = escape_stl(self:footer(api.nvim_win_get_width(win)))
        end
        if vim.wo[win][0].statusline ~= stl then
          vim.wo[win][0].statusline = stl
        end
      end
    end
  end
end

local function on_value(row, col)
  return row.value_col ~= nil and row.value_end ~= nil and col ~= nil and col >= row.value_col and col < row.value_end
end

function Controls:_attach_mouse()
  if self.disposed or not self.layout:visible() then
    return
  end
  for buf in pairs(self.mouse_bufs) do
    if not api.nvim_buf_is_valid(buf) then
      self.mouse_bufs[buf] = nil
    end
  end
  for view in pairs(tool_mouse_views) do
    local win = self.layout:win(view)
    if win and api.nvim_win_is_valid(win) then
      local buf = api.nvim_win_get_buf(win)
      if buf ~= self.layout.scratch and not self.mouse_bufs[buf] and vim.bo[buf].buftype == "nofile" then
        self.mouse_bufs[buf] = true
        vim.keymap.set("n", "<LeftMouse>", function()
          local pos = vim.fn.getmousepos()
          self.press = { win = pos.winid, line = pos.line, col = pos.column }
          self.dragged = false
          return "<LeftMouse>"
        end, { buffer = buf, expr = true, silent = true })
        vim.keymap.set("n", "<2-LeftMouse>", function()
          local pos = vim.fn.getmousepos()
          local view = self.layout:view(pos.winid)
          local panel = self.panels[view]
          local row = pos.line > 0
            and panel
            and (panel.row_at and panel:row_at(pos.line, pos.column - 1) or panel.row and panel:row(pos.line))
          if pos.winid ~= api.nvim_get_current_win() or not row then
            return "<2-LeftMouse>"
          end
          -- The first release already opens navigation rows and values.
          -- Replay a plain press for native dragging, not word selection.
          local opened = view == "stack" or view == "threads" or view == "breakpoints" or on_value(row, pos.column - 1)
          self.press = { win = pos.winid, line = pos.line, col = pos.column, clicks = 2, opened = opened }
          self.dragged = false
          return "<LeftMouse>"
        end, { buffer = buf, expr = true, silent = true })
        vim.keymap.set("n", "<LeftDrag>", function()
          self.dragged = true
          return "<LeftDrag>"
        end, { buffer = buf, expr = true, silent = true })
        local function release()
          local pos = vim.fn.getmousepos()
          local press, dragged = self.press, self.dragged
          self.press, self.dragged = nil, false
          local cur = api.nvim_get_current_win()
          local matched = press and not press.opened and pos.winid == press.win and pos.line == press.line and pos.column == press.col
            or (not press and pos.winid == cur and api.nvim_win_get_cursor(cur)[1] == pos.line)
          if not self.disposed and not dragged and matched and pos.winid > 0 and pos.line > 0 and pos.column > 0 then
            vim.schedule(function()
              if not self.disposed then
                self:click({ win = pos.winid, line = pos.line, col = pos.column - 1, clicks = press and press.clicks })
              end
            end)
          end
          return "<LeftRelease>"
        end
        vim.keymap.set("n", "<LeftRelease>", release, { buffer = buf, expr = true, silent = true })
        vim.keymap.set("n", "<2-LeftRelease>", release, { buffer = buf, expr = true, silent = true })
      end
    end
  end
end

function Controls:_sync()
  if self.disposed then
    return
  end
  self:_attach_mouse()
  self:_update_footer()
end

function Controls:help()
  if self.disposed then
    return nil
  end
  if self.ui and self.ui.kind == "help" then
    self:_close_ui(true)
    return nil
  end
  local origin = (self.ui and self.ui.origin) or api.nvim_get_current_win()
  self:_close_ui(false)

  local ctx = get_ctx(self)
  local target = current_target(self, origin)
  local entries = self:_collect_entries(ctx, target)

  local key_width = 1
  for _, entry in ipairs(entries) do
    local k = entry.keys_text ~= "" and entry.keys_text or "-"
    key_width = math.max(key_width, math.min(18, vim.fn.strdisplaywidth(k)))
  end

  local lines = {}
  local max_w = 24
  for _, entry in ipairs(entries) do
    local k = entry.keys_text ~= "" and entry.keys_text or "-"
    local pad = string.rep(" ", math.max(1, key_width - vim.fn.strdisplaywidth(k) + 2))
    local line = k .. pad .. entry.label
    if not entry.enabled then
      line = line .. "  [disabled" .. (entry.reason and (": " .. entry.reason) or "") .. "]"
    end
    lines[#lines + 1] = line
    max_w = math.max(max_w, vim.fn.strdisplaywidth(line))
  end
  if #lines == 0 then
    lines[1] = "No actions available"
  end

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "rdbg_help"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local ns = api.nvim_create_namespace("rdbg.controls.help")
  for i, entry in ipairs(entries) do
    if not entry.enabled then
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #lines[i], hl_group = "Comment" })
    end
  end

  local width = math.min(max_w + 2, math.max(20, vim.o.columns - 4))
  local height = math.min(#lines, math.max(1, vim.o.lines - 4))
  local row = math.max(0, math.floor((vim.o.lines - height - 2) / 2))
  local col = math.max(0, math.floor((vim.o.columns - width - 2) / 2))
  local title_view = target.view and (" · " .. (labels[target.view] or clean(target.view))) or ""
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = require("config.popup").border(),
    title = clean(" Help" .. title_view .. " · Esc/q close "),
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  local handle = {
    kind = "help",
    origin = origin,
    win = win,
    buf = buf,
    wins = { win },
    entries = entries,
  }

  function handle:close()
    self._controls:_close_ui(true)
  end

  function handle:confirm()
    if not api.nvim_win_is_valid(win) then
      return false, "Closed"
    end
    local line = api.nvim_win_get_cursor(win)[1]
    local entry = entries[line]
    if not entry then
      return false, "No action"
    end
    if not entry.enabled then
      return false, entry.reason or "Action is disabled"
    end
    self._controls:_close_ui(true)
    return self._controls.actions:dispatch(entry.id, target)
  end

  handle._controls = self
  self.ui = handle

  local opts = { buffer = buf, silent = true }
  vim.keymap.set("n", "<Esc>", function()
    handle:close()
  end, opts)
  vim.keymap.set("n", "q", function()
    handle:close()
  end, opts)
  vim.keymap.set("n", "g?", function()
    handle:close()
  end, opts)
  vim.keymap.set("n", "<CR>", function()
    handle:confirm()
  end, opts)

  return handle
end

function Controls:palette()
  if self.disposed then
    return nil
  end
  local origin = (self.ui and self.ui.origin) or api.nvim_get_current_win()
  self:_close_ui(false)

  local ctx = get_ctx(self)
  local target = current_target(self, origin)
  local action_entries = self:_collect_entries(ctx, target)

  local width = math.min(76, math.max(24, vim.o.columns - 6))
  local list_height = math.min(math.max(3, #action_entries), math.max(3, vim.o.lines - 8))
  local total_h = list_height + 5
  local top_row = math.max(0, math.floor((vim.o.lines - total_h) / 2))
  local left_col = math.max(0, math.floor((vim.o.columns - width - 2) / 2))

  local prompt_buf = api.nvim_create_buf(false, true)
  vim.bo[prompt_buf].bufhidden = "wipe"
  vim.b[prompt_buf].completion = false -- blink must not consume Enter to complete a filter
  vim.bo[prompt_buf].filetype = "rdbg_palette_prompt"

  local list_buf = api.nvim_create_buf(false, true)
  vim.bo[list_buf].bufhidden = "wipe"
  vim.bo[list_buf].filetype = "rdbg_palette"
  vim.bo[list_buf].modifiable = false

  local prompt_win = api.nvim_open_win(prompt_buf, true, {
    relative = "editor",
    row = top_row,
    col = left_col,
    width = width,
    height = 1,
    style = "minimal",
    border = require("config.popup").border("code"),
    title = " Debug Palette · Enter run · Esc cancel ",
  })
  local list_win = api.nvim_open_win(list_buf, false, {
    relative = "editor",
    row = top_row + 3,
    col = left_col,
    width = width,
    height = list_height,
    style = "minimal",
    border = require("config.popup").border("code"),
  })
  vim.wo[prompt_win].wrap = false
  vim.wo[list_win].wrap = false
  vim.wo[list_win].cursorline = true

  local ns = api.nvim_create_namespace("rdbg.controls.palette")
  local p = {
    kind = "palette",
    origin = origin,
    target = target,
    ctx = ctx,
    mode = "actions",
    entries = action_entries,
    filtered = {},
    selected = 1,
    query = "",
    message = nil,
    prompt_win = prompt_win,
    prompt_buf = prompt_buf,
    list_win = list_win,
    list_buf = list_buf,
    wins = { prompt_win, list_win },
    _controls = self,
  }

  local function render()
    if not api.nvim_buf_is_valid(list_buf) or not api.nvim_win_is_valid(list_win) then
      return
    end
    local w = api.nvim_win_get_width(list_win)
    local lines = {}
    local marks = {}
    for i, item in ipairs(p.filtered) do
      local prefix = i == p.selected and "> " or "  "
      local suffix = ""
      if item.keys_text and item.keys_text ~= "" then
        suffix = suffix .. "  [" .. item.keys_text .. "]"
      end
      if not item.enabled then
        suffix = suffix .. "  (disabled" .. (item.reason and (": " .. item.reason) or "") .. ")"
      end
      local line = fit(prefix .. item.label .. suffix, w)
      lines[i] = line
      if not item.enabled then
        table.insert(marks, { i - 1, 0, #line, "Comment" })
      elseif i == p.selected then
        table.insert(marks, { i - 1, 0, #line, "RdbgSelected" })
      end
    end
    if #lines == 0 then
      lines[1] = fit("  No matching commands", w)
      table.insert(marks, { 0, 0, #lines[1], "Comment" })
    end
    vim.bo[list_buf].modifiable = true
    api.nvim_buf_set_lines(list_buf, 0, -1, false, lines)
    vim.bo[list_buf].modifiable = false
    api.nvim_buf_clear_namespace(list_buf, ns, 0, -1)
    for _, m in ipairs(marks) do
      api.nvim_buf_set_extmark(list_buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
    end
    local cursor_line = math.max(1, math.min(p.selected, #lines))
    api.nvim_win_set_cursor(list_win, { cursor_line, 0 })
    if api.nvim_win_is_valid(prompt_win) then
      local title
      if p.message then
        title = clean(" " .. p.message .. " ")
      elseif p.mode == "move_pane" then
        local vname = labels[target.view] or clean(target.view)
        title = clean(" Move " .. vname .. " to pane · Enter confirm · Esc cancel ")
      else
        title = " Debug Palette · Enter run · Esc cancel "
      end
      api.nvim_win_set_config(prompt_win, { title = title })
    end
  end

  function p:filter(query)
    p.query = tostring(query or "")
    p.message = nil
    local matches = {}
    for idx, item in ipairs(p.entries) do
      local score = fuzzy_score(p.query, item.search)
      if score ~= nil then
        table.insert(matches, { item = item, score = score, idx = idx })
      end
    end
    table.sort(matches, function(a, b)
      if a.score ~= b.score then
        return a.score > b.score
      end
      return a.idx < b.idx
    end)
    p.filtered = {}
    for i, m in ipairs(matches) do
      p.filtered[i] = m.item
    end
    p.selected = #p.filtered > 0 and 1 or 0
    render()
  end

  function p:move(delta)
    if #p.filtered == 0 then
      return
    end
    p.message = nil
    p.selected = ((p.selected - 1 + delta) % #p.filtered) + 1
    render()
  end

  function p:cancel()
    p._controls:_close_ui(true)
    return false, "Cancelled"
  end

  local function enter_move_chooser()
    local view = target.view
    local current_pane = view and self.layout:pane(view) or nil
    local dests = {}
    for _, pane in ipairs(self.layout:panes()) do
      if pane ~= current_pane then
        local vnames = {}
        for _, v in ipairs(self.layout:views(pane)) do
          table.insert(vnames, labels[v] or clean(v))
        end
        local label = clean(pane .. (#vnames > 0 and (" (" .. table.concat(vnames, ", ") .. ")") or ""))
        table.insert(dests, {
          kind = "pane",
          pane = pane,
          label = label,
          keys_text = "",
          enabled = true,
          search = label .. " " .. clean(pane),
        })
      end
    end
    if #dests == 0 then
      table.insert(dests, {
        kind = "pane",
        pane = nil,
        label = "No other destination pane",
        keys_text = "",
        enabled = false,
        reason = "Only one pane is visible",
        search = "no other destination pane",
      })
    end
    p.mode = "move_pane"
    p.entries = dests
    p.message = nil
    if api.nvim_buf_is_valid(prompt_buf) then
      api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { "" })
    end
    p:filter("")
    return true, "choose_pane"
  end

  function p:confirm()
    local item = p.filtered[p.selected]
    if not item then
      p.message = "No matching command"
      render()
      return false, p.message
    end
    if not item.enabled then
      p.message = item.reason or "Action is disabled"
      render()
      return false, p.message
    end
    if p.mode == "actions" and item.id == "layout.move" then
      return enter_move_chooser()
    end
    if p.mode == "move_pane" then
      local pane = item.pane
      p._controls:_close_ui(true)
      return p._controls.actions:dispatch("layout.move", vim.tbl_extend("force", {}, target, { pane = pane }))
    end
    local id = item.id
    p._controls:_close_ui(true)
    return p._controls.actions:dispatch(id, target)
  end

  self.ui = p
  p:filter("")

  local popts = { buffer = prompt_buf, silent = true }
  for _, m in ipairs({ "i", "n" }) do
    vim.keymap.set(m, "<Esc>", function()
      p:cancel()
    end, popts)
    vim.keymap.set(m, "<C-c>", function()
      p:cancel()
    end, popts)
    vim.keymap.set(m, "<CR>", function()
      p:confirm()
    end, popts)
    vim.keymap.set(m, "<Down>", function()
      p:move(1)
    end, popts)
    vim.keymap.set(m, "<C-n>", function()
      p:move(1)
    end, popts)
    vim.keymap.set(m, "<C-j>", function()
      p:move(1)
    end, popts)
    vim.keymap.set(m, "<Up>", function()
      p:move(-1)
    end, popts)
    vim.keymap.set(m, "<C-k>", function()
      p:move(-1)
    end, popts)
  end
  vim.keymap.set("n", "j", function()
    p:move(1)
  end, popts)
  vim.keymap.set("n", "k", function()
    p:move(-1)
  end, popts)
  vim.keymap.set("n", "q", function()
    p:cancel()
  end, popts)

  local lopts = { buffer = list_buf, silent = true }
  vim.keymap.set("n", "<Esc>", function()
    p:cancel()
  end, lopts)
  vim.keymap.set("n", "q", function()
    p:cancel()
  end, lopts)
  vim.keymap.set("n", "j", function()
    p:move(1)
  end, lopts)
  vim.keymap.set("n", "k", function()
    p:move(-1)
  end, lopts)
  vim.keymap.set("n", "<CR>", function()
    p:confirm()
  end, lopts)

  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = self.augroup,
    buffer = prompt_buf,
    callback = function()
      if self.ui == p and api.nvim_buf_is_valid(prompt_buf) then
        local line = api.nvim_buf_get_lines(prompt_buf, 0, 1, false)[1] or ""
        p:filter(line)
      end
    end,
  })

  vim.cmd("startinsert")
  return p
end

function Controls:click(target)
  if self.disposed then
    return false, "Disposed"
  end
  if not target then
    local pos = vim.fn.getmousepos()
    if pos.winid == 0 then
      return false, "No window"
    end
    target = {
      win = pos.winid,
      line = pos.line > 0 and pos.line or nil,
      col = pos.column > 0 and (pos.column - 1) or nil,
    }
  end

  if target.view and target.line == nil then
    if not vim.tbl_contains(views, target.view) then
      return false, "Unknown view"
    end
    local pane = self.layout:pane(target.view)
    if not pane then
      return false, "View is not visible"
    end
    if target.win then
      if not api.nvim_win_is_valid(target.win) then
        return false, "Invalid window"
      end
      local win_view = self.layout:view(target.win)
      if not win_view or self.layout:pane(win_view) ~= pane then
        return false, "Stale tab target"
      end
    end
    return self.actions:dispatch("view." .. target.view, { view = target.view, win = target.win })
  end

  local win = target.win
  local line = target.line
  if not win or not api.nvim_win_is_valid(win) then
    return false, "Invalid window"
  end
  local view = self.layout:view(win)
  if not view then
    return false, "Not a debug window"
  end
  if view == "source" or view == "output" or view == "repl" then
    return false, "Native interaction"
  end
  if type(line) ~= "number" or line < 1 then
    return false, "Outside content"
  end
  local buf = api.nvim_win_get_buf(win)
  if line > api.nvim_buf_line_count(buf) then
    return false, "Outside content"
  end
  local panel = self.panels[view]
  if not panel or type(panel.row) ~= "function" then
    return false, "No panel"
  end
  local row = type(panel.row_at) == "function" and panel:row_at(line, target.col) or panel:row(line)
  if not row then
    return false, "No actionable row"
  end
  local col = target.col
  local resolved = { view = view, win = win, buf = buf, line = line, row = row, col = col }

  if row.disclosure ~= nil or row.value_col ~= nil or view == "locals" or view == "watch" or view == "registers" then
    if (target.clicks or 1) >= 2 or on_value(row, col) then
      return self.actions:dispatch("row.open", resolved)
    end
    if
      row.expandable
      and row.disclosure ~= nil
      and col ~= nil
      and col >= row.disclosure
      and col <= row.disclosure + 1
    then
      return self.actions:dispatch(row.expanded and "row.collapse" or "row.expand", resolved)
    end
    return false, "Native selection"
  end

  -- Breakpoints rows carry the byte range of their enabled checkbox.
  if view == "breakpoints" and row.checkbox_col and col and col >= row.checkbox_col and col < row.checkbox_end then
    return self.actions:dispatch("breakpoint.enable", resolved)
  end
  if view == "stack" or view == "threads" or view == "breakpoints" then
    return self.actions:dispatch("row.open", resolved)
  end

  return false, "Native selection"
end

function Controls:dispose()
  if self.disposed then
    return
  end
  self:_close_ui(false)
  self.disposed = true
  if self.unsub then
    self.unsub()
    self.unsub = nil
  end
  if self.layout and self.layout.set_click and self.layout.click == self.click_cb then
    self.layout:set_click(nil)
  end
  if self.augroup then
    pcall(api.nvim_del_augroup_by_id, self.augroup)
    self.augroup = nil
  end
  for buf in pairs(self.mouse_bufs) do
    if api.nvim_buf_is_valid(buf) then
      pcall(vim.keymap.del, "n", "<LeftMouse>", { buffer = buf })
      pcall(vim.keymap.del, "n", "<2-LeftMouse>", { buffer = buf })
      pcall(vim.keymap.del, "n", "<2-LeftRelease>", { buffer = buf })
      pcall(vim.keymap.del, "n", "<LeftDrag>", { buffer = buf })
      pcall(vim.keymap.del, "n", "<LeftRelease>", { buffer = buf })
    end
  end
  self.mouse_bufs = {}
  for win, prev in pairs(self.status_wins) do
    if api.nvim_win_is_valid(win) then
      vim.wo[win][0].statusline = prev
    end
  end
  self.status_wins = {}
end

local M = {}

function M.new(opts)
  assert(opts and opts.actions and opts.layout, "controls requires actions and layout")
  next_id = next_id + 1
  local self = setmetatable({
    actions = opts.actions,
    layout = opts.layout,
    panels = opts.panels or {},
    session = opts.session,
    disposed = false,
    ui = nil,
    mouse_bufs = {},
    status_wins = {},
    press = nil,
  }, Controls)

  self.augroup = api.nvim_create_augroup("RdbgControls" .. next_id, {})
  self.click_cb = function(target)
    return self:click(target)
  end
  if self.layout.set_click then
    self.layout:set_click(self.click_cb)
  end
  if self.layout.subscribe then
    self.unsub = self.layout:subscribe(function()
      if not self.disposed then
        self:_sync()
      end
    end)
  end

  api.nvim_create_autocmd("WinClosed", {
    group = self.augroup,
    callback = function(ev)
      local ui = self.ui
      if not ui then
        return
      end
      local closed = tonumber(ev.match)
      if vim.tbl_contains(ui.wins or {}, closed) then
        self:_close_ui(false, closed)
        vim.schedule(function()
          if not self.disposed then
            restore_focus(ui.origin)
            self:_sync()
          end
        end)
      end
    end,
  })

  api.nvim_create_autocmd({ "WinEnter", "BufWinEnter", "CursorMoved", "WinResized" }, {
    group = self.augroup,
    callback = function()
      if not self.disposed and not self.ui and not self.layout.busy and self.layout:visible() then
        self:_sync()
      end
    end,
  })

  self:_sync()
  return self
end

return M
