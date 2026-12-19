-- termcursors: Neovim's native multicursors (:h mcursor) drawn as real kitty cursors, directly in
-- kitty and inside tmux, hidden under floating windows (completion menu, docs, pickers).
--
-- Neovim's TUI can draw them itself (kitty's multiple cursors protocol,
-- https://sw.kovidgoyal.net/kitty/multiple-cursors-protocol/), but it ignores floats, so cursors
-- below the line you type on show through the completion menu, and it cannot work through tmux. So
-- this module switches the TUI to its fallback (MCursor highlights, which we blank) and draws them:
--
--   * after every redraw, reads the cursors (extmarks in "nvim.multicursor", or the Visual
--     selection-end cursors) of every window, maps them to screen cells and drops cells covered by
--     a float or the popup menu;
--   * sends `CSI > 29;2:y:x q` (shape 29 = follow the main cursor's shape) with the colours of the
--     current phase's highlight group (lua/mcursor: MCursorPlace or MCursorEdit);
--   * in tmux: wraps the codes in passthrough, shifts them by the pane's position, and clears them
--     when the pane is hidden. tmux never clears extra cursors itself and drops passthrough from
--     panes in copy-mode, so then the clear goes straight to the client's tty. tmux hooks
--     (~/.tmux.conf) send SIGUSR1 to every Neovim registered in the pane option @termcursors_pid
--     when panes are covered, moved or revealed; focus and resize events do the same.
--
-- It also owns the MCursor highlight: blank while we draw, else a link to the phase's group, so
-- terminals without the protocol get coloured blocks from the TUI.
local M = {}
local api = vim.api

M.ns = api.nvim_create_namespace("nvim.multicursor")
-- Selection-end cursors, shown instead of the cursors during a Visual selection.
M.visual_ns = api.nvim_create_namespace("nvim.multicursor.cursor")
M.group = "MCursor"
M.min_kitty = { 0, 43 }
M.clear_all = "\27[>0;4 q"
M.tmux_format = table.concat({
  "#{pane_top}",
  "#{pane_left}",
  "#{status}",
  "#{status-position}",
  "#{window_active}",
  "#{session_attached}",
  "#{pane_in_mode}",
  "#{window_zoomed_flag}",
  "#{pane_active}",
  "#{client_termtype}",
  "#{client_tty}",
  "#{client_width}x#{client_height}",
}, "\t")

local state = {
  active = false, -- we draw the cursors (the terminal supports the protocol)
  tmux = nil, -- parsed pane state, nil outside tmux
  sent = {}, -- cells currently set in the terminal
  last_seq = nil, -- direct: last sequence sent
  pending = false,
  send = nil, -- injectable writer for tests: send(seq, tty_or_nil)
  group = function() -- highlight group with the cursors' colours
    return "MCursor"
  end,
}
M._state = state

-- ── Pure helpers ────────────────────────────────────────────────────────────

local function rgb(color)
  return ("%d:%d:%d"):format(math.floor(color / 65536) % 256, math.floor(color / 256) % 256, color % 256)
end

--- Escape codes that clear `old` cells and set cursors on `new` ones, coloured `colors`
--- ({ fg = text under the cursor, bg = cursor }). Cells are { row, col, width }, 1-based.
function M.encode(old, new, colors)
  local function coords(cells)
    local parts = {}
    for _, c in ipairs(cells) do
      if c[3] > 1 then
        parts[#parts + 1] = ("4:%d:%d:%d:%d"):format(c[1], c[2], c[1], c[2] + c[3] - 1)
      else
        parts[#parts + 1] = ("2:%d:%d"):format(c[1], c[2])
      end
    end
    return table.concat(parts, ";")
  end
  local keep = {}
  for _, c in ipairs(new) do
    keep[c[1] .. ":" .. c[2]] = true
  end
  local stale = {}
  for _, c in ipairs(old) do
    if not keep[c[1] .. ":" .. c[2]] then
      stale[#stale + 1] = c
    end
  end
  local out = {}
  if #stale > 0 then
    out[#out + 1] = "\27[>0;" .. coords(stale) .. " q"
  end
  if #new > 0 then
    colors = colors or {}
    out[#out + 1] = colors.fg and ("\27[>30;2:" .. rgb(colors.fg) .. " q") or "\27[>30;0 q"
    out[#out + 1] = colors.bg and ("\27[>40;2:" .. rgb(colors.bg) .. " q") or "\27[>40;0 q"
    -- Batches stay under kitty's 256 CSI parameters (a rectangle takes 5).
    for i = 1, #new, 50 do
      out[#out + 1] = "\27[>29;" .. coords(vim.list_slice(new, i, i + 49)) .. " q"
    end
  end
  return table.concat(out)
end

--- Wrap escape codes for tmux passthrough.
function M.tmux_wrap(seq)
  return "\27Ptmux;" .. seq:gsub("\27", "\27\27") .. "\27\\"
end

--- Parse `tmux display -p M.tmux_format` output.
function M.parse_tmux(line)
  local f = vim.split(vim.trim(line or ""), "\t", { plain = true })
  if #f < 9 then
    return nil
  end
  local status_lines = f[3] == "off" and 0 or (tonumber(f[3]) or 1)
  local top = tonumber(f[1]) or 0
  if f[4] == "top" then
    top = top + status_lines
  end
  return {
    row = top,
    col = tonumber(f[2]) or 0,
    visible = f[5] == "1" and (tonumber(f[6]) or 0) > 0 and f[7] == "0" and (f[8] == "0" or f[9] == "1"),
    in_mode = f[7] ~= "0",
    termtype = f[10] or "",
    client_tty = f[11] or "",
    client_size = f[12] or "",
  }
end

--- Did the pane move or the client terminal resize between two tmux states?
function M.moved(prev, cur)
  return prev ~= nil
    and cur ~= nil
    and (prev.row ~= cur.row or prev.col ~= cur.col or (prev.client_size or "") ~= (cur.client_size or ""))
end

--- Does a kitty XTVERSION string ("kitty(0.51.1)") support the protocol?
function M.kitty_supports(termtype)
  local major, minor = (termtype or ""):match("^kitty%((%d+)%.(%d+)")
  if not major then
    return false
  end
  major, minor = tonumber(major), tonumber(minor)
  return major > M.min_kitty[1] or (major == M.min_kitty[1] and minor >= M.min_kitty[2])
end

--- Does a reply to `CSI > q` list shape 29 (follow the main cursor) and cursor colours?
function M.reply_supports(seq)
  local list = (seq or ""):match("^\27%[>([%d;]*) q$")
  if not list then
    return nil
  end
  local has = {}
  for n in list:gmatch("%d+") do
    has[n] = true
  end
  return has["29"] == true and has["40"] == true
end

-- ── Collecting cursor cells ─────────────────────────────────────────────────

--- Predicate: is screen cell (row, col) covered by a float above `win`, or the popup menu?
local function covered_by(win)
  local rects = {}
  local zindex = api.nvim_win_get_config(win).zindex or 0
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    local cfg = api.nvim_win_get_config(w)
    if w ~= win and cfg.relative ~= "" and not cfg.hide and (cfg.zindex or 50) > zindex then
      local pos = api.nvim_win_get_position(w)
      local border = (cfg.border and cfg.border ~= "none" and #cfg.border > 0) and 1 or 0
      rects[#rects + 1] = {
        pos[1] + 1 - border,
        pos[2] + 1 - border,
        pos[1] + api.nvim_win_get_height(w) + border,
        pos[2] + api.nvim_win_get_width(w) + border,
      }
    end
  end
  local pum = vim.fn.pum_getpos()
  if pum and pum.row then
    rects[#rects + 1] = { pum.row + 1, pum.col + 1, pum.row + pum.height, pum.col + pum.width + (pum.scrollbar and 1 or 0) }
  end
  return function(row, col)
    for _, r in ipairs(rects) do
      if row >= r[1] and row <= r[3] and col >= r[2] and col <= r[4] then
        return true
      end
    end
    return false
  end
end

--- Screen cell { row, col, width } of buffer position (0-based row, byte col) in `win`, or nil.
--- Positions past the end of the line (Insert-mode append) sit one cell after the last character.
function M.screen_cell(win, row, col)
  local line = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), row, row + 1, false)[1]
  if not line then
    return nil -- stale mark (undo)
  end
  if col < #line then
    local pos = vim.fn.screenpos(win, row + 1, col + 1)
    if pos.row == 0 then
      return nil
    end
    return { pos.row, pos.col, math.max(1, pos.endcol - pos.col + 1) }
  end
  local info = vim.fn.getwininfo(win)[1]
  if #line == 0 then
    local pos = vim.fn.screenpos(win, row + 1, 1)
    if pos.row == 0 then
      return nil
    end
    return { pos.row, info.wincol + info.textoff, 1 }
  end
  local last = vim.fn.screenpos(win, row + 1, #line)
  if last.row == 0 or last.endcol + 1 > info.wincol + info.width - 1 then
    return nil
  end
  return { last.row, last.endcol + 1, 1 }
end

--- Multicursor cells of `win` in Neovim grid coordinates (1-based), minus covered ones.
function M.collect(win)
  win = win or api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local ns = #api.nvim_buf_get_extmarks(buf, M.visual_ns, 0, -1, { limit = 1 }) > 0 and M.visual_ns or M.ns
  local top, bot = vim.fn.line("w0", win), vim.fn.line("w$", win)
  local marks = api.nvim_buf_get_extmarks(buf, ns, { top - 1, 0 }, { bot - 1, -1 }, {})
  if #marks == 0 then
    return {}
  end
  local hidden = covered_by(win)
  local cells = {}
  for _, m in ipairs(marks) do
    local cell = M.screen_cell(win, m[2], m[3])
    if cell and not hidden(cell[1], cell[2]) then
      cells[#cells + 1] = cell
    end
  end
  return cells
end

--- Cells of every window in the tab page, deduplicated and sorted.
function M.collect_all()
  local cells, seen = {}, {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    for _, cell in ipairs(M.collect(win)) do
      local key = cell[1] .. ":" .. cell[2]
      if not seen[key] then
        seen[key] = true
        cells[#cells + 1] = cell
      end
    end
  end
  table.sort(cells, function(a, b)
    return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2])
  end)
  return cells
end

-- ── Highlights ──────────────────────────────────────────────────────────────

local function apply_highlight()
  if state.active then
    -- We draw the cursors; keep the TUI's fallback from painting blocks too.
    api.nvim_set_hl(0, M.group, {})
  elseif state.group() ~= M.group then
    api.nvim_set_hl(0, M.group, { link = state.group() })
  end
end

--- The colours for the escape codes: { fg = text under the cursor, bg = cursor }.
function M.colors()
  local hl = api.nvim_get_hl(0, { name = state.group(), link = false })
  return { fg = hl.fg, bg = hl.bg }
end

-- ── Sending ─────────────────────────────────────────────────────────────────

local function write_tty(path, seq)
  local fd = vim.uv.fs_open(path, "w", 0)
  if fd then
    vim.uv.fs_write(fd, seq)
    vim.uv.fs_close(fd)
  end
end

local function write(seq)
  if seq == "" then
    return
  end
  -- tmux drops passthrough from a pane in a mode (copy-mode, choose-tree...): write the codes
  -- (only ever clears, such a pane is not visible) straight to the client's tty instead.
  local tty = state.tmux and state.tmux.in_mode and state.tmux.client_tty ~= "" and state.tmux.client_tty or nil
  if state.tmux and not tty then
    seq = M.tmux_wrap(seq)
  end
  if state.send then
    state.send(seq, tty)
  elseif tty then
    pcall(write_tty, tty, seq)
  else
    pcall(api.nvim_ui_send, seq)
  end
end

local function same(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i][1] ~= b[i][1] or a[i][2] ~= b[i][2] or a[i][3] ~= b[i][3] then
      return false
    end
  end
  return true
end

--- Send the current cursor cells, or clear ours when they should not be shown.
--- `force` resends unchanged cells, for when the terminal may have dropped them.
function M.update(force)
  state.pending = false
  local cells = {}
  if state.active and (not state.tmux or state.tmux.visible) then
    cells = M.collect_all()
    if state.tmux then
      for _, c in ipairs(cells) do
        c[1], c[2] = c[1] + state.tmux.row, c[2] + state.tmux.col
      end
    end
  end
  if not state.tmux then
    -- Direct: Neovim owns the whole screen, so redraw everything from a clean slate (also covers
    -- kitty dropping the cursors on a full clear or moving them on resize).
    local seq = (#cells > 0 or #state.sent > 0) and (M.clear_all .. M.encode({}, cells, M.colors())) or ""
    if seq ~= "" and (force or seq ~= state.last_seq) then
      write(seq)
      state.last_seq = seq
    end
  elseif force or not same(cells, state.sent) then
    -- tmux: only touch our own cells, other panes may have cursors too.
    write(M.encode(state.sent, cells, M.colors()))
  end
  state.sent = cells
end

function M.clear()
  if state.tmux then
    write(M.encode(state.sent, {}))
  elseif #state.sent > 0 then
    write(M.clear_all)
  end
  state.sent, state.last_seq = {}, nil
end

local function schedule_update()
  if state.pending then
    return
  end
  state.pending = true
  vim.schedule(function()
    M.update(true)
  end)
end

local function set_active(active)
  if state.active == active then
    return
  end
  if not active then
    M.clear()
  end
  state.active = active
  apply_highlight()
  schedule_update()
end

--- Re-apply MCursor after the phase changed (lua/mcursor), and resend the colours.
function M.refresh_highlight()
  apply_highlight()
  if state.active then
    schedule_update()
  end
end

-- ── tmux ────────────────────────────────────────────────────────────────────

local function tmux(args, on_done)
  local ok = pcall(vim.system, vim.list_extend({ "tmux" }, args), { text = true }, function(res)
    if on_done then
      vim.schedule(function()
        on_done(res.code == 0 and res.stdout or nil)
      end)
    end
  end)
  if not ok and on_done then
    on_done(nil)
  end
end

--- tmux: re-read the pane's position and visibility, then resend. A second resend follows
--- shortly: another (now hidden) Neovim may clear overlapping cells just after we draw.
function M.refresh()
  if not state.tmux then
    return M.update(true)
  end
  if not vim.env.TMUX_PANE then
    return
  end
  tmux({ "display-message", "-p", "-t", vim.env.TMUX_PANE, M.tmux_format }, function(out)
    local parsed = M.parse_tmux(out)
    if not parsed then
      return
    end
    local prev = state.tmux
    state.tmux = parsed
    if M.moved(prev, parsed) and #state.sent > 0 then
      -- kitty moves extra cursors when it reflows on resize, so clearing our old cells could miss
      -- them: clear the whole screen's extra cursors (other Neovims redraw theirs on the same signal).
      write(M.clear_all)
      state.sent = {}
    end
    local active = M.forced
    if active == nil then
      active = M.kitty_supports(parsed.termtype)
    end
    if state.active ~= active then
      set_active(active)
    else
      M.update(true)
    end
    vim.defer_fn(function()
      M.update(true)
    end, 120)
  end)
end

-- ── Taking over from the TUI ────────────────────────────────────────────────

--- Turn off the TUI's own kitty cursors (they ignore floats) and learn from its detection whether
--- the terminal supports the protocol. Uses Neovim's internal multicursor module; if that changes,
--- we leave the TUI's drawing alone (cursors then show through floats, nothing worse).
local function take_over_tui(on_support)
  local ok, core = pcall(require, "vim._core.mcursor")
  if not ok or type(core) ~= "table" or type(core.tty_cursors) ~= "function" then
    return false
  end
  if not core._termcursors then
    local native = core.tty_cursors
    pcall(native, false)
    core.tty_cursors = function(enable)
      on_support(enable)
    end
    core._termcursors = native
  end
  return true
end

-- ── Setup ───────────────────────────────────────────────────────────────────

--- opts.group: function returning the highlight group with the cursors' colours;
--- opts.force: true/false overrides terminal detection (tests); opts.send: writer (tests).
function M.setup(opts)
  opts = opts or {}
  state.group = opts.group or state.group
  state.send = opts.send
  M.forced = opts.force
  local group = api.nvim_create_augroup("termcursors", { clear = true })
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = apply_highlight })

  local function supported(enable)
    if M.forced ~= nil then
      enable = M.forced
    end
    set_active(enable == true)
  end
  if not vim.env.TMUX and not take_over_tui(supported) then
    apply_highlight()
    return -- the TUI keeps drawing (or highlights cells on other terminals)
  end

  api.nvim_set_decoration_provider(api.nvim_create_namespace("termcursors"), {
    on_end = function()
      if state.active or #state.sent > 0 then
        schedule_update()
      end
    end,
  })
  api.nvim_create_autocmd({ "VimLeavePre", "VimSuspend" }, { group = group, callback = M.clear })
  api.nvim_create_autocmd({ "VimResume", "VimResized", "FocusGained", "FocusLost" }, {
    group = group,
    callback = M.refresh,
  })

  if vim.env.TMUX then
    state.tmux = state.tmux or { row = 0, col = 0, visible = false, in_mode = false, termtype = "", client_tty = "" }
    api.nvim_create_autocmd("Signal", { group = group, pattern = "SIGUSR1", callback = M.refresh })
    if vim.env.TMUX_PANE and not opts.send then
      tmux({ "set-option", "-p", "-t", vim.env.TMUX_PANE, "@termcursors_pid", tostring(vim.fn.getpid()) })
      api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
          vim.fn.system({ "tmux", "set-option", "-pu", "-t", vim.env.TMUX_PANE, "@termcursors_pid" })
        end,
      })
    end
  elseif M.forced == nil and not opts.send then
    -- Direct: the TUI may have answered its query before we took over, so ask again. A query sent
    -- while the TUI is still starting can be lost: repeat a few times until answered.
    local answered = false
    api.nvim_create_autocmd("TermResponse", {
      group = group,
      callback = function(ev)
        local reply = M.reply_supports(ev.data and ev.data.sequence)
        if reply ~= nil then
          answered = true
          supported(reply)
          return true
        end
      end,
    })
    local function ask(tries)
      if answered or tries == 0 then
        return
      end
      pcall(api.nvim_ui_send, "\27[> q")
      vim.defer_fn(function()
        ask(tries - 1)
      end, 500)
    end
    ask(4)
  end

  if M.forced ~= nil then
    set_active(M.forced)
  end
  apply_highlight()
  if state.tmux then
    M.refresh()
  end
end

function M.status()
  return { active = state.active, tmux = state.tmux, sent = vim.deepcopy(state.sent) }
end

return M
