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
  H.eq("+", line(2):sub(root.disclosure + 1, root.disclosure + 1))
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
  H.eq("* 替换", line(6):sub(changed.value_col + 1, changed.value_end))
  local highlights = marks("RdbgChanged")
  H.eq(1, #highlights)
  H.eq({ 5, changed.value_col, changed.value_end }, { highlights[1][2], highlights[1][3], highlights[1][4].end_col })
  H.eq(2, #marks("RdbgType"))
  render({ other, parent })
  H.eq(id, selected())
  H.eq(1, #marks("RdbgChanged"))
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
  H.eq(0, #marks("RdbgType"))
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
end)
