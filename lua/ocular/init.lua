-- ocular: dim code by how related it is to the scope under the cursor.
--
-- The anchor is the innermost function/method (else type, else any non-namespace symbol) around the
-- cursor, from LSP textDocument/documentSymbol, so it works for any language server. Relations come
-- only from the background reference index (ocular.index: every occurrence resolved with
-- textDocument/definition), never from name matching, so a same-named but unrelated symbol is
-- never lit. Every line gets a layer:
--   0 anchor      the anchor's whole range                                     (full colour)
--   1 direct      in-file symbols the anchor uses, lines that use the anchor, headers of the
--                 anchor's enclosing scopes
--   2 indirect    in-file symbols the direct ones use, functions around the anchor's uses, the rest
--                 of an enclosing type, headers of related members' types
--   3 unrelated   everything else
-- Dimmed lines keep their hues: each tree-sitter capture's colour is mixed toward the background
-- by `config.dim[layer + 1]` (OKLab), so syntax stays readable while fading with distance.
local S = require("ocular.symbols")
local index = require("ocular.index")
local lens = require("ocular.lens")
local M = {}

M.config = {
  -- Dimming of the unrelated layer; the layers in between step down linearly from it. The mix is
  -- done in OKLab, whose lightness is already perceptual (a cube-root response to linear light,
  -- the usual model of brightness perception), so equal steps in the mix look equally spaced.
  strength = 0.5,
  dim = nil, -- explicit per-layer amounts { anchor, direct, indirect, unrelated } override strength
  debounce = 30, -- ms after the cursor settles before recomputing (queries are in-memory)
  prebuild = true, -- index LSP buffers in the background even while ocular is off
  fade = 25, -- ms time constant of the dimming animation (~95% there after 3x); 0 = instant
  priority = 5000, -- above every highlight it re-colours (tree-sitter, semantic tokens, plugins)
  index = {}, -- overrides for ocular.index.config
  lens = {}, -- overrides for ocular.lens.config
}

local api = vim.api
local ns = api.nvim_create_namespace("ocular")
local augroup = api.nvim_create_augroup("ocular", { clear = true })
local FAR = 3
local enabled = false
local lensing = false -- fold unrelated code too (ocular.lens)
local map_keys, unmap_keys -- buffer-local keys, defined with the lens helpers below
local views = {} ---@type table<integer, table> win -> { buf, tick, key, lines }
local frames = {} ---@type table<integer, table> win -> per-redraw capture rows
local timer = assert(vim.uv.new_timer())

-- ── Colours ─────────────────────────────────────────────────────────────────

local mix = require("linestrip").mix
local made = {} ---@type table<string, true>
local fg_cache = {} ---@type table<string, integer|false>

local function hl_fg(name)
  local ok, h = pcall(api.nvim_get_hl, 0, { name = name, link = false, create = false })
  return ok and h.fg or nil
end

--- Resolve a capture's foreground like the highlighter does: @a.b.lang -> @a.b -> @a.
local function capture_fg(capture, lang)
  local key = capture .. "." .. lang
  if fg_cache[key] == nil then
    local fg = hl_fg("@" .. key)
    local name = capture
    while not fg and name do
      fg = hl_fg("@" .. name)
      name = name:match("^(.*)%.[^.]+$")
    end
    fg_cache[key] = fg or false
  end
  return fg_cache[key] or nil
end

--- A highlight group with `fg` mixed `amount` (0..1) toward the background, in 1% steps so the
--- groups stay few while fades look continuous. Exposed for tests.
function M.dim_group(fg, amount)
  local q = math.floor(amount * 100 + 0.5)
  local name = ("Ocular%03d_%06x"):format(q, fg)
  if not made[name] then
    local bg = api.nvim_get_hl(0, { name = "Normal", link = false }).bg or 0x1e1e1e
    api.nvim_set_hl(0, name, { fg = mix(fg, bg, q / 100) })
    made[name] = true
  end
  return name
