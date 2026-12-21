-- ocular.index: a per-buffer reference index built in the background from LSP answers.
--
-- Every identifier whose text matches a document symbol's name is an occurrence. Each occurrence is
-- resolved once with textDocument/definition; the answer (an in-file definition position, or
-- `false`) is stored, so relations are exact (never guessed from names) and queries are instant.
--
-- Occurrences and definition sites are extmarks, so they follow edits. Edited lines leave a dirty
-- mark; when the next symbol list arrives, the function/type around each dirty mark is rescanned
-- and its occurrences re-resolved (old answers stay in use until the new ones arrive).
--
-- Requests are staggered: at most `per_tick` background lookups every `interval` ms, only after the
-- user has been idle for `idle_ms`, nearest the cursor first. Urgent lookups (what the current
-- anchor needs) skip the idle wait.
--
-- `ix.gen` counts changes to the symbols and answers, so callers can cache what they derive.
local S = require("ocular.symbols")
local M = {}

M.config = {
  idle_ms = 300, -- background lookups wait for this much input silence
  interval = 25, -- ms between scheduler ticks
  per_tick = 4, -- background lookups started per tick (still capped by max_inflight)
  max_inflight = 4, -- concurrent definition requests across all buffers
  retries = 2, -- per occurrence, on LSP errors
}

local api, lsp, uv = vim.api, vim.lsp, vim.uv
local ns_occ = api.nvim_create_namespace("ocular.occurrence")
local ns_def = api.nvim_create_namespace("ocular.definition")
local ns_dirty = api.nvim_create_namespace("ocular.dirty")
local indexes = {} ---@type table<integer, table>
local inflight = 0
local last_activity = 0
local timer = assert(uv.new_timer())
local running = false

--- Called with a buffer number whenever that buffer's index answers change.
M.on_change = function(_) end

local function client(buf, method)
  return lsp.get_clients({ bufnr = buf, method = method })[1]
end

function M.touch()
  last_activity = uv.now()
end

local function idle()
  return uv.now() - last_activity >= M.config.idle_ms
end

local pump

--- Called when the scheduler wakes up with work to do (ocular animates its status then).
M.on_busy = function() end

local function start()
  if not running then
    running = true
    timer:start(0, M.config.interval, vim.schedule_wrap(pump))
    M.on_busy()
  end
end

-- ── Occurrences ─────────────────────────────────────────────────────────────

local function forget(ix, id)
  local o = ix.occ[id]
  if o then
    ix.occ[id] = nil
    local set = ix.by_word[o.word]
    if set then
      set[id] = nil
    end
  end
  pcall(api.nvim_buf_del_extmark, ix.buf, ns_occ, id)
end

local function enqueue(ix, id, urgent)
  local o = ix.occ[id]
  if not o or o.queued == "urgent" or (o.queued == "bg" and not urgent) then
    return
  end
  o.queued = urgent and "urgent" or "bg"
  table.insert(urgent and ix.urgent or ix.queue, id)
  start()
end

