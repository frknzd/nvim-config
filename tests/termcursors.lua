-- Run: nvim --headless '+luafile tests/termcursors.lua' '+qa!'
local tc = require("termcursors")
local c = require("groove.palette")
local api = vim.api

local sent, sent_tty = {}, {}
local function capture(seq, tty)
  sent[#sent + 1] = seq
  sent_tty[#sent] = tty
end

local function hex(color)
  return tonumber(color:sub(2), 16)
end

local function reset(lines)
  api.nvim_buf_clear_namespace(0, tc.ns, 0, -1)
  vim.cmd("silent! only | enew!")
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  -- A bare gutter, so screen columns are predictable.
  vim.wo.number, vim.wo.relativenumber, vim.wo.wrap = false, false, true
  vim.wo.signcolumn, vim.wo.foldcolumn, vim.wo.statuscolumn = "no", "0", ""
end

-- Native cursors (Q) at each {line, col} (0-based col), main cursor left at `main`.
local function drop(positions, main)
  for _, p in ipairs(positions) do
    api.nvim_win_set_cursor(0, p)
    api.nvim_feedkeys("Q", "tx", false)
  end
  api.nvim_win_set_cursor(0, main)
  vim.cmd("redraw")
end

local function show(list)
  return vim.inspect(list)
end

local ok, err = xpcall(function()
  -- ── Encoding ──────────────────────────────────────────────────────────────
  local colors = { fg = 0x282828, bg = 0xffffff }
  assert(tc.encode({}, {}) == "", "Nothing to do sends nothing")
  assert(
    tc.encode({}, { { 3, 5, 1 }, { 4, 6, 2 } }, colors)
      == "\27[>30;2:40:40:40 q\27[>40;2:255:255:255 q\27[>29;2:3:5;4:4:6:4:7 q",
    "MCursor colours, shape follows the main cursor, wide characters as rectangles"
  )
  assert(
    tc.encode({ { 3, 5, 1 }, { 9, 1, 1 } }, { { 3, 5, 1 } }, colors):sub(1, 12) == "\27[>0;2:9:1 q",
    "Cells that disappeared are cleared, kept cells are not"
  )
  assert(tc.encode({ { 3, 5, 1 } }, {}) == "\27[>0;2:3:5 q", "Clearing only touches our own cells")
  assert(tc.tmux_wrap("\27[>0;2:1:1 q") == "\27Ptmux;\27\27[>0;2:1:1 q\27\\", "tmux passthrough doubles ESC")

  -- ── tmux state and detection ──────────────────────────────────────────────
  assert(tc.kitty_supports("kitty(0.51.1)") and tc.kitty_supports("kitty(1.0.0)"))
  assert(not tc.kitty_supports("kitty(0.42.9)") and not tc.kitty_supports("ghostty 1.2"))
  local function tmux(fields)
    return tc.parse_tmux(table.concat(fields, "\t") .. "\n")
  end
  local t = tmux({ "5", "40", "on", "top", "1", "1", "0", "0", "1", "kitty(0.51.1)", "/dev/ttys004" })
  assert(t.row == 6 and t.col == 40 and t.visible and not t.in_mode and t.client_tty == "/dev/ttys004", show(t))
  assert(tmux({ "5", "40", "on", "bottom", "1", "1", "0", "0", "1", "" }).row == 5, "Bottom status adds nothing")
  assert(tmux({ "0", "0", "2", "top", "1", "1", "0", "0", "1", "" }).row == 2, "Two-line status")
  assert(tmux({ "0", "0", "off", "top", "1", "1", "0", "0", "1", "" }).row == 0, "No status")
  assert(not tmux({ "0", "0", "on", "top", "0", "1", "0", "0", "1", "" }).visible, "Inactive window")
  assert(not tmux({ "0", "0", "on", "top", "1", "0", "0", "0", "1", "" }).visible, "Detached session")
  local copy = tmux({ "0", "0", "on", "top", "1", "1", "1", "0", "1", "" })
  assert(not copy.visible and copy.in_mode, "Copy mode covers the pane")
  assert(not tmux({ "0", "0", "on", "top", "1", "1", "0", "1", "0", "" }).visible, "Zoomed away")
  assert(tmux({ "0", "0", "on", "top", "1", "1", "0", "1", "1", "" }).visible, "The zoomed pane itself")
  local a = tmux({ "0", "40", "on", "top", "1", "1", "0", "0", "1", "", "", "110x12" })
  assert(not tc.moved(a, a), "Same geometry")
  assert(tc.moved(a, tmux({ "0", "30", "on", "top", "1", "1", "0", "0", "1", "", "", "80x12" })), "Pane moved, client resized")
  assert(tc.moved(a, tmux({ "0", "40", "on", "top", "1", "1", "0", "0", "1", "", "", "130x12" })), "Client resized only")

  -- ── Screen cells ──────────────────────────────────────────────────────────
  reset({ "local a = 1", "", "漢字 ok", string.rep("a", 100) })
  local win = api.nvim_get_current_win()
  assert(show(tc.screen_cell(win, 0, 6)) == show({ 1, 7, 1 }), "Plain character")
  assert(show(tc.screen_cell(win, 0, 11)) == show({ 1, 12, 1 }), "Past the end: one cell after the line")
  assert(show(tc.screen_cell(win, 1, 0)) == show({ 2, 1, 1 }), "Empty line")
  assert(show(tc.screen_cell(win, 2, 3)) == show({ 3, 3, 2 }), "Wide character: two cells")
  assert(show(tc.screen_cell(win, 3, 90)) == show({ 5, 11, 1 }), "Wrapped onto the next screen row")

  -- ── Collecting native cursors ─────────────────────────────────────────────
  reset({ "local a = 1", "local bb = 2", "", "x" })
  drop({ { 1, 6 }, { 2, 0 }, { 3, 0 } }, { 4, 0 })
  local got = tc.collect()
  assert(show(got) == show({ { 1, 7, 1 }, { 2, 1, 1 }, { 3, 1, 1 } }), "Native cursors: " .. show(got))
  vim.wo.number, vim.wo.numberwidth = true, 4 -- 4-column number gutter shifts everything
  vim.cmd("redraw")
  got = tc.collect()
  assert(got[1][2] == 7 + 4 and got[3][2] == 1 + 4, "Gutter offset: " .. show(got))

  local many = {}
  for i = 1, 200 do
    many[i] = "line " .. i
  end
  reset(many)
  drop({ { 150, 0 } }, { 1, 0 })
  assert(#tc.collect() == 0, "Below the window: " .. show(tc.collect()))
  vim.cmd("normal! 150Gzt")
  vim.cmd("redraw")
  got = tc.collect()
  assert(#got == 1 and got[1][1] == 150 - vim.fn.line("w0") + 1, "Scrolled into view: " .. show(got))

  reset({ "abc", "abc", "abc" })
  drop({ { 1, 0 }, { 3, 0 } }, { 2, 2 })
  local float = api.nvim_open_win(api.nvim_create_buf(false, true), false, {
    relative = "editor", row = 0, col = 0, width = 2, height = 1, border = "none",
  })
  vim.cmd("redraw")
  got = tc.collect()
  assert(show(got) == show({ { 3, 1, 1 } }), "A float covers row 1: " .. show(got))
  api.nvim_win_close(float, true)

  -- ── Highlights: MCursor follows the phase group ───────────────────────────
  vim.cmd("colorscheme groove")
  local group = "MCursorPlace"
  local function phase_group()
    return group
  end
  tc.setup({ force = false, send = capture, group = phase_group })
  local function mcursor_bg()
    return api.nvim_get_hl(0, { name = "MCursor", link = false }).bg
  end
  assert(mcursor_bg() == hex(c.mc_waiting), "Placing: silver")
  group = "MCursorEdit"
  tc.refresh_highlight()
  assert(mcursor_bg() == hex(c.mc_active), "Editing: white")
  vim.cmd("colorscheme groove")
  assert(mcursor_bg() == hex(c.mc_active), "Kept across colorscheme reloads")

  -- ── Taking over from the TUI (direct kitty) ────────────────────────────────
  local core = require("vim._core.mcursor")
  assert(core._termcursors, "The TUI's kitty cursors are switched off and its detection hooked")
  tc.setup({ send = capture, group = phase_group })
  tc._state.tmux = nil
  core.tty_cursors(true) -- what the TUI's detection calls when kitty answers
  assert(tc.status().active, "The TUI's detection activates us")
  assert(vim.tbl_isempty(api.nvim_get_hl(0, { name = "MCursor" })), "...and the TUI's fallback blocks are blank")

  -- Direct: every update redraws all cursors from a clean slate, in the phase's colours.
  reset({ "abc", "abc", "abc" })
  drop({ { 1, 0 }, { 3, 0 } }, { 2, 2 })
  group = "MCursorEdit"
  sent = {}
  tc.update(true)
  assert(sent[1] == tc.clear_all .. "\27[>30;2:40:40:40 q\27[>40;2:255:255:255 q\27[>29;2:1:1;2:3:1 q", "Direct: " .. show(sent))
  sent = {}
  tc.update()
  assert(#sent == 0, "Unchanged: nothing sent")
  tc.update(true)
  assert(#sent == 1, "Forced (after a redraw): resent")

  -- Cursors under a float (completion menu, docs) are left out; it closes, they come back.
  local menu = api.nvim_open_win(api.nvim_create_buf(false, true), false, {
    relative = "editor", row = 2, col = 0, width = 10, height = 2, border = "rounded",
  })
  vim.cmd("redraw")
  sent = {}
  tc.update(true)
  assert(sent[1]:find("29;2:1:1 q", 1, true) and not sent[1]:find("2:3:1"), "Hidden under the menu: " .. show(sent))
  api.nvim_win_close(menu, true)
  vim.cmd("redraw")
  sent = {}
  tc.update(true)
  assert(sent[1]:find("29;2:1:1;2:3:1 q", 1, true), "Back once it closes: " .. show(sent))

  -- Every window showing the buffer, like the TUI.
  vim.cmd("vsplit")
  vim.cmd("redraw")
  assert(#tc.collect_all() == 4, "Two windows, two cursors each: " .. show(tc.collect_all()))
  vim.cmd("only")

  -- Visual mode shows the selection-end cursors instead.
  api.nvim_buf_set_extmark(0, tc.visual_ns, 0, 2, {})
  assert(show(tc.collect()) == show({ { 1, 3, 1 } }), "Visual cursors: " .. show(tc.collect()))
  api.nvim_buf_clear_namespace(0, tc.visual_ns, 0, -1)

  sent = {}
  tc.clear()
  assert(sent[1] == tc.clear_all, "Direct clear: " .. show(sent))

  -- ── Sending (tmux + kitty) ────────────────────────────────────────────────
  tc.setup({ force = true, send = capture, group = phase_group })
  assert(vim.tbl_isempty(api.nvim_get_hl(0, { name = "MCursor" })), "Active: the TUI must not paint blocks too")
  tc._state.tmux = { row = 2, col = 40, visible = true, in_mode = false, client_tty = "/dev/ttys004" }
  tc._state.sent = {}
  sent = {}
  tc.update(true)
  local edit = "\27[>30;2:40:40:40 q\27[>40;2:255:255:255 q"
  assert(sent[1] == tc.tmux_wrap(edit .. "\27[>29;2:3:41;2:5:41 q"), "Shifted by the pane, edit colours: " .. show(sent))
  group = "MCursorPlace"
  sent = {}
  tc.update(true)
  assert(sent[1]:find("40;2:192:192:192 q", 1, true), "Placing colours: " .. show(sent))

  tc._state.tmux.visible = false
  sent = {}
  tc.update()
  assert(sent[1] == tc.tmux_wrap("\27[>0;2:3:41;2:5:41 q"), "Hidden pane clears its cells: " .. show(sent))
  sent = {}
  tc.update()
  assert(#sent == 0, "Nothing more to clear")

  -- In copy-mode tmux drops passthrough: the clear goes raw to the client's tty instead.
  tc._state.tmux.visible = true
  tc.update(true)
  tc._state.tmux.visible, tc._state.tmux.in_mode = false, true
  sent, sent_tty = {}, {}
  tc.update()
  assert(sent[1] == "\27[>0;2:3:41;2:5:41 q" and sent_tty[1] == "/dev/ttys004", "Copy-mode clear: " .. show(sent))

  -- Clearing the cursors clears the terminal's too.
  tc._state.tmux.visible, tc._state.tmux.in_mode = true, false
  tc.update(true)
  api.nvim_buf_clear_namespace(0, tc.ns, 0, -1)
  sent = {}
  tc.update()
  assert(sent[1] == tc.tmux_wrap("\27[>0;2:3:41;2:5:41 q"), "Cleared with the cursors: " .. show(sent))

  -- Colorscheme reloads keep MCursor blank while active; non-kitty clients get the phase's block.
  vim.cmd("colorscheme groove")
  assert(vim.tbl_isempty(api.nvim_get_hl(0, { name = "MCursor" })), "Still blank after reload")
  tc.setup({ force = false, send = capture, group = phase_group })
  assert(mcursor_bg() == hex(c.mc_waiting), "Fallback: the phase's block")

  -- ── Kitty shader colours stay in sync with the palette ────────────────────
  local pipeline = vim.fn.expand("~/.config/kitty/shaders/neon.pipeline")
  if vim.fn.filereadable(pipeline) == 1 then
    local text = table.concat(vim.fn.readfile(pipeline), "\n")
    for name, key in pairs({ MC_ACTIVE = "mc_active", MC_WAITING = "mc_waiting" }) do
      local r, g, b = text:match("var float3 " .. name .. " = float3%(([%d.]+), ([%d.]+), ([%d.]+)%)")
      assert(r, name .. " missing from " .. pipeline)
      for i, v in ipairs({ r, g, b }) do
        local srgb = tonumber(c[key]:sub(2 + (i - 1) * 2, 3 + (i - 1) * 2), 16) / 255
        local want = srgb <= 0.04045 and srgb / 12.92 or ((srgb + 0.055) / 1.055) ^ 2.4
        assert(math.abs(tonumber(v) - want) < 1e-3, ("%s[%d] = %s, palette %s wants %.4f"):format(name, i, v, key, want))
      end
    end
  end
end, debug.traceback)

if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
