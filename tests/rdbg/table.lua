local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Tree = H.load("rdbg.table")
  local win = api.nvim_get_current_win()
  local user = api.nvim_get_current_buf()
  local ctx = { session = {}, thread_id = 3, frame = { name = "mix", id = 11 }, stop_id = 1, phase = "paused" }
  local calls = {}
  local tree = Tree.new({
    id = "watch",
    empty = "i to add watch",
    limit = 40,
    on_expand = function(row)
      table.insert(calls, row.data.ref)
    end,
  })
  local function render(nodes)
    return tree:render(win, nodes, ctx)
  end
  render({})
  local buf = api.nvim_win_get_buf(win)
  local function line(n)
    return api.nvim_buf_get_lines(buf, n - 1, n, false)[1]
  end
  local function view()
    return api.nvim_win_call(win, vim.fn.winsaveview)
  end
  local function selected()
    return tree:row(view().lnum).id
  end
  local function marks(group)
    return vim.tbl_filter(function(mark)
      return mark[4].hl_group == group
    end, api.nvim_buf_get_extmarks(buf, tree.ns, 0, -1, { details = true }))
  end
  H.eq("i to add watch", line(2))
  assert(not tree:row(1) and not tree:row(2))
  assert(buf ~= user and not vim.bo[buf].modifiable)
  H.eq({}, api.nvim_buf_get_keymap(buf, "n"))
  local parent = { name = "根/a:1", value = "Pair", type = "Pair", expandable = true, data = { ref = 7 } }
  local other = { name = "other", value = "7" }
  local root = render({ parent, other })[1]
  H.eq("▸", line(2):sub(root.disclosure + 1, root.disclosure + 3))
  H.eq(" Name", line(1):sub(1, 5))
  assert(line(1):find("Value") and not line(1):find("%s$"), "header has no trailing padding")
  H.eq(1, #marks("RdbgHeader"))
  assert(tree:expand(root))
  assert(not tree:expand(root))
  render({ parent, other })
  H.eq({ 7 }, calls)
  assert(line(3):find("Loading"))
  local first = { name = "子", value = "a" }
  local second = { name = "子", value = "b", type = "类型" }
  local third = { name = "third", value = "c" }
  parent.children = { first, second, third }
  render({ parent, other })
  H.eq(root.id, tree:row(4).parent_id)
  local id = tree:row(4).id
  assert(id ~= tree:row(3).id)
  api.nvim_win_set_cursor(win, { 4, 0 })
  ctx.stop_id, ctx.frame = 2, nil
  render({}) -- stop arrives before stack
  ctx.frame = { name = "mix", id = 54 }
  parent.data, parent.children = { ref = 99 }, nil
  render({ other, parent })
  H.eq(root.id, selected())
  parent.children = { third, first, second }
  second.value = "替换"
  render({ other, parent })
  H.eq(id, selected())
  H.eq(6, view().lnum)
  H.eq({ 7 }, calls)
  local changed = tree:row(6)
  assert(changed.changed)
  H.eq("替换", line(6):sub(changed.value_col + 1, changed.value_end))
  H.eq("●", line(6):sub(1, 3), "changed marker in gutter")
  assert(not line(6):find("%* "))
  local highlights = marks("RdbgChanged")
  H.eq(2, #highlights)
  H.eq({ 5, changed.value_col, changed.value_end }, { highlights[2][2], highlights[2][3], highlights[2][4].end_col })
  H.eq(2, #marks("RdbgDim"))
  H.eq("▾", line(3):sub(root.disclosure + 1, root.disclosure + 3))
  render({ other, parent })
  H.eq(id, selected())
  H.eq(2, #marks("RdbgChanged"))
  ctx.stop_id = 3
  render({ other, parent })
  H.eq(0, #marks("RdbgChanged"))
  other.value = "edited"
  render({ other, parent })
  H.eq(0, #marks("RdbgChanged"))
  ctx.frame.name, ctx.stop_id, second.value = "main", 4, "frame"
  render({ other, parent })
  H.eq(0, #marks("RdbgChanged"))
  ctx.stop_id, second.value = 6, "skipped"
  render({ other, parent })
  H.eq(0, #marks("RdbgChanged"))
  ctx.stop_id, ctx.thread_id, second.value = 7, 55, "thread"
  render({ other, parent })
  H.eq(0, #marks("RdbgChanged"))
  ctx.stop_id, ctx.session, second.value = 8, {}, "session"
  render({ other, parent })
  H.eq(0, #marks("RdbgChanged"))
  parent.children = { third, first }
  render({ other, parent })
  H.eq(root.id, selected())
  api.nvim_win_set_cursor(win, { 4, 0 })
  assert(tree:collapse())
  H.eq(root.id, selected())
  assert(tree:collapse())
  H.eq(3, api.nvim_buf_line_count(buf))
  assert(tree:expand())
  H.eq({ 7 }, calls)

  assert(tree:collapse())
  parent.children = nil
  render({ parent })
  assert(tree:expand(root)) -- re-resolve old target against the current provider payload
  H.eq({ 7, 99 }, calls)

  local many = {}
  for i = 1, 200 do
    many[i] = { name = "x" .. i, value = tostring(i) }
  end
  local long = ("漢字🌿é"):rep(500) .. "\nsecond\tline\r\n"
  many[17] = { name = "配列\n" .. ("変"):rep(50), value = long, type = "String" }
  many[1].error, many[2].loading = "not\navailable", true
  parent.children = many
  vim.cmd("vnew")
  local split = api.nvim_get_current_win()
  api.nvim_set_current_win(win)
  api.nvim_win_set_width(win, 28)
  render({ parent })
  H.eq(42, api.nvim_buf_line_count(buf))
  assert(line(42):find("omitted"))
  H.eq(1, #marks("RdbgError"))
  H.eq(0, #marks("RdbgDim"))
  assert(line(19):find("配列") and line(19):find("漢字") and line(19):find("…"))
  for _, text in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    assert(vim.fn.strdisplaywidth(text) <= 28 and not text:find("%c"))
    H.eq(text, vim.fn.strtrans(text))
  end
  vim.fn.winrestview({ lnum = 19, topline = 13, col = 0 })
  local before = view()
  local focus = selected()
  table.insert(many, 1, { name = "new", value = "new" })
  render({ parent })
  H.eq(focus, selected())
  H.eq(before.lnum - before.topline, view().lnum - view().topline)
  tree:detach()
  render({ parent })
  H.eq(focus, selected())
  before = view()
  assert(tree:open())
  local popup = api.nvim_get_current_win()
  assert(popup ~= win)
  assert(not tree:open())
  render({ parent })
  H.eq(popup, api.nvim_get_current_win())
  H.eq(long, table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"))
  local function keys(keys)
    api.nvim_feedkeys(vim.keycode(keys), "xt", false)
  end
  keys("25j")
  assert(api.nvim_win_get_cursor(popup)[2] > 0)
  keys("y")
  H.eq(long, vim.fn.getreg('"'))
  keys("<Esc>")
  assert(not api.nvim_win_is_valid(popup))
  H.eq(win, api.nvim_get_current_win())
  H.eq(before, view())
  api.nvim_win_close(split, true)
  tree:detach()
  api.nvim_win_set_buf(win, user)
  tree:dispose()
  tree:dispose()
  assert(not api.nvim_buf_is_valid(buf) and api.nvim_buf_is_valid(user))

  -- Recursive calls can share frame IDs, names and source files.
  tree = Tree.new({
    id = "locals",
    frame_key = function(c)
      return c.frame.call_path
    end,
  })
  ctx.frame.call_path = "main/mix"
  render({ other })
  ctx.frame.call_path, ctx.stop_id, other.value = "main/mix/mix", 9, "recursive"
  assert(not render({ other })[1].changed)
  ctx.stop_id, other.value = 10, "updated"
  assert(render({ other })[1].changed)
  ctx.phase = "running"
  assert(render({ other })[1].changed)
  tree:dispose()

  -- Registers: collapsible groups, reflowing grid, flags, column-aware rows.
  H.eq("N=0 Z=1 C=1 V=0", Tree.flags("cpsr", "0x60001000"))
  H.eq("CF=0 PF=1 AF=0 ZF=1 SF=0 TF=0 IF=1 DF=0 OF=0", Tree.flags("RFLAGS", "0x0000000000000246"))
  H.eq(nil, Tree.flags("x0", "0x1"))
  vim.o.columns = 200
  vim.cmd("vsplit")
  local gwin = api.nvim_get_current_win()
  api.nvim_win_set_width(gwin, 80)
  local grid = Tree.new({ id = "registers", grid = true })
  local regs = {}
  for i = 0, 10 do
    regs[#regs + 1] = { name = "x" .. i, value = ("0x%016x"):format(i), data = { memoryReference = "0x" .. i } }
  end
  regs[#regs + 1] = { name = "cpsr", value = "0x60001000" }
  local vector = { name = "v0", value = "{...}", expandable = true, data = { ref = 5 } }
  local groups = {
    { name = "General Purpose Registers", expandable = true, data = { ref = 1 }, children = regs },
    { name = "Floating Point Registers", expandable = true, data = { ref = 2 }, children = { vector, { name = "fpsr", value = "0x00000000" } } },
    { name = "Exception State Registers", expandable = true, data = { ref = 3 } },
  }
  local gctx = { session = {}, thread_id = 1, frame = { name = "main", id = 1 }, stop_id = 1, phase = "paused" }
  local function grender()
    return grid:render(gwin, groups, gctx)
  end
  grender()
  local gbuf = api.nvim_win_get_buf(gwin)
  local function gline(n)
    return api.nvim_buf_get_lines(gbuf, n - 1, n, false)[1]
  end
  local function nlines()
    return api.nvim_buf_line_count(gbuf)
  end
  H.eq(" ▾ General Purpose Registers", gline(1))
  -- cell = gutter + 4-wide name + " = " + 18-wide value = 26 (+1 gap): 2 columns in 78.
  H.eq("  x0   = 0x0000000000000000  x1   = 0x0000000000000001", gline(2))
  H.eq("x0", grid:row(2).node.name, ":row(line) keeps returning the first cell")
  -- Resizing reflows the grid from the same nodes, without a new render.
  api.nvim_win_set_width(gwin, 140)
  vim.api.nvim_exec_autocmds("WinResized", {})
  H.eq("  x0   = 0x0000000000000000  x1   = 0x0000000000000001  x2   = 0x0000000000000002  x3   = 0x0000000000000003  x4   = 0x0000000000000004", gline(2), "reflow on resize")
  api.nvim_win_set_width(gwin, 80)
  vim.api.nvim_exec_autocmds("WinResized", {})
  H.eq("  x0   = 0x0000000000000000  x1   = 0x0000000000000001", gline(2), "reflow back")
  H.eq("x0", grid:row_at(2, 0).node.name)
  local x1 = grid:row_at(2, 30)
  H.eq("x1", x1.node.name)
  H.eq("0x0000000000000001", gline(2):sub(x1.value_col + 1, x1.value_end))
  H.eq(2, x1.line)
  H.eq(" cpsr  N=0 Z=1 C=1 V=0", gline(8):gsub("^%s+", " "))
  H.eq(" ▸ Floating Point Registers", gline(9))
  H.eq(" ▸ Exception State Registers", gline(10))
  H.eq(10, nlines())
  api.nvim_win_set_width(gwin, 120) -- reflow: 4 columns
  grender()
  H.eq("x3", grid:row_at(2, 1000).node.name)
  H.eq(7, nlines())
  -- y copies the cell under the cursor (column-aware).
  api.nvim_win_set_cursor(gwin, { 2, x1.col + 2 })
  assert(grid:yank())
  H.eq("0x0000000000000001", vim.fn.getreg('"'))
  -- Group state persists across stops; defaults only apply to untouched groups.
  assert(grid:collapse(grid:row(1)))
  local fp = grid:row(2)
  H.eq("Floating Point Registers", fp.node.name)
  assert(grid:expand(fp))
  gctx.stop_id = 2
  regs[2] = { name = "x1", value = "0x00000000000000ff" }
  grender()
  H.eq(" ▸ General Purpose Registers", gline(1))
  H.eq(" ▾ Floating Point Registers", gline(2))
  H.eq("v0", grid:row(3).node.name, "compound registers stay expandable rows")
  H.eq("▸", gline(3):sub(grid:row(3).disclosure + 1, grid:row(3).disclosure + 3))
  H.eq("fpsr", grid:row(4).node.name)
  assert(grid:expand(grid:row(1)))
  local changed_cell = grid:row_at(2, 30)
  H.eq("x1", changed_cell.node.name)
  assert(changed_cell.changed and not grid:row_at(2, 0).changed)
  local hl = vim.tbl_filter(function(mark)
    return mark[4].hl_group == "RdbgChanged"
  end, api.nvim_buf_get_extmarks(gbuf, grid.ns, 0, -1, { details = true }))
  H.eq(2, #hl, "gutter glyph + value")
  H.eq(changed_cell.value_col, hl[2][3])
  H.eq("●", gline(2):sub(changed_cell.col + 1, changed_cell.col + 3))
  grid:dispose()
end)