--- Register occurrences in rows [sr, er]. With `only` (a name set), just add occurrences of those
--- names; otherwise also re-queue existing ones as stale and drop marks that no longer match.
local function scan(ix, sr, er, only)
  local buf = ix.buf
  local existing = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns_occ, { sr, 0 }, { er, -1 }, {})) do
    existing[m[2] .. ":" .. m[3]] = m[1]
  end
  local seen = {}
  S.words(buf, sr, er, function(word, row, col)
    if (only and not only[word]) or not ix.names[word] or ix.decl[row .. ":" .. col] then
      return
    end
    local id = existing[row .. ":" .. col]
    local o = id and ix.occ[id]
    if o and o.word == word then
      seen[id] = true
      if not only then
        o.stale = true
        enqueue(ix, id)
      end
      return
    end
    if id then
      forget(ix, id)
    end
    id = api.nvim_buf_set_extmark(buf, ns_occ, row, col, { end_col = col + #word, invalidate = true })
    ix.occ[id] = { word = word, row = row }
    ix.by_word[word] = ix.by_word[word] or {}
    ix.by_word[word][id] = true
    seen[id] = true
    enqueue(ix, id)
  end)
  if not only then
    for _, id in pairs(existing) do
      if not seen[id] then
        forget(ix, id)
      end
    end
  end
end

local function cursor_row(buf)
  local win = api.nvim_get_current_win()
  return api.nvim_win_get_buf(win) == buf and api.nvim_win_get_cursor(win)[1] - 1 or 0
end

local function apply_symbols(ix, list, tick)
  local buf = ix.buf
  local first = ix.list == nil
  local names, decl, added = {}, {}, {}
  for _, node in ipairs(list) do
    names[node.name] = true
    decl[node.sel_row .. ":" .. node.sel_sc] = true
    if not first and not ix.names[node.name] then
      added[node.name] = true
    end
  end
  ix.list, ix.names, ix.decl, ix.tick = list, names, decl, tick
  if first then
    scan(ix, 0, api.nvim_buf_line_count(buf) - 1)
  else
    for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns_dirty, 0, -1, { details = true })) do
      local sr, er = m[2], math.max(m[2], m[4].end_row or m[2])
      local scope = S.scope_at(list, sr)
      if scope and scope.er >= er then
        sr, er = scope.sr, scope.er
      end
      scan(ix, sr, math.min(er, api.nvim_buf_line_count(buf) - 1))
    end
    if next(added) then
      scan(ix, 0, api.nvim_buf_line_count(buf) - 1, added)
    end
  end
  api.nvim_buf_clear_namespace(buf, ns_dirty, 0, -1)
  -- Nearest the cursor first.
  local row = cursor_row(buf)
  local queue = {}
  for _, id in ipairs(ix.queue) do
    local o = ix.occ[id]
    if o and o.queued == "bg" then
      queue[#queue + 1] = id
    end
  end
  table.sort(queue, function(a, b)
    return math.abs(ix.occ[a].row - row) < math.abs(ix.occ[b].row - row)
  end)
  ix.queue = queue
  ix.gen = ix.gen + 1
  M.on_change(buf)
end

local function refresh_symbols(ix)
  local buf = ix.buf
  local tick = api.nvim_buf_get_changedtick(buf)
  if ix.tick == tick or ix.sym_pending == tick or ix.sym_failed == tick then
    return
  end
  local c = client(buf, "textDocument/documentSymbol")
  if not c then
    return
  end
  ix.sym_pending = tick
  c:request("textDocument/documentSymbol", { textDocument = { uri = vim.uri_from_bufnr(buf) } }, function(err, result)
    if ix.sym_pending == tick then
      ix.sym_pending = nil
    end
    if indexes[buf] ~= ix or not api.nvim_buf_is_valid(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then
      return
    end
    if err then
      ix.sym_failed = tick
      return
    end
    apply_symbols(ix, S.flatten(buf, result, c.offset_encoding), tick)
  end, buf)
end

-- ── Resolving ───────────────────────────────────────────────────────────────

local function locations(result)
  if not result then
    return {}
  end
  if result.uri or result.targetUri then
    result = { result }
  end
  local out = {}
  for _, loc in ipairs(result) do
    out[#out + 1] = { uri = loc.uri or loc.targetUri, range = loc.targetSelectionRange or loc.range or loc.targetRange }
  end
  return out
end

local function def_mark(buf, row, col)
  local hit = api.nvim_buf_get_extmarks(buf, ns_def, { row, col }, { row, col }, { limit = 1 })[1]
  return hit and hit[1] or api.nvim_buf_set_extmark(buf, ns_def, row, col, {})
end

local function resolve(ix, id)
  local buf, o = ix.buf, ix.occ[id]
  local urgent = o.queued == "urgent"
  o.queued = nil
  local pos = api.nvim_buf_get_extmark_by_id(buf, ns_occ, id, { details = true })
  if not pos[1] or (pos[3] and pos[3].invalid) then
    return forget(ix, id)
  end
  local row, col = pos[1], pos[2]
  if S.line(buf, row):sub(col + 1, col + #o.word) ~= o.word then
    return forget(ix, id)
  end
  o.row = row
  local c = client(buf, "textDocument/definition")
  if not c then
    return
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  local uri = vim.uri_from_bufnr(buf)
  local params = { textDocument = { uri = uri }, position = S.position(buf, row, col, c.offset_encoding) }
  local function done()
    inflight = inflight - 1
    ix.inflight = ix.inflight - 1
  end
  inflight, ix.inflight = inflight + 1, ix.inflight + 1
  local sent = c:request("textDocument/definition", params, function(err, result)
    done()
    if indexes[buf] ~= ix or ix.occ[id] ~= o then
      return
    end
    if api.nvim_buf_get_changedtick(buf) ~= tick then
      return enqueue(ix, id, urgent) -- positions moved under the answer; ask again
    end
    if err then
      o.tries = (o.tries or 0) + 1
      if o.tries <= M.config.retries then
        enqueue(ix, id, urgent)
      end
      return
    end
    local target = false
    for _, loc in ipairs(locations(result)) do
      if loc.uri == uri then
        target = def_mark(buf, loc.range.start.line, S.byte_col(buf, loc.range.start, c.offset_encoding))
        break
      end
    end
    local changed = o.target ~= target
    o.target, o.stale, o.tries = target, nil, nil
    if changed then
      ix.gen = ix.gen + 1
      M.on_change(buf)
    end
  end, buf)
  if not sent then
    done()
  end
end

local function pop(ix, queue, kind)
  while #queue > 0 do
    local id = table.remove(queue, 1)
    local o = ix.occ[id]
    if o and o.queued == kind then
      return id
    end
  end
end

pump = function()
  local is_idle = idle()
  local busy = false
  local current = api.nvim_get_current_buf()
  local order = { current }
  for buf in pairs(indexes) do
    if buf ~= current then
      order[#order + 1] = buf
    end
  end
  local started = 0
  for _, buf in ipairs(order) do
    local ix = indexes[buf]
    if ix and not api.nvim_buf_is_valid(buf) then
      indexes[buf] = nil
    elseif ix then
      local tick = api.nvim_buf_get_changedtick(buf)
      if ix.tick ~= tick and (is_idle or not ix.list) then
        refresh_symbols(ix)
      end
      while inflight < M.config.max_inflight do
        local id = pop(ix, ix.urgent, "urgent")
        if not id and is_idle and started < M.config.per_tick then
          id = pop(ix, ix.queue, "bg")
          started = started + (id and 1 or 0)
        end
        if not id then
          break
        end
        resolve(ix, id)
      end
      busy = busy or #ix.urgent > 0 or #ix.queue > 0 or ix.inflight > 0 or (ix.tick ~= tick and ix.sym_failed ~= tick)
    end
  end
  if not busy then
    timer:stop()
    running = false
  end
end

-- ── Public ──────────────────────────────────────────────────────────────────

--- The index for `buf`, creating it (and starting the background build) if an LSP client can
--- provide document symbols. Returns nil otherwise.
function M.ensure(buf)
  local ix = indexes[buf]
  if ix then
    return ix
  end
  if not client(buf, "textDocument/documentSymbol") then
    return nil
  end
  ix = { buf = buf, names = {}, decl = {}, occ = {}, by_word = {}, queue = {}, urgent = {}, inflight = 0, gen = 0 }
  indexes[buf] = ix
  api.nvim_buf_attach(buf, false, {
    on_lines = function(_, b, _, first, _, new_last)
      if indexes[b] ~= ix then
        return true
      end
      pcall(api.nvim_buf_set_extmark, b, ns_dirty, first, 0, { end_row = new_last, end_col = 0, strict = false })
      start()
    end,
    on_reload = function(_, b)
      M.drop(b)
    end,
    on_detach = function(_, b)
      M.drop(b)
    end,
  })
  start()
  return ix
end

function M.drop(buf)
  if indexes[buf] then
    indexes[buf] = nil
    for _, ns in ipairs({ ns_occ, ns_def, ns_dirty }) do
      pcall(api.nvim_buf_clear_namespace, buf, ns, 0, -1)
    end
  end
end

--- The symbol occurrence `o` resolves to, or nil (unresolved, external, or no longer matching).
function M.target(ix, o)
  if not o.target or not ix.list then
    return nil
  end
  local p = api.nvim_buf_get_extmark_by_id(ix.buf, ns_def, o.target, {})
  if not p[1] then
    return nil
  end
  local node = S.declared_at(ix.list, p[1], p[2])
  return node and node.name == o.word and node or nil
end

--- Occurrences in rows [sr, er]: list of { id, row, occ }.
function M.occurrences(ix, sr, er)
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(ix.buf, ns_occ, { sr, 0 }, { er, -1 }, {})) do
    local o = ix.occ[m[1]]
    if o then
      out[#out + 1] = { id = m[1], row = m[2], occ = o }
    end
  end
  return out
end

--- Occurrences of `word` anywhere: list of { id, row, occ }.
function M.named(ix, word)
  local out = {}
  for id in pairs(ix.by_word[word] or {}) do
    local p = api.nvim_buf_get_extmark_by_id(ix.buf, ns_occ, id, {})
    if p[1] then
      out[#out + 1] = { id = id, row = p[1], occ = ix.occ[id] }
    end
  end
  return out
end

--- Move unresolved or stale occurrences to the front of the line.
function M.prioritize(ix, hits)
  for _, h in ipairs(hits) do
    if h.occ.target == nil or h.occ.stale then
      enqueue(ix, h.id, true)
    end
  end
end

--- { occurrences, resolved, queued, inflight } for `buf` (tests, status).
function M.stats(buf)
  local ix = indexes[buf]
  if not ix then
    return nil
  end
  local total, resolved, known, stale, queued = 0, 0, 0, 0, 0
  for _, o in pairs(ix.occ) do
    total = total + 1
    known = known + (o.target ~= nil and 1 or 0) -- answered at least once
    stale = stale + (o.stale and 1 or 0)
    resolved = resolved + (o.target ~= nil and not o.stale and 1 or 0)
    queued = queued + (o.queued and 1 or 0)
  end
  return {
    occurrences = total,
    resolved = resolved,
    known = known, -- first-pass progress: known / occurrences
    stale = stale, -- answers being re-checked after edits
    queued = queued,
    inflight = ix.inflight,
    ready = ix.list ~= nil,
    symbols_stale = ix.list ~= nil and ix.tick ~= api.nvim_buf_get_changedtick(buf),
  }
end

return M
