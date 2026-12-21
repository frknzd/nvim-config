-- ocular.lens: fold away unrelated code so related pieces sit next to each other.
--
-- Rows ocular puts in the unrelated layer are folded (runs of at least `min_lines`) with manual
-- folds: one fold per gap, created in a single batch. Nothing is evaluated per line, so the cost
-- scales with the number of gaps, not the size of the file. The window's own fold options are saved
-- on the first fold and put back exactly when the lens is lifted, so the user's folding
-- (LSP/tree-sitter folds, foldlevel) returns untouched.
--
-- Peeking: when the cursor enters a folded gap, just that gap opens in place (still dimmed) and the
-- focus stays put; it folds again once the cursor leaves. ocular decides when to re-focus.
local M = {}

M.config = {
  min_lines = 2, -- shorter unrelated gaps stay visible (dimmed)
}

local api = vim.api
local OPTS = { "foldmethod", "foldtext", "foldlevel", "foldenable", "foldminlines" }
---@type table<integer, table> win -> { buf, saved, gaps = { {s, e} }, built, peek = i?, version }
local state = {}

--- Unrelated gaps for a row -> layer map (rows absent from `lines` are unrelated): sorted
--- { s, e } row ranges of at least `min_lines` rows. Exposed for tests.
function M.gaps(lines, line_count, min_lines)
  local rows = {}
  for row in pairs(lines) do
    if row >= 0 and row < line_count then
      rows[#rows + 1] = row
    end
  end
  table.sort(rows)
  local gaps, prev = {}, -1
  rows[#rows + 1] = line_count -- sentinel: the gap after the last related row
  for _, row in ipairs(rows) do
    if row - prev - 1 >= min_lines then
      gaps[#gaps + 1] = { prev + 1, row - 1 }
    end
    prev = row
  end
  return gaps
end

--- Index of the first gap starting after `row` (#gaps + 1 when none).
local function first_after(gaps, row)
  local lo, hi = 1, #gaps + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if gaps[mid][1] > row then
      hi = mid
    else
      lo = mid + 1
    end
  end
  return lo
end

--- Index of the gap containing `row`, or nil.
local function find(st, row)
  local i = first_after(st.gaps, row) - 1
  local g = st.gaps[i]
  return g and row <= g[2] and i or nil
end

--- 'foldtext' for lensed windows.
function M.foldtext()
  local n = vim.v.foldend - vim.v.foldstart + 1
  return ("    ··· %d unrelated line%s"):format(n, n == 1 and "" or "s")
end

--- Recreate every fold of `win` from `st.gaps` (one batch), the peeked gap left open.
local function build(win, st)
  local cmds = { "silent! normal! zE" }
  for _, g in ipairs(st.gaps) do
    cmds[#cmds + 1] = ("silent! %d,%dfold"):format(g[1] + 1, g[2] + 1)
  end
  local peek = st.gaps[st.peek or 0]
  if peek then
    cmds[#cmds + 1] = ("silent! %dfoldopen"):format(peek[1] + 1)
  end
  api.nvim_win_call(win, function()
    api.nvim_exec2(table.concat(cmds, "\n"), {})
  end)
  st.version = st.version + 1
end

--- Open (`open`) or close the gap `i` in place.
local function toggle(win, st, i, open)
  local g = st.gaps[i]
  if g then
    api.nvim_win_call(win, function()
      vim.cmd(("silent! %d%s"):format(g[1] + 1, open and "foldopen" or "foldclose"))
    end)
    st.version = st.version + 1
  end
end

--- Fold `win` to `lines` (row -> layer, from ocular). Keeps a peeked gap open if it still exists.
function M.apply(win, buf, lines)
  local st = state[win]
  if st and st.buf ~= buf then
    M.restore(win)
    st = nil
  end
  if not st then
    local saved = {}
    for _, name in ipairs(OPTS) do
      saved[name] = vim.wo[win][name]
    end
    st = { buf = buf, saved = saved, gaps = {}, version = 0 }
    state[win] = st
    local wo = vim.wo[win]
    wo.foldmethod = "manual"
    wo.foldtext = "v:lua.require'ocular.lens'.foldtext()"
    wo.foldminlines = 0
    wo.foldenable = true
    wo.foldlevel = 0
  end
  local gaps = M.gaps(lines, api.nvim_buf_line_count(buf), M.config.min_lines)
  local peeked = st.gaps[st.peek or 0]
  -- Manual folds follow edits by themselves; rebuild only when the layers move the gaps.
  if st.built and vim.deep_equal(st.gaps, gaps) then
    return
  end
  st.gaps, st.built = gaps, true
  -- Keep the peeked gap open; a gap that now closes over the cursor opens too (like `zv`).
  local row = api.nvim_win_get_cursor(win)[1] - 1
  st.peek = (peeked and find(st, peeked[1])) or find(st, row)
  build(win, st)
end

--- Lift the lens from `win`: original fold options (setting them recomputes the user's folds and
--- re-applies their foldlevel).
function M.restore(win)
  local st = state[win]
  state[win] = nil
  if not st or not api.nvim_win_is_valid(win) then
    return
  end
  api.nvim_win_call(win, function()
    vim.cmd("silent! normal! zE")
  end)
  for _, name in ipairs(OPTS) do
    vim.wo[win][name] = st.saved[name]
  end
end

function M.restore_all()
  for win in pairs(state) do
    M.restore(win)
  end
end

function M.is_lensed(win)
  return state[win] ~= nil
end

function M.buf(win)
  return state[win] and state[win].buf
end

function M.forget(win)
  state[win] = nil
end

--- Changes whenever the folds of `win` change (for render caches).
function M.version(win)
  return state[win] and state[win].version or 0
end

--- Whether `row` is inside a folded gap (open or not).
function M.in_gap(win, row)
  local st = state[win]
  return st ~= nil and find(st, row) ~= nil
end

--- Whether `row` is inside the gap currently peeked open.
function M.peeking(win, row)
  local st = state[win]
  return st ~= nil and st.peek ~= nil and find(st, row) == st.peek
end

--- Open the gap around `row` in place (closing any other peeked gap).
function M.peek(win, row)
  local st = state[win]
  local i = st and find(st, row)
  if not i or i == st.peek then
    return
  end
  if st.peek then
    toggle(win, st, st.peek, false)
  end
  st.peek = i
  toggle(win, st, i, true)
end

--- Close the peeked gap again.
function M.unpeek(win)
  local st = state[win]
  if st and st.peek then
    toggle(win, st, st.peek, false)
    st.peek = nil
  end
end

--- Rows of [top, bot] not hidden inside a closed gap: list of { s, e } segments. A closed gap
--- shows as its fold line only, so none of its rows are listed.
function M.visible(win, top, bot)
  local st = state[win]
  if not st then
    return { { top, bot } }
  end
  local out, row = {}, top
  local i = math.max(first_after(st.gaps, top) - 1, 1)
  while row <= bot do
    local g = st.gaps[i]
    while g and (g[2] < row or i == st.peek) do
      i = i + 1
      g = st.gaps[i]
    end
    if not g or g[1] > bot then
      out[#out + 1] = { row, bot }
      break
    end
    if g[1] > row then
      out[#out + 1] = { row, g[1] - 1 }
    end
    row, i = g[2] + 1, i + 1
  end
  return out
end

--- First row of the next (dir = 1) or previous (dir = -1) gap from `row`, skipping the gap the
--- cursor is in. Nil when there is none.
function M.next_gap(win, row, dir)
  local st = state[win]
  if not st then
    return nil
  end
  local i = first_after(st.gaps, row)
  if dir < 0 then
    i = i - 1
    if find(st, row) == i then
      i = i - 1
    end
  end
  local g = st.gaps[i]
  return g and g[1]
end

return M
