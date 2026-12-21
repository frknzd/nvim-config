-- ocular.lens: fold away unrelated code so related pieces sit next to each other.
--
-- Rows ocular puts in the unrelated layer are folded (runs of at least `min_lines`), using a
-- window-local expression fold. The window's own fold options are saved on the first fold and put
-- back exactly when the lens is lifted, so the user's folding (LSP/tree-sitter folds, foldlevel)
-- returns untouched.
--
-- Peeking: when the cursor enters a folded gap, just that gap opens in place (still dimmed) and the
-- focus stays put; it folds again once the cursor leaves. ocular decides when to re-focus.
local M = {}

M.config = {
  min_lines = 2, -- shorter unrelated gaps stay visible (dimmed)
}

local api = vim.api
local OPTS = { "foldmethod", "foldexpr", "foldtext", "foldlevel", "foldenable", "foldminlines" }
---@type table<integer, table> win -> { buf, base = { [row] = true }, fold, peek = { s, e }?, saved }
local state = {}

--- Rows to fold for a row -> layer map (rows absent from `lines` are unrelated). Exposed for tests.
function M.fold_rows(lines, line_count, min_lines)
  local fold, start = {}, nil
  for row = 0, line_count do
    local hidden = row < line_count and lines[row] == nil
    if hidden and not start then
      start = row
    elseif not hidden and start then
      if row - start >= min_lines then
        for r = start, row - 1 do
          fold[r] = true
        end
      end
      start = nil
    end
  end
  return fold
end

--- 'foldexpr' for lensed windows (evaluated with the folded window current).
function M.foldexpr(lnum)
  local st = state[api.nvim_get_current_win()]
  return st and st.buf == api.nvim_get_current_buf() and st.fold[lnum - 1] and "1" or "0"
end

--- 'foldtext' for lensed windows.
function M.foldtext()
  local n = vim.v.foldend - vim.v.foldstart + 1
  return ("    ··· %d unrelated line%s"):format(n, n == 1 and "" or "s")
end

--- The folded gap (base fold run) around `row`: s, e — or nil.
local function gap_at(st, row)
  if not st.base[row] then
    return nil
  end
  local s, e = row, row
  while st.base[s - 1] do
    s = s - 1
  end
  while st.base[e + 1] do
    e = e + 1
  end
  return s, e
end

--- Recompute the effective folds (base minus the peeked gap) and refold if they changed.
local function sync(win, st)
  local fold = {}
  for row in pairs(st.base) do
    if not (st.peek and row >= st.peek[1] and row <= st.peek[2]) then
      fold[row] = true
    end
  end
  if st.fold and vim.deep_equal(st.fold, fold) then
    return
  end
  st.fold = fold
  api.nvim_win_call(win, function()
    vim.cmd("silent! normal! zx")
  end)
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
    st = { buf = buf, saved = saved }
    state[win] = st
    local wo = vim.wo[win]
    wo.foldmethod = "expr"
    wo.foldexpr = "v:lua.require'ocular.lens'.foldexpr(v:lnum)"
    wo.foldtext = "v:lua.require'ocular.lens'.foldtext()"
    wo.foldminlines = 0
    wo.foldenable = true
    wo.foldlevel = 0
  end
  st.base = M.fold_rows(lines, api.nvim_buf_line_count(buf), M.config.min_lines)
  if st.peek then
    local s, e = gap_at(st, st.peek[1])
    st.peek = s and { s, e } or nil
  end
  sync(win, st)
end

--- Lift the lens from `win`: original fold options, folds recomputed.
function M.restore(win)
  local st = state[win]
  state[win] = nil
  if not st or not api.nvim_win_is_valid(win) then
    return
  end
  for _, name in ipairs(OPTS) do
    vim.wo[win][name] = st.saved[name]
  end
  api.nvim_win_call(win, function()
    vim.cmd("silent! normal! zx")
  end)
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

--- Whether `row` is inside a folded gap (open or not).
function M.in_gap(win, row)
  local st = state[win]
  return st ~= nil and st.base[row] == true
end

--- Whether `row` is inside the gap currently peeked open.
function M.peeking(win, row)
  local st = state[win]
  return st ~= nil and st.peek ~= nil and row >= st.peek[1] and row <= st.peek[2]
end

--- Open the gap around `row` in place (closing any other peeked gap).
function M.peek(win, row)
  local st = state[win]
  if not st then
    return
  end
  local s, e = gap_at(st, row)
  if s then
    st.peek = { s, e }
    sync(win, st)
  end
end

--- Close the peeked gap again.
function M.unpeek(win)
  local st = state[win]
  if st and st.peek then
    st.peek = nil
    sync(win, st)
  end
end

--- First row of the next (dir = 1) or previous (dir = -1) gap from `row`, skipping the gap the
--- cursor is in. Nil when there is none.
function M.next_gap(win, row, dir)
  local st = state[win]
  if not st then
    return nil
  end
  local s, e = gap_at(st, row)
  local r = dir > 0 and (e or row) + 1 or (s or row) - 1
  local last = api.nvim_buf_line_count(st.buf) - 1
  while r >= 0 and r <= last do
    if st.base[r] then
      return (gap_at(st, r))
    end
    r = r + dir
  end
end

return M
