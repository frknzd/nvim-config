-- Neon is display-only. The buffer is authoritative; effects live for one fade.
local M, api = {}, vim.api
local ns = api.nvim_create_namespace("neon.afterglow")
local opts = {
  color = "#9ffff0",
  duration = 420,
  interval = 33,
  max_chars = 256,
  max_bytes = 8192,
  max_lines = 50000,
}
local buffers, groups = {}, {}
local enabled, running, generation = true, false, 0
local utf8 = "()([%z\1-\127\194-\244][\128-\191]*)()"
local function now()
  return vim.uv.hrtime() / 1e6
end

local function color(base, age)
  local step = math.floor(age * 12)
  local name = ("NeonAfterglow_%06x_%d"):format(base, step)
  if not groups[name] then
    local strength = (1 - step / 12) ^ 2
    local bright, value = tonumber(opts.color:sub(2), 16), 0
    for _, scale in ipairs({ 65536, 256, 1 }) do
      local a, b = math.floor(base / scale) % 256, math.floor(bright / scale) % 256
      value = value + math.floor(a + strength * (b - a)) * scale
    end
    api.nvim_set_hl(0, name, { fg = value, bold = step < 3 })
    groups[name] = true
  end
  return name
end

local function foreground(buf, row, col, fallback)
  local info = vim.inspect_pos(buf, row, col, { extmarks = false })
  for _, source in ipairs({ info.syntax or {}, info.treesitter or {}, info.semantic_tokens or {} }) do
    for _, item in ipairs(source) do
      fallback = api.nvim_get_hl(0, { name = item.hl_group, link = false, create = false }).fg or fallback
    end
  end
  return fallback
end