end

--- Per-layer dim amounts stepping evenly from 0 (anchor) to `strength` (unrelated).
function M.linear(strength)
  local dim = {}
  for layer = 0, FAR do
    dim[layer + 1] = strength * layer / FAR
  end
  return dim
end
M.config.dim = M.linear(M.config.strength)

-- ── Layers ──────────────────────────────────────────────────────────────────

--- Row -> layer for rows below FAR, from { sr, er, layer } ranges. Exposed for tests.
function M.layer_lines(ranges)
  local lines = {}
  for _, r in ipairs(ranges) do
    for row = r[1], r[2] do
      if r[3] < (lines[row] or FAR) then
        lines[row] = r[3]
      end
    end
  end
  return lines
end

--- Layer ranges for `anchor` from the index; also returns the occurrences worth resolving first.
local function relate(ix, anchor)
  local ranges, wanted = {}, {}
  local function add(sr, er, layer)
    ranges[#ranges + 1] = { sr, er, layer }
  end
  -- Enclosing scopes keep both ends: the header (through the name) and the closing line, so the
  -- structure (`namespace x {` ... `} // namespace x`) stays readable around folded code.
  local function headers(node, layer)
    local up = node.parent
    while up do
      add(up.sr, math.max(up.sr, up.sel_row), layer)
      add(up.er, up.er, layer)
      up = up.parent
    end
  end

  add(anchor.sr, anchor.er, 0)
  headers(anchor, 1)
  local up = anchor.parent
  while up do
    if S.TYPE[up.kind] then
      add(up.sr, up.er, 2)
    end
    up = up.parent
  end

  --- In-file symbols used inside `node`, outside the anchor's scope chain.
  local function uses(node)
    local hits = index.occurrences(ix, node.sr, node.er)
    vim.list_extend(wanted, hits)
    local out, seen = {}, {}
    for _, h in ipairs(hits) do
      local target = index.target(ix, h.occ)
      if target and not seen[target] and not S.nested(target, anchor) then
        seen[target] = true
        out[#out + 1] = target
      end
    end
    return out
  end

  local direct = uses(anchor)
  for _, node in ipairs(direct) do
    add(node.sr, node.er, 1)
    headers(node, 2)
  end
  for _, node in ipairs(direct) do
    for _, second in ipairs(uses(node)) do
      add(second.sr, second.er, 2)
    end
  end

  -- Uses of the anchor elsewhere: the line is direct, the scope around it indirect.
  local named = index.named(ix, anchor.name)
  vim.list_extend(wanted, named)
  for _, h in ipairs(named) do
    if (h.row < anchor.sr or h.row > anchor.er) and index.target(ix, h.occ) == anchor then
      add(h.row, h.row, 1)
      local scope = S.scope_at(ix.list, h.row)
      if scope and not S.contains(scope, anchor) then
        add(scope.sr, scope.er, 2)
      end
    end
  end
  return ranges, wanted
end

-- ── Updating ────────────────────────────────────────────────────────────────

local function redraw(win)
  if api.nvim_win_is_valid(win) then
    api.nvim__redraw({ win = win, valid = false })
  end
end

-- ── Animation ───────────────────────────────────────────────────────────────
--
-- Each view keeps the dim amount currently on screen: `cur[row]` for rows that differ from the
-- rest, `far` for everything else. A frame timer eases them toward their targets exponentially
-- (like a light settling), so retargeting mid-fade just bends the curve, never jumps.

local anim = assert(vim.uv.new_timer())
local animating, last_frame = false, 0

local function target(view, row)
  return view.closing and 0 or M.config.dim[(view.lines[row] or FAR) + 1]
end

local function approach(a, t, k)
  local n = a + (t - a) * k
  return math.abs(t - n) < 0.004 and t or n
end

local function frame()
  local now = vim.uv.now()
  local k = M.config.fade <= 0 and 1 or 1 - math.exp(-(now - last_frame) / M.config.fade)
  last_frame = now
  local busy = false
  for win, view in pairs(views) do
    if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= view.buf then
      views[win] = nil
    else
      local far = view.closing and 0 or M.config.dim[FAR + 1]
      local moved = view.far ~= far
      view.far = approach(view.far, far, k)
      for row, a in pairs(view.cur) do
        local t = target(view, row)
        if a ~= t then
          view.cur[row], moved = approach(a, t, k), true
        end
        if t == far and view.cur[row] == view.far then
          view.cur[row] = nil
        end
      end
      if view.closing and not moved then
        views[win] = nil
      end
      if moved or not views[win] then
        redraw(win)
      end
      busy = busy or moved
    end
  end
  if not busy then
    anim:stop()
    animating = false
  end
end

local function animate()
  if animating then
    return
  end
  animating, last_frame = true, vim.uv.now()
  anim:start(0, 16, vim.schedule_wrap(frame))
end

--- Show `lines` in `win`, fading from whatever is on screen now.
local function show(win, view, lines)
  local old = views[win]
  if old and old.buf == view.buf then
    view.cur, view.far = old.cur, old.far
  else
    view.cur, view.far = {}, 0 -- fresh: fade in from fully lit
  end
  for row in pairs(lines) do
    view.cur[row] = view.cur[row] or view.far
  end
  view.lines = lines
  views[win] = view
  if lensing then
    lens.apply(win, view.buf, lines)
  end
  map_keys(view.buf)
  animate()
end

--- Fade `win` back to fully lit, then forget it.
local function clear(win)
  local view = views[win]
  if view and not view.closing then
    view.closing = true
    animate()
  end
  lens.restore(win)
end

local function update(win, force)
  if not enabled or not api.nvim_win_is_valid(win) then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  local ix = index.ensure(buf)
  if not ix then
    return clear(win)
  end
  if not ix.list then
    return -- symbols still on their way; ocular.index calls back
  end
  local old = views[win]
  local row = api.nvim_win_get_cursor(win)[1] - 1
  local live = old and not old.closing and old.buf == buf
  if lensing and live and not force and old.lines[row] == nil and old.focus_row then
    -- Lens: wandering through unrelated code (peeking) keeps the focus; <CR> or an edit moves it.
    row = old.focus_row
  end
  local anchor = S.pick_anchor(ix.list, row)
  if not anchor then
    -- Between symbols: keep the last view while it still describes this buffer.
    if old and old.buf == buf and old.tick == ix.tick and not old.closing then
      return
    end
    return clear(win)
  end
  local key = table.concat({ buf, ix.tick, anchor.sr, anchor.er, anchor.name }, ":")
  local btick = api.nvim_buf_get_changedtick(buf)
  if live and not force and old.key == key and old.gen == ix.gen and old.btick == btick then
    old.focus_row = anchor.sel_row -- same anchor, same answers: the layers can't have changed
    return
  end
  local ranges, wanted = relate(ix, anchor)
  index.prioritize(ix, wanted) -- idempotent; covers relations that appeared since the last update
  local lines = M.layer_lines(ranges)
  if live and vim.deep_equal(old.lines, lines) then
    old.tick, old.key, old.focus_row, old.gen, old.btick = ix.tick, key, anchor.sel_row, ix.gen, btick
    return
  end
  show(win, { buf = buf, tick = ix.tick, key = key, focus_row = anchor.sel_row, gen = ix.gen, btick = btick }, lines)
end

local function schedule()
  local win = api.nvim_get_current_win()
  timer:stop()
  timer:start(
    M.config.debounce,
    0,
    vim.schedule_wrap(function()
      update(win)
    end)
  )
end

-- Index answers arrive one by one: fold them in at most every 30 ms per buffer.
local pending = {}
index.on_change = function(buf)
  if not enabled or pending[buf] then
    return
  end
  pending[buf] = true
  vim.defer_fn(function()
    pending[buf] = nil
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      update(win)
    end
  end, 30)
end

-- ── Drawing ─────────────────────────────────────────────────────────────────

local SKIP = { spell = true, nospell = true, conceal = true }

--- The foreground Neovim actually renders in rows [top, bot], so fades keep every token's hue:
--- row -> non-overlapping { sc, ec, fg } runs. Paints tree-sitter captures (with their pattern
--- priorities, injections above their parents) and every persistent extmark highlight (semantic
--- tokens, LSP document highlights, plugins) in priority order, like the renderer does.
local function colours(buf, top, bot)
  local items, n = {}, 0
  local function push(prio, sub, sr, sc, er, ec, fg)
    n = n + 1
    items[n] = { prio, sub, n, sr, sc, er, ec, fg }
  end

  local hl = vim.treesitter.highlighter.active[buf]
  if hl then
    local tree_no = 0
    hl.tree:for_each_tree(function(tstree, ltree)
      tree_no = tree_no + 1
      local lang = ltree:lang()
      local ok, query = pcall(vim.treesitter.query.get, lang, "highlights")
      if not ok or not query then
        return
      end
      for id, node, metadata in query:iter_captures(tstree:root(), buf, top, bot + 1) do
        local name = query.captures[id]
        local fg = name:sub(1, 1) ~= "_" and not SKIP[name] and capture_fg(name, lang)
        if fg then
          local prio = tonumber(metadata.priority or (metadata[id] and metadata[id].priority))
            or vim.hl.priorities.treesitter
          local sr, sc, er, ec = node:range()
          push(prio, tree_no, sr, sc, er, ec, fg)
        end
      end
    end)
  end

  local marks = api.nvim_buf_get_extmarks(
    buf,
    -1,
    { top, 0 },
    { bot, -1 },
    { details = true, overlap = true, type = "highlight" }
  )
  for _, m in ipairs(marks) do
    local d = m[4]
    local group = type(d.hl_group) == "table" and d.hl_group[#d.hl_group] or d.hl_group
    local fg = group and hl_fg(group)
    if fg and d.ns_id ~= ns then
      push(d.priority or 4096, 0, m[2], m[3], d.end_row or m[2], d.end_col or m[3], fg)
    end
  end

  table.sort(items, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    if a[2] ~= b[2] then
      return a[2] < b[2]
    end
    return a[3] < b[3]
  end)

  -- Paint byte cells per row, last writer wins, then collapse into runs.
  local cells = {}
  for _, it in ipairs(items) do
    local sr, sc, er, ec, fg = it[4], it[5], it[6], it[7], it[8]
    for row = math.max(sr, top), math.min(er, bot) do
      local s = row == sr and sc or 0
      local e = row == er and ec or #S.line(buf, row)
      if e > s then
        local c = cells[row] or {}
        cells[row] = c
        for col = s, e - 1 do
          c[col] = fg
        end
      end
    end
  end
  local rows = {}
  for row, c in pairs(cells) do
    local runs, len = {}, #S.line(buf, row)
    local col = 0
    while col < len do
      local fg = c[col]
      local s = col
      while col < len and c[col] == fg do
        col = col + 1
      end
      if fg then
        runs[#runs + 1] = { s, col, fg }
      end
    end
    rows[row] = runs
  end
  return rows
end

local function on_win(_, win, buf, top, bot)
  local view = views[win]
  if not view or view.buf ~= buf then
    frames[win] = nil
    return false
  end
  -- Animation frames redraw an unchanged buffer: reuse its colours. Any other redraw recomputes,
  -- since semantic tokens and other highlights can change without the text changing.
  local key = table.concat({ buf, api.nvim_buf_get_changedtick(buf), top, bot, lens.version(win) }, ":")
  local f = frames[win]
  if not (animating and f and f.key == key) then
    -- Only rows on screen: under the lens, [top, bot] spans whole folded gaps.
    local rows = {}
    for _, seg in ipairs(lens.visible(win, top, bot)) do
      for row, runs in pairs(colours(buf, seg[1], seg[2])) do
        rows[row] = runs
      end
    end
    f = { key = key, rows = rows }
    frames[win] = f
  end
  f.view = view
end

local function on_line(_, win, buf, row)
  local f = frames[win]
  local amount = f and (f.view.cur[row] or f.view.far)
  if not amount or amount < 0.005 then
    return
  end
  local len = #S.line(buf, row)
  local p = M.config.priority
  api.nvim_buf_set_extmark(buf, ns, row, 0, {
    end_col = len,
    hl_group = M.dim_group(hl_fg("Normal") or 0xd0d0d0, amount),
    ephemeral = true,
    priority = p,
  })
  for _, cap in ipairs(f.rows[row] or {}) do
    local sc, ec = math.min(cap[1], len), cap[2] < 0 and len or math.min(cap[2], len)
    if ec > sc then
      api.nvim_buf_set_extmark(buf, ns, row, sc, {
        end_col = ec,
        hl_group = M.dim_group(cap[3], amount),
        ephemeral = true,
        priority = p + 1,
      })
    end
  end
end

-- ── Public ──────────────────────────────────────────────────────────────────

--- Row -> layer of `win`'s current view (nil when nothing is dimmed). For tests and statuslines.
function M.layers(win)
  local view = views[win or api.nvim_get_current_win()]
  return view and not view.closing and view.lines or nil
end

--- Row -> dim amount on screen right now (animation state), plus the default for other rows.
function M.amounts(win)
  local view = views[win or api.nvim_get_current_win()]
  if view then
    return view.cur, view.far
  end
end

function M.is_enabled()
  return enabled
end

-- ── Status ─────────────────────────────────────────────────────────────────────

local SPIN = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local EYE, EYE_OFF = "󰈈", "󰈉"

--- What the current buffer's index is doing: "none" (no symbol provider), "symbols" (waiting for
--- the first symbol list), "building" (first pass, with progress 0..1), "live" (re-checking after
--- edits), or "ready".
function M.state(buf)
  local s = index.stats(buf or api.nvim_get_current_buf())
  if not s then
    return "none"
  elseif not s.ready then
    return "symbols"
  elseif s.known < s.occurrences then
    return "building", s.known / s.occurrences
  elseif s.stale > 0 or s.inflight > 0 or s.symbols_stale then
    return "live"
  end
  return "ready"
end

--- Statusline text: a spinner while the index works, the eye once everything is current. Empty
--- while ocular is off.
function M.status()
  if not enabled then
    return ""
  end
  local state, progress = M.state()
  local mark = lensing and EYE .. " lens" or EYE
  local spin = SPIN[math.floor(vim.uv.now() / 80) % #SPIN + 1]
  if state == "none" then
    return EYE_OFF
  elseif state == "symbols" then
    return spin .. " symbols"
  elseif state == "building" then
    return ("%s %d%%"):format(spin, math.floor(progress * 100))
  elseif state == "live" then
    return spin .. " " .. mark
  end
  return mark
end

-- While the index works, redraw the statusline often enough to spin; stop once it settles.
local status_timer = assert(vim.uv.new_timer())
local status_running = false

local function redraw_status()
  local ok, lualine = pcall(require, "lualine")
  if ok and lualine.refresh then
    pcall(lualine.refresh, { place = { "statusline" } })
  else
    vim.cmd("redrawstatus")
  end
end

local function status_tick()
  local state = enabled and M.state() or "ready"
  redraw_status()
  if state == "ready" or state == "none" then
    status_timer:stop()
    status_running = false
  end
end

local function kick_status()
  if enabled and not status_running then
    status_running = true
    status_timer:start(0, 80, vim.schedule_wrap(status_tick))
  end
end
index.on_busy = kick_status

function M.set_enabled(value)
  enabled = value and true or false
  timer:stop()
  if enabled then
    update(api.nvim_get_current_win())
    kick_status()
  else
    lensing = false
    for win in pairs(views) do
      clear(win)
    end
    lens.restore_all()
    unmap_keys()
    redraw_status()
  end
end

function M.is_lens()
  return lensing
end

--- Lens mode: ocular plus folding away unrelated code. Turning it on turns ocular on.
function M.set_lens(value)
  lensing = value and true or false
  vim.schedule(redraw_status)
  if lensing then
    if not enabled then
      return M.set_enabled(true) -- show() folds once the first view exists
    end
    for win, view in pairs(views) do
      if not view.closing then
        lens.apply(win, view.buf, view.lines)
        map_keys(view.buf)
      end
    end
    update(api.nvim_get_current_win())
  else
    lens.restore_all()
    unmap_keys(true)
  end
end

--- Recompute the current window now (skips the debounce).
function M.refresh()
  update(api.nvim_get_current_win())
end

--- Focus the code under the cursor, even inside a peeked gap of the lens.
function M.focus()
  local win = api.nvim_get_current_win()
  lens.unpeek(win)
  update(win, true)
end

--- Lens: open the folded gap under the cursor in place, close it once the cursor leaves.
local function follow_cursor()
  local win = api.nvim_get_current_win()
  if not lensing or not lens.is_lensed(win) then
    return
  end
  local row = api.nvim_win_get_cursor(win)[1] - 1
  if lens.peeking(win, row) then
    return
  end
  if lens.in_gap(win, row) then
    lens.peek(win, row)
  else
    lens.unpeek(win)
  end
end

--- Jump to the next (1) or previous (-1) folded gap; landing on it peeks it open.
function M.jump_gap(dir)
  local win = api.nvim_get_current_win()
  local row = lens.next_gap(win, api.nvim_win_get_cursor(win)[1] - 1, dir)
  if row then
    api.nvim_win_set_cursor(win, { row + 1, 0 })
    follow_cursor()
  end
end

--- First row of the next (dir = 1) or previous (dir = -1) related block from `row`: a run of
--- related rows (any layer but unrelated), skipping the block the cursor is in. Nil when none.
--- Exposed for tests.
function M.next_related(lines, row, dir, line_count)
  local r = row
  while lines[r] ~= nil do -- out of the current block
    r = r + dir
  end
  while r >= 0 and r < line_count and lines[r] == nil do -- over the unrelated code
    r = r + dir
  end
  if r < 0 or r >= line_count then
    return nil
  end
  while dir < 0 and lines[r - 1] ~= nil do -- back to the block's first row
    r = r - 1
  end
  return r
end

--- Jump `count` related blocks forward (1) or back (-1), skipping unrelated (dimmed or folded)
--- code. Lands on the block's first non-blank and leaves a jumplist entry.
function M.jump_related(dir, count)
  local win = api.nvim_get_current_win()
  local view = views[win]
  if not view or view.closing or view.buf ~= api.nvim_win_get_buf(win) then
    return
  end
  local n = api.nvim_buf_line_count(view.buf)
  local row = api.nvim_win_get_cursor(win)[1] - 1
  local target
  for _ = 1, count or 1 do
    local r = M.next_related(view.lines, target or row, dir, n)
    if not r then
      break
    end
    target = r
  end
  if target then
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(win, { target + 1, 0 })
    vim.cmd("normal! ^")
    follow_cursor()
  end
end

-- Buffer-local keys while ocular shows a buffer: ]r / [r hop between related blocks. Under the
-- lens also: <CR> focuses peeked code (plain <CR> elsewhere), ]u / [u hop between folded gaps.
local mapped = {} ---@type table<integer, true>
local lens_mapped = {} ---@type table<integer, true>
map_keys = function(buf)
  if not mapped[buf] then
    mapped[buf] = true
    vim.keymap.set("n", "]r", function()
      M.jump_related(1, vim.v.count1)
    end, { buffer = buf, desc = "Ocular: next related block" })
    vim.keymap.set("n", "[r", function()
      M.jump_related(-1, vim.v.count1)
    end, { buffer = buf, desc = "Ocular: previous related block" })
  end
  if not lensing or lens_mapped[buf] then
    return
  end
  lens_mapped[buf] = true
  vim.keymap.set("n", "<CR>", function()
    local win = api.nvim_get_current_win()
    if lensing and lens.peeking(win, api.nvim_win_get_cursor(win)[1] - 1) then
      vim.schedule(M.focus)
      return ""
    end
    return "<CR>"
  end, { buffer = buf, expr = true, desc = "Ocular: focus peeked code" })
  vim.keymap.set("n", "]u", function()
    M.jump_gap(1)
  end, { buffer = buf, desc = "Ocular: next unrelated gap" })
  vim.keymap.set("n", "[u", function()
    M.jump_gap(-1)
  end, { buffer = buf, desc = "Ocular: previous unrelated gap" })
end

--- Remove the lens keys, and with `lens_only` false the ]r / [r keys too.
unmap_keys = function(lens_only)
  local function del(set, lhs_list)
    for buf in pairs(set) do
      if api.nvim_buf_is_valid(buf) then
        for _, lhs in ipairs(lhs_list) do
          pcall(vim.keymap.del, "n", lhs, { buffer = buf })
        end
      end
    end
  end
  del(lens_mapped, { "<CR>", "]u", "[u" })
  lens_mapped = {}
  if not lens_only then
    del(mapped, { "]r", "[r" })
    mapped = {}
  end
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  M.config.dim = (opts and opts.dim) or M.linear(M.config.strength)
  index.config = vim.tbl_deep_extend("force", index.config, M.config.index)
  lens.config = vim.tbl_deep_extend("force", lens.config, M.config.lens)
  api.nvim_set_decoration_provider(ns, { on_win = on_win, on_line = on_line })
  vim.on_key(index.touch, ns)
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "BufEnter", "WinEnter", "TextChanged", "InsertLeave" }, {
    group = augroup,
    callback = function(ev)
      if enabled then
        if ev.event == "CursorMoved" then
          follow_cursor() -- peek at once; the focus update is debounced
        end
        schedule()
      end
    end,
  })
  -- Editing peeked code focuses it.
  api.nvim_create_autocmd({ "InsertEnter", "TextChanged" }, {
    group = augroup,
    callback = function()
      local win = api.nvim_get_current_win()
      if lensing and lens.peeking(win, api.nvim_win_get_cursor(win)[1] - 1) then
        M.focus()
      end
    end,
  })
  api.nvim_create_autocmd({ "LspAttach", "BufEnter" }, {
    group = augroup,
    callback = function(ev)
      if (enabled or M.config.prebuild) and api.nvim_buf_is_valid(ev.buf) and vim.bo[ev.buf].buftype == "" then
        index.ensure(ev.buf)
      end
      if enabled then
        schedule()
      end
    end,
  })
  api.nvim_create_autocmd("ColorScheme", {
    group = augroup,
    callback = function()
      made, fg_cache = {}, {}
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    callback = function(ev)
      local win = tonumber(ev.match)
      views[win], frames[win] = nil, nil
      lens.forget(win)
    end,
  })
  -- A lensed window that switches buffers gets its own folds back before anything else.
  api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    callback = function()
      local win = api.nvim_get_current_win()
      if lens.is_lensed(win) and lens.buf(win) ~= api.nvim_win_get_buf(win) then
        lens.restore(win)
      end
    end,
  })
  api.nvim_create_user_command("Ocular", function(cmd)
    if cmd.args == "lens" then
      return M.set_lens(not lensing)
    end
    M.set_enabled(cmd.args == "on" or (cmd.args ~= "off" and not enabled))
  end, {
    nargs = "?",
    complete = function()
      return { "on", "off", "toggle", "lens" }
    end,
    desc = "Ocular mode: dim code unrelated to the cursor's scope",
  })
end

return M
