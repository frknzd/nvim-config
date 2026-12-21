-- Run: nvim --headless '+luafile tests/ocular.lua' '+qa!'
-- Needs clangd on PATH (skips the LSP part otherwise).
require("lazy").load({ plugins = { "ocular", "nvim-lspconfig" } })
local api, ocular, index = vim.api, require("ocular"), require("ocular.index")

local function expect_layers(expect, absent, timeout)
  local got
  local done = vim.wait(timeout or 15000, function()
    ocular.refresh()
    got = ocular.layers() or {}
    for row, layer in pairs(expect) do
      if got[row] ~= layer then
        return false
      end
    end
    return true
  end, 20)
  assert(done, "layers: " .. vim.inspect(got) .. " want " .. vim.inspect(expect))
  for _, row in ipairs(absent or {}) do
    assert(got[row] == nil, ("row %d should be unrelated: %s"):format(row, vim.inspect(got)))
  end
end

local ok, err = xpcall(function()
  -- Pure helpers.
  local lines = ocular.layer_lines({ { 0, 2, 1 }, { 1, 1, 0 }, { 5, 5, 2 } })
  assert(lines[0] == 1 and lines[1] == 0 and lines[2] == 1 and lines[5] == 2 and lines[3] == nil)
  local lens = require("ocular.lens")
  local rel = { [2] = 0, [3] = 1, [7] = 2, [8] = 1 }
  local gaps = lens.gaps(rel, 10, 2)
  assert(vim.deep_equal(gaps, { { 0, 1 }, { 4, 6 } }), vim.inspect(gaps)) -- row 9 alone stays
  assert(vim.deep_equal(lens.gaps(rel, 10, 3), { { 4, 6 } }), "min_lines")
  assert(vim.deep_equal(lens.gaps({}, 5, 2), { { 0, 4 } }), "all unrelated")
  local nr = ocular.next_related
  assert(nr(rel, 0, 1, 10) == 2 and nr(rel, 2, 1, 10) == 7 and nr(rel, 3, 1, 10) == 7, "]r")
  assert(nr(rel, 7, 1, 10) == nil and nr(rel, 9, 1, 10) == nil, "]r at the end")
  assert(nr(rel, 8, -1, 10) == 2 and nr(rel, 5, -1, 10) == 2 and nr(rel, 9, -1, 10) == 7, "[r")
  assert(nr(rel, 3, -1, 10) == nil, "[r at the start")
  local S = require("ocular.symbols")
  local list = {
    { kind = 5, name = "C", sr = 0, er = 9, sel_row = 0, sel_sc = 6, sel_ec = 7 },
    { kind = 6, name = "m", sr = 2, er = 4, sel_row = 2, sel_sc = 4, sel_ec = 5 },
    { kind = 13, name = "v", sr = 6, er = 6, sel_row = 6, sel_sc = 4, sel_ec = 5 },
  }
  list[2].parent, list[3].parent = list[1], list[1]
  assert(S.scope_at(list, 3) == list[2] and S.scope_at(list, 6) == list[1], "scope_at: smallest")
  assert(S.scope_at(list, 10) == nil, "scope_at: outside")
  assert(S.declared_at(list, 2, 4) == list[2] and S.declared_at(list, 2, 9) == nil, "declared_at")
  -- Anchors: a field anchors itself; one-line enum values are told apart by column.
  local enum = { kind = 10, name = "E", sr = 0, sc = 0, er = 0, ec = 24, sel_row = 0, sel_sc = 11, sel_ec = 12 }
  local A = { kind = 22, name = "A", sr = 0, sc = 15, er = 0, ec = 16, sel_row = 0, sel_sc = 15, parent = enum }
  local B = { kind = 22, name = "B", sr = 0, sc = 18, er = 0, ec = 19, sel_row = 0, sel_sc = 18, parent = enum }
  local elist = { enum, A, B } -- enum class E { A, B };
  assert(S.pick_anchor(elist, 0, 18) == B and S.pick_anchor(elist, 0, 15) == A, "enum value by column")
  assert(S.pick_anchor(elist, 0, 2) == enum, "enum header picks the enum")
  assert(S.pick_anchor(list, 6, 0) == list[3], "a field anchors itself")
  assert(S.pick_anchor(list, 3, 0) == list[2] and S.pick_anchor(list, 1, 0) == list[1], "method / class")
  assert(S.innermost(list, 3) == list[2] and S.innermost(list, 6) == list[3], "innermost")
  local a = api.nvim_get_hl(0, { name = ocular.dim_group(0xffffff, 0.3) }).fg
  local b = api.nvim_get_hl(0, { name = ocular.dim_group(0xffffff, 0.7) }).fg
  assert(a > b, "More dimming is darker")
  assert(ocular.dim_group(0xffffff, 0.301) == ocular.dim_group(0xffffff, 0.3), "Amounts share 1% groups")
  assert(vim.fn.exists(":Ocular") == 2, "Ocular command missing")
  local dim = ocular.config.dim
  assert(dim[1] == 0 and dim[4] == 0.5, vim.inspect(dim))
  assert(math.abs(dim[2] - 1 / 6) < 1e-9 and math.abs(dim[3] - 1 / 3) < 1e-9, "layers step linearly")

  if vim.fn.executable("clangd") == 0 then
    print("skip: no clangd")
    return
  end
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local file = dir .. "/t.cpp"
  vim.fn.writefile({
    "struct Point {", -- 0
    "  int x;", -- 1
    "  int y;", -- 2
    "};", -- 3
    "int count = 0;", -- 4   global, shadowed in area()
    "int unrelated(int a) {", -- 5
    "  return a * count;", -- 6
    "}", -- 7
    "int helper(int v) {", -- 8
    "  return v + 1;", -- 9
    "}", -- 10
    "int area(Point p, int count) {", -- 11
    "  return helper(p.x) * p.y * count;", -- 12
    "}", -- 13
    "int caller() {", -- 14
    "  Point p{1, 2};", -- 15
    "  return area(p, 3);", -- 16
    "}", -- 17
  }, file)
  vim.cmd.edit(file)
  local buf = api.nvim_get_current_buf()
  assert(
    vim.wait(15000, function()
      return #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/documentSymbol" }) > 0
    end, 50),
    "clangd did not attach"
  )

  -- Built in the background before ocular is ever turned on (prebuild).
  assert(
    vim.wait(20000, function()
      local s = index.stats(buf)
      return s and s.ready and s.occurrences > 0 and s.resolved == s.occurrences and s.inflight == 0
    end, 50),
    "index not built: " .. vim.inspect(index.stats(buf))
  )

  -- Inside area(): uses Point and helper (direct), caller() calls it (line direct, body indirect).
  -- The global `count` shares a name with area's parameter but is unrelated, and so is unrelated().
  api.nvim_win_set_cursor(0, { 13, 4 })
  assert(ocular.status() == "", "status is hidden while ocular is off")
  ocular.set_enabled(true)
  assert(ocular.state() == "ready" and ocular.status() == "󰈈", ocular.status())

  -- Fade in: the unrelated rows ease from 0 toward 0.7, passing through in-between values.
  local samples = {}
  vim.wait(600, function()
    local _, far = ocular.amounts()
    samples[#samples + 1] = far
    return far == ocular.config.dim[4]
  end, 5)
  local _, far = ocular.amounts()
  assert(far == ocular.config.dim[4], "fade-in did not settle: " .. vim.inspect(samples))
  local mid = vim.tbl_filter(function(v)
    return v > 0.05 and v < 0.65
  end, samples)
  assert(#mid >= 3, "fade-in should pass through intermediate amounts: " .. vim.inspect(samples))
  for i = 2, #samples do
    assert(samples[i] >= samples[i - 1], "fade-in is monotonic")
  end

  expect_layers({ [11] = 0, [13] = 0, [0] = 1, [1] = 1, [8] = 1, [10] = 1, [16] = 1, [14] = 2 }, { 4, 5, 6 }, 0)

  -- ]r / [r hop between related blocks (Point 0..3, helper..caller 8..17) over unrelated 4..7.
  assert(vim.fn.maparg("]r", "n", false, true).buffer == 1, "]r is mapped while ocular is on")
  ocular.jump_related(-1)
  assert(api.nvim_win_get_cursor(0)[1] == 1, "[r jumps back over the unrelated code")
  ocular.jump_related(1)
  assert(api.nvim_win_get_cursor(0)[1] == 9, "]r jumps forward over it")
  ocular.jump_related(1)
  assert(api.nvim_win_get_cursor(0)[1] == 9, "]r stays put on the last block")
  api.nvim_win_set_cursor(0, { 13, 4 })
  ocular.refresh()

  -- Lens: unrelated rows 4..7 (global count + unrelated()) fold into one line; related code stays.
  local before = { vim.wo.foldmethod, vim.wo.foldexpr, vim.wo.foldlevel, vim.wo.foldtext }
  ocular.set_lens(true)
  assert(ocular.is_lens() and ocular.is_enabled())
  assert(ocular.status() == "󰈈 lens", ocular.status())
  assert(vim.fn.foldclosed(5) == 5 and vim.fn.foldclosedend(5) == 8, "unrelated rows fold together")
  for _, lnum in ipairs({ 1, 2, 9, 12, 13, 14, 15, 17 }) do
    assert(vim.fn.foldclosed(lnum) == -1, "related line " .. lnum .. " stays open")
  end
  assert(vim.fn.foldtextresult(5):find("4 unrelated lines"), vim.fn.foldtextresult(5))
  -- Peek: [u lands on the gap above and opens it in place; the focus stays on area().
  assert(vim.fn.maparg("]u", "n", false, true).buffer == 1, "lens keys are buffer-local")
  ocular.jump_gap(-1)
  assert(api.nvim_win_get_cursor(0)[1] == 5, "[u jumps to the gap")
  assert(vim.fn.foldclosed(5) == -1 and vim.fn.foldclosed(8) == -1, "the peeked gap is open")
  ocular.refresh()
  assert(ocular.layers()[11] == 0, "peeking keeps the focus")
  api.nvim_win_set_cursor(0, { 7, 4 }) -- inside unrelated(), still in the gap
  api.nvim_exec_autocmds("CursorMoved", {})
  ocular.refresh()
  assert(ocular.layers()[11] == 0 and vim.fn.foldclosed(7) == -1, "wandering the gap keeps it open")
  -- <CR> on peeked code focuses it.
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  assert(
    vim.wait(1000, function()
      local l = ocular.layers()
      return l and l[5] == 0
    end, 10),
    "<CR> focuses unrelated(): " .. vim.inspect(ocular.layers())
  )
  assert(api.nvim_win_get_cursor(0)[1] == 7, "<CR> on peeked code does not move the cursor")
  assert(vim.fn.foldclosed(13) ~= -1, "area() is now unrelated and folded")
  -- Leaving a peeked gap folds it again: ]u to the gap holding area(), back out, it closes.
  ocular.jump_gap(1)
  local gap = api.nvim_win_get_cursor(0)[1]
  assert(gap > 8 and vim.fn.foldclosed(gap) == -1, "]u peeks the next gap")
  api.nvim_win_set_cursor(0, { 6, 0 })
  api.nvim_exec_autocmds("CursorMoved", {})
  assert(vim.fn.foldclosed(gap) ~= -1, "the gap folds again once the cursor leaves")
  -- Back to area() via peek + <CR>.
  ocular.jump_gap(1)
  api.nvim_win_set_cursor(0, { 13, 4 })
  api.nvim_exec_autocmds("CursorMoved", {})
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  assert(
    vim.wait(1000, function()
      local l = ocular.layers()
      return l and l[11] == 0
    end, 10),
    "refocus area()"
  )
  -- Plain <CR> outside a peek still moves down a line.
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  assert(api.nvim_win_get_cursor(0)[1] == 14, "plain <CR> elsewhere")

  -- Moving to another anchor refolds around it.
  api.nvim_win_set_cursor(0, { 9, 0 }) -- helper()
  ocular.refresh()
  assert(vim.fn.foldclosed(13) == -1 and vim.fn.foldclosed(6) ~= -1, "helper's caller area() stays, unrelated() folds")
  ocular.set_lens(false)
  assert(ocular.is_enabled() and not ocular.is_lens(), "lifting the lens keeps ocular on")
  assert(vim.fn.foldclosed(6) == -1, "folds are gone")
  local after = { vim.wo.foldmethod, vim.wo.foldexpr, vim.wo.foldlevel, vim.wo.foldtext }
  assert(vim.deep_equal(before, after), vim.inspect({ before, after }))
  assert(vim.fn.maparg("]u", "n", false, true).buffer == nil, "lens keys are removed")
  assert(vim.fn.maparg("]r", "n", false, true).buffer == 1, "]r stays while ocular is on")
  api.nvim_win_set_cursor(0, { 13, 4 })
  ocular.refresh()

  -- Instant on another anchor too: everything is already indexed.
  api.nvim_win_set_cursor(0, { 7, 4 }) -- inside unrelated(): uses the global count
  expect_layers({ [5] = 0, [4] = 1 }, { 11, 12, 13 }, 0)

  -- Edits: renaming helper's call in area() drops the relation once re-resolved.
  api.nvim_win_set_cursor(0, { 13, 4 })
  api.nvim_buf_set_lines(buf, 12, 13, false, { "  return p.x * p.y * count;" })
  assert(ocular.state() == "live", "edits show as live: " .. ocular.state())
  local spinners = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
  local first = vim.fn.strcharpart(ocular.status(), 0, 1)
  assert(
    spinners:find(first, 1, true) and ocular.status():find("󰈈", 1, true),
    "spinner + eye while live: " .. ocular.status()
  )
  assert(
    vim.wait(15000, function()
      return ocular.state() == "ready"
    end, 50),
    "settles back to ready: " .. ocular.state()
  )
  expect_layers({ [11] = 0, [0] = 1 }, {})
  assert(
    vim.wait(15000, function()
      ocular.refresh()
      return (ocular.layers() or {})[8] == nil
    end, 50),
    "helper should no longer be related: " .. vim.inspect(ocular.layers())
  )

  -- Lens keeps both ends of enclosing scopes: `} // namespace` stays visible next to folded code.
  local nsfile = dir .. "/ns.cpp"
  vim.fn.writefile({
    "namespace chess::detail {", -- 0
    "int a() {", -- 1
    "  return 1;", -- 2
    "}", -- 3
    "int b() {", -- 4
    "  return 2;", -- 5
    "}", -- 6
    "int focus() {", -- 7
    "  return 3;", -- 8
    "}", -- 9
    "int c() {", -- 10
    "  return 4;", -- 11
    "}", -- 12
    "} // namespace chess::detail", -- 13
  }, nsfile)
  vim.cmd.edit(nsfile)
  local nsbuf = api.nvim_get_current_buf()
  assert(
    vim.wait(20000, function()
      local s = index.stats(nsbuf)
      return s and s.ready and s.resolved == s.occurrences and s.inflight == 0
    end, 50),
    "namespace file not indexed"
  )
  api.nvim_win_set_cursor(0, { 9, 2 })
  ocular.set_lens(true)
  expect_layers({ [7] = 0, [0] = 1, [13] = 1 }, { 1, 4, 10 })
  assert(vim.fn.foldclosed(14) == -1, "closing namespace line stays visible")
  assert(vim.fn.foldclosed(1) == -1, "opening namespace line stays visible")
  assert(vim.fn.foldclosed(2) ~= -1 and vim.fn.foldclosed(11) ~= -1, "unrelated functions fold")
  local vis = require("ocular.lens").visible(api.nvim_get_current_win(), 0, 13)
  assert(vim.deep_equal(vis, { { 0, 0 }, { 7, 9 }, { 13, 13 } }), "visible rows: " .. vim.inspect(vis))
  -- ]r from the focus skips the folded c() to the closing namespace line.
  ocular.jump_related(1)
  assert(api.nvim_win_get_cursor(0)[1] == 14, "]r over a folded gap")
  assert(vim.fn.foldclosed(11) ~= -1, "jumping over a gap leaves it folded")
  api.nvim_win_set_cursor(0, { 9, 2 })
  ocular.set_lens(false)

  -- Namespaces and classes: a qualifier or a type use lights only their ends (and a large type's
  -- fields); a method's class keeps its shape but not unrelated sibling methods.
  local cls = dir .. "/cls.cpp"
  vim.fn.writefile({
    "namespace engine {", -- 0
    "namespace detail {", -- 1
    "int clamp(int v) { return v; }", -- 2
    "int unused_helper() { return 0; }", -- 3
    "} // namespace detail", -- 4
    "", -- 5
    "enum class Color { Red, Green };", -- 6
    "", -- 7
    "class Board {", -- 8
    "public:", -- 9
    "  struct Cell {", -- 10
    "    int piece;", -- 11
    "    Color color;", -- 12
    "  };", -- 13
    "  Board();", -- 14
    "  int score() const {", -- 15
    "    return detail::clamp(cells_[0].piece) + bonus_;", -- 16
    "  }", -- 17
    "  void reset() {", -- 18
    "    moves_ = 0;", -- 19
    "  }", -- 20
    "  void print() const {", -- 21
    "    (void)moves_;", -- 22
    "  }", -- 23
    "private:", -- 24
    "  Cell cells_[64];", -- 25
    "  int bonus_ = 0;", -- 26
    "  int moves_ = 0;", -- 27
    "};", -- 28
    "", -- 29
    "int evaluate(const Board& b) {", -- 30
    "  return b.score();", -- 31
    "}", -- 32
    "} // namespace engine", -- 33
  }, cls)
  vim.cmd.edit(cls)
  local clsbuf = api.nvim_get_current_buf()
  assert(
    vim.wait(20000, function()
      local s = index.stats(clsbuf)
      return s and s.ready and s.resolved == s.occurrences and s.inflight == 0
    end, 50),
    "class file not indexed"
  )
  -- In score(): detail:: lights clamp and the namespace ends, not unused_helper().
  api.nvim_win_set_cursor(0, { 17, 4 })
  expect_layers({ [15] = 0, [2] = 1, [1] = 1, [4] = 1, [25] = 1, [26] = 1, [8] = 1, [28] = 1 }, { 3, 18, 19, 21, 22 })
  -- In reset(): the class shape (header, labels, fields) stays, sibling methods don't.
  api.nvim_win_set_cursor(0, { 20, 4 })
  expect_layers({ [18] = 0, [8] = 1, [28] = 1, [9] = 1, [27] = 1, [24] = 1, [25] = 2, [26] = 2 }, { 15, 16, 21, 22, 2 })
  -- In evaluate(): Board& lights Board's ends and fields, and score() since it is called.
  api.nvim_win_set_cursor(0, { 32, 4 })
  expect_layers({ [30] = 0, [8] = 1, [28] = 1, [15] = 1, [25] = 2, [27] = 2 }, { 14, 18, 19, 21, 22, 3 })
  -- On a field: the field is the anchor, its readers are lit, sibling methods are not.
  api.nvim_win_set_cursor(0, { 26, 2 })
  expect_layers({ [25] = 0, [8] = 1, [24] = 1, [16] = 1, [15] = 2, [26] = 2 }, { 18, 21 })
  -- Under the lens, reset()'s unrelated siblings fold inside the class.
  api.nvim_win_set_cursor(0, { 20, 4 })
  ocular.set_lens(true)
  ocular.focus()
  expect_layers({ [18] = 0 })
  assert(vim.fn.foldclosed(16) ~= -1 and vim.fn.foldclosed(22) ~= -1, "sibling methods fold")
  assert(vim.fn.foldclosed(9) == -1 and vim.fn.foldclosed(26) == -1, "class header and fields stay")
  ocular.set_lens(false)

  vim.cmd("redraw!") -- exercise the decoration provider

  -- Fade out: layers are gone at once, the dimming eases back to fully lit, then the view is freed.
  ocular.set_enabled(false)
  assert(ocular.layers() == nil)
  assert(vim.fn.maparg("]r", "n", false, true).buffer == nil, "]r is removed with ocular")
  assert(ocular.amounts() ~= nil, "still fading out")
  assert(
    vim.wait(1000, function()
      return ocular.amounts() == nil
    end, 10),
    "fade-out did not finish"
  )
end, debug.traceback)

if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
