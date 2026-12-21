-- ocular.symbols: LSP document symbols flattened into nodes with byte positions, plus lookups.
local M = {}
local api = vim.api

-- SymbolKind groups (LSP spec numbering).
M.FUNC = { [6] = true, [9] = true, [12] = true } -- Method, Constructor, Function
M.TYPE = { [5] = true, [10] = true, [11] = true, [19] = true, [23] = true } -- Class, Enum, Interface, Object, Struct
M.NAMESPACE = { [1] = true, [2] = true, [3] = true, [4] = true } -- File, Module, Namespace, Package
-- Property, Field, Variable, Constant, EnumMember, Event: the data that gives a type its shape.
M.DATA = { [7] = true, [8] = true, [13] = true, [14] = true, [22] = true, [24] = true }

function M.line(buf, row)
  return api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
end

--- LSP position -> byte column.
function M.byte_col(buf, pos, enc)
  local text = M.line(buf, pos.line)
  local ok, col = pcall(vim.str_byteindex, text, enc, pos.character, false)
  return ok and col or math.min(pos.character, #text)
end

--- (row, byte col) -> LSP position.
function M.position(buf, row, col, enc)
  local ok, char = pcall(vim.str_utfindex, M.line(buf, row), enc, col, false)
  return { line = row, character = ok and char or col }
end

--- Per-buffer 'iskeyword' test for single characters (cached).
function M.is_kw_fn(buf)
  local cache = {}
  return function(ch)
    if cache[ch] == nil then
      cache[ch] = ch:byte() >= 128
        or api.nvim_buf_call(buf, function()
          return vim.fn.match(ch, [[\k]]) == 0
        end)
    end
    return cache[ch]
  end
end

--- Call fn(word, row, byte col) for every keyword run in rows [sr, er].
function M.words(buf, sr, er, fn)
  local is_kw = M.is_kw_fn(buf)
  for i, text in ipairs(api.nvim_buf_get_lines(buf, sr, er + 1, false)) do
    local start
    for j = 1, #text + 1 do
      local ch = text:sub(j, j)
      local kw = ch ~= "" and is_kw(ch)
      if kw and not start then
        start = j
      elseif not kw and start then
        fn(text:sub(start, j - 1), sr + i - 1, start - 1)
        start = nil
      end
    end
  end
end

--- Flatten DocumentSymbol[] or SymbolInformation[] into nodes:
--- { kind, name, sr, sc, er, ec, sel_row, sel_sc, sel_ec, parent } (byte columns). The name is the buffer text under the
--- selection range when that is one keyword, so it matches the identifiers that refer to it.
function M.flatten(buf, result, enc)
  local list = {}
  local is_kw = M.is_kw_fn(buf)
  local function name_of(sym, row, sc, ec)
    local text = row and M.line(buf, row):sub(sc + 1, ec) or ""
    local ok = #text > 0
    for ch in text:gmatch(".") do
      ok = ok and is_kw(ch)
    end
    if ok then
      return text
    end
    local last
    for word in sym.name:gmatch("[%w_]+") do
      last = word
    end
    return last or sym.name
  end
  local function add(sym, parent)
    local range = sym.range or sym.location.range
    local sel = sym.selectionRange or range
    local single = sel.start.line == sel["end"].line
    local sc = M.byte_col(buf, sel.start, enc)
    local ec = single and M.byte_col(buf, sel["end"], enc) or nil
    local node = {
      kind = sym.kind,
      sr = range.start.line,
      sc = M.byte_col(buf, range.start, enc),
      er = range["end"].line,
      ec = M.byte_col(buf, range["end"], enc),
      sel_row = sel.start.line,
      sel_sc = sc,
      sel_ec = ec,
      parent = parent,
    }
    node.name = name_of(sym, single and sel.start.line or nil, sc, ec or sc)
    list[#list + 1] = node
    for _, child in ipairs(sym.children or {}) do
      add(child, node)
    end
  end
  for _, sym in ipairs(result or {}) do
    add(sym, nil)
  end
  if result and result[1] and result[1].location then
    -- SymbolInformation is flat: rebuild nesting from containment.
    for _, node in ipairs(list) do
      for _, other in ipairs(list) do
        local size = other.er - other.sr
        if
          other ~= node
          and other.sr <= node.sr
          and other.er >= node.er
          and size > node.er - node.sr
          and (not node.parent or size < node.parent.er - node.parent.sr)
        then
          node.parent = other
        end
      end
    end
  end
  return list
end

local function depth(node)
  local d = 0
  while node.parent do
    d, node = d + 1, node.parent
  end
  return d
end

function M.contains(outer, inner)
  return outer.sr <= inner.sr and outer.er >= inner.er
end

--- Either node contains the other (same scope chain).
function M.nested(a, b)
  return M.contains(a, b) or M.contains(b, a)
end

--- Whether (row, col) lies inside `node`'s range (columns only matter on its first/last row).
local function at(node, row, col)
  return (row > node.sr or col >= (node.sc or 0)) and (row < node.er or col < (node.ec or math.huge))
end

--- The anchor for (row, col): the deepest function around the row, else the deepest other
--- non-namespace symbol (a field or enum value anchors itself, not its whole type). Several
--- deepest symbols on one row (`enum E { A, B }`) are told apart by `col`; on none of them, a
--- header row they share picks their parent.
function M.pick_anchor(list, row, col)
  local func, deep, d = nil, {}, -1
  for _, node in ipairs(list) do
    if node.sr <= row and row <= node.er and not M.NAMESPACE[node.kind] then
      local nd = depth(node)
      if M.FUNC[node.kind] then
        if not func or nd > depth(func) then
          func = node
        end
      elseif nd > d then
        deep, d = { node }, nd
      elseif nd == d then
        deep[#deep + 1] = node
      end
    end
  end
  if func or not deep[1] then
    return func
  end
  if col then
    for _, node in ipairs(deep) do
      if at(node, row, col) then
        return node
      end
    end
    local parent = deep[1].parent
    if parent and parent.sel_row == row and not M.NAMESPACE[parent.kind] then
      return parent
    end
  end
  return deep[1]
end

local inner_rows = setmetatable({}, { __mode = "k" }) ---@type table<table, table>

--- `pick_anchor` without a column, from a per-list row table (for many lookups per update).
function M.innermost(list, row)
  local t = inner_rows[list]
  if not t then
    -- Paint shallow to deep (first in list painted last among equals), functions and the rest
    -- separately, so each row ends up with pick_anchor's answer.
    local nodes = {}
    for i, node in ipairs(list) do
      if not M.NAMESPACE[node.kind] then
        nodes[#nodes + 1] = { node, i, depth(node) }
      end
    end
    table.sort(nodes, function(a, b)
      if a[3] ~= b[3] then
        return a[3] < b[3]
      end
      return a[2] > b[2]
    end)
    t = { func = {}, other = {} }
    for _, n in ipairs(nodes) do
      local into = M.FUNC[n[1].kind] and t.func or t.other
      for r = n[1].sr, n[1].er do
        into[r] = n[1]
      end
    end
    inner_rows[list] = t
  end
  return t.func[row] or t.other[row]
end

local kids = setmetatable({}, { __mode = "k" }) ---@type table<table, table<table, table[]>>

--- Direct children of `node` in list order.
function M.children(list, node)
  local map = kids[list]
  if not map then
    map = {}
    for _, n in ipairs(list) do
      if n.parent then
        map[n.parent] = map[n.parent] or {}
        table.insert(map[n.parent], n)
      end
    end
    kids[list] = map
  end
  return map[node] or {}
end

-- Lookup tables built lazily per symbol list (lists are replaced, never mutated), so queries stay
-- cheap on files with thousands of symbols.
local by_sel_row = setmetatable({}, { __mode = "k" }) ---@type table<table, table<integer, table[]>>
local scope_rows = setmetatable({}, { __mode = "k" }) ---@type table<table, table<integer, table>>

--- The symbol whose name sits at (row, col), if any.
function M.declared_at(list, row, col)
  local rows = by_sel_row[list]
  if not rows then
    rows = {}
    for _, node in ipairs(list) do
      local at = rows[node.sel_row] or {}
      rows[node.sel_row] = at
      at[#at + 1] = node
    end
    by_sel_row[list] = rows
  end
  for _, node in ipairs(rows[row] or {}) do
    if col >= node.sel_sc and col <= (node.sel_ec or math.huge) then
      return node
    end
  end
end

--- Smallest function or type around `row` (the first in list order among equals).
function M.scope_at(list, row)
  local rows = scope_rows[list]
  if not rows then
    -- Paint each scope's rows, largest first, so the smallest one around a row wins.
    local scopes = {}
    for i, node in ipairs(list) do
      if M.FUNC[node.kind] or M.TYPE[node.kind] then
        scopes[#scopes + 1] = { node, i }
      end
    end
    table.sort(scopes, function(a, b)
      local sa, sb = a[1].er - a[1].sr, b[1].er - b[1].sr
      if sa ~= sb then
        return sa > sb
      end
      return a[2] > b[2]
    end)
    rows = {}
    for _, s in ipairs(scopes) do
      for r = s[1].sr, s[1].er do
        rows[r] = s[1]
      end
    end
    scope_rows[list] = rows
  end
  return rows[row]
end

return M