local function render(buf, state, time, normal)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local live = {}
  for _, e in ipairs(state.effects) do
    local age = (time - e.time) / opts.duration
    local line = state.lines and state.lines[e.row + 1]
    if age < 1 and line and e.col + e.size <= #line then
      live[#live + 1] = e
      local base = foreground(buf, e.row, e.col, normal.fg or 0xdddddd)
      api.nvim_buf_set_extmark(buf, ns, e.row, e.col, {
        end_col = e.col + e.size,
        hl_group = color(base, age),
        priority = 220,
        hl_mode = "combine",
        undo_restore = false,
        invalidate = true,
      })
    end
  end
  state.effects = live
  state.dirty = #live > 0
  return state.dirty
end

local function frame(token)
  if token ~= generation then
    return
  end
  running = false
  local time, normal = now(), api.nvim_get_hl(0, { name = "Normal", link = false })
  for buf, state in pairs(buffers) do
    if state.dirty and api.nvim_buf_is_loaded(buf) then
      running = render(buf, state, time, normal) or running
    end
  end
  if running then
    vim.defer_fn(function()
      frame(token)
    end, opts.interval)
  end
end

local function redraw(state)
  state.dirty = true
  if running then
    return
  end
  running = true
  local token = generation
  vim.schedule(function()
    frame(token)
  end)
end

-- on_lines gives half-open old and new line ranges. Keep an exact preimage
-- for the next notification, including undo, reload, and edits while disabled.
local function snapshot(buf, state)
  state.effects, state.hint, state.erase, state.join = {}, nil, nil, nil
  state.lines = enabled and api.nvim_buf_line_count(buf) <= opts.max_lines and api.nvim_buf_get_lines(buf, 0, -1, false)
    or nil
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
end

local function splice(lines, first, last, fresh)
  local n, delta = #lines, first + #fresh - last
  if delta ~= 0 then
    table.move(lines, last + 1, n, last + 1 + delta)
  end
  for i = n + delta + 1, n do
    lines[i] = nil
  end
  for i, text in ipairs(fresh) do
    lines[first + i] = text
  end
end

local function continuation(s, i)
  local byte = s:byte(i)
  return byte and byte >= 128 and byte < 192
end

-- Trim unchanged context without ever splitting a multibyte character.
local function change(old, new, hint)
  local start, a, b = 0, #old, #new
  local limit = math.min(a, b)
  while start < limit and old:byte(start + 1) == new:byte(start + 1) do
    start = start + 1
  end
  if hint and hint < start and old:sub(hint + 1 + math.max(0, a - b)) == new:sub(hint + 1 + math.max(0, b - a)) then
    start = hint
  end
  while continuation(old, start + 1) do
    start = start - 1
  end
  while a > start and b > start and old:byte(a) == new:byte(b) do
    a, b = a - 1, b - 1
  end
  while continuation(old, a + 1) do
    a, b = a + 1, b + 1
  end
  return start, a, b
end

local function position(first, text, offset)
  local row, col = first, 0
  for i in text:sub(1, offset):gmatch("()\n") do
    row, col = row + 1, i
  end
  return row, offset - col
end

local function before(r, c, row, col)
  return r < row or (r == row and c < col)
end

local function animate(state, first, old, new, hint)
  if old == new then
    return
  end
  local start, a, b = change(old, new, hint)
  local row, col = position(first, old, start)
  local er, ec = position(first, old, a)
  local nr, nc = position(first, new, b)
  local effects, time = {}, now()
  -- Keep the original timestamps of surviving characters. Extmarks are only
  -- the rendered frame: undo can splice them *after* on_lines has returned.
  for _, e in ipairs(state.effects) do
    if before(e.row, e.col, row, col) then
      effects[#effects + 1] = e
    elseif not before(e.row, e.col, er, ec) then
      if e.row == er then
        e.col = nc + e.col - ec
      end
      e.row = e.row + nr - er
      effects[#effects + 1] = e
    end
  end
  local removed, added = old:sub(start + 1, a), new:sub(start + 1, b)
  local mode = api.nvim_get_mode().mode
  -- Replace-mode <BS> deletes the typed char, then reinserts the original
  -- (reported in mode "n"): that restored text is not new input.
  local restoring = state.erase and added ~= "" and mode == "n"
  if added ~= "" and not restoring then
    for i, ch in added:gmatch(utf8) do
      if ch == "\n" then
        row, col = row + 1, 0
      else
        if not ch:match("%s") and i > #added - opts.max_chars * 4 then
          effects[#effects + 1] = { row = row, col = col, size = #ch, time = time }
        end
        col = col + #ch
      end
    end
  elseif removed ~= "" and added == "" and mode:match("^R") then
    state.erase = true
  end
  while #effects > opts.max_chars do
    table.remove(effects, 1)
  end
  state.effects = effects
  redraw(state)
end

local function on_lines(_, buf, _, first, last, finish, bytes)
  local state = buffers[buf]
  local lines, hint = state.lines, state.hint
  state.hint = nil
  if not enabled or vim.bo[buf].buftype ~= "" then
    state.lines = nil
    return
  end
  if not lines or #lines + finish - last > opts.max_lines then
    if lines or api.nvim_buf_line_count(buf) <= opts.max_lines then
      snapshot(buf, state)
    end
    return
  end
  local fresh = api.nvim_buf_get_lines(buf, first, finish, false)
  local function join(list, lo, hi)
    return hi >= lo and table.concat(list, "\n", lo, hi) .. "\n" or ""
  end
  local old = bytes <= opts.max_bytes and join(lines, first + 1, last)
  splice(lines, first, last, fresh)
  -- J reports a newline replacement, then separate line updates for the
  -- combined line and removed rows. Don't flash the moved text.
  local joining = hint and hint.join and first == hint.row and finish == last
  local pending = state.join
  state.join = nil
  local new = old and #fresh <= opts.max_bytes and join(fresh, 1, #fresh)
  if joining and new and #new <= opts.max_bytes then
    state.join = { row = first, old = old, new = new }
    return
  elseif pending and pending.row + 1 == first and finish == first and last > first and old then
    first, old, new = pending.row, pending.old .. old, pending.new
  end
  if not old or not new or #new > opts.max_bytes then
    state.effects = {}
    redraw(state)
    return
  end
  animate(state, first, old, new, hint and hint.row == first and hint.col or nil)
end

local function attach(buf)
  if buffers[buf] or vim.bo[buf].buftype ~= "" or not api.nvim_buf_is_loaded(buf) then
    return
  end
  local state = {}
  buffers[buf] = state
  snapshot(buf, state)
  api.nvim_buf_attach(buf, false, {
    on_lines = on_lines,
    -- Only disambiguate repeated text (e.g. deleting the first 'a' in 'aaa').
    on_bytes = function(_, _, _, row, col, _, old_rows, _, _, new_rows)
      state.hint = { row = row, col = col, join = old_rows > 0 and new_rows == 0 }
    end,
    on_reload = function()
      snapshot(buf, state)
    end,
    on_detach = function()
      buffers[buf] = nil
    end,
  })
end

function M.is_enabled()
  return enabled
end
function M.set_enabled(value)
  enabled, running, generation = value, false, generation + 1
  for buf, state in pairs(buffers) do
    state.dirty, state.erase = false, nil
    if api.nvim_buf_is_loaded(buf) then
      snapshot(buf, state)
    end
  end
end

function M.setup(config)
  opts = vim.tbl_extend("force", opts, config or {})
  groups = {}
  M.set_enabled(enabled)
  local group = api.nvim_create_augroup("NeonAfterglow", { clear = true })
  api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(ev)
      attach(ev.buf)
    end,
  })
  api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      groups = {}
    end,
  })
  vim.on_key(function()
    local state = buffers[api.nvim_get_current_buf()]
    if state then
      state.erase = nil
    end
  end, ns)
  api.nvim_create_user_command("NeonToggle", function()
    M.set_enabled(not enabled)
  end, { desc = "Toggle editing afterglow", force = true })
  attach(api.nvim_get_current_buf())
end

return M
