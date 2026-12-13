-- diagbox: rectangular inline diagnostic boxes (in the spirit of tiny-inline-diagnostic's "simple"
-- preset), drawn by a vim.diagnostic handler so enable/disable, severity filters and namespaces
-- behave like the built-in virtual_text.
--
-- Cursor line: every diagnostic on the line is drawn as a stacked box to the right of the code:
--
--     local x = foo(bar)     [E] Undefined global `foo`.   lua_ls · undefined-global
--     return x               [W] Unused local `x`.
--
-- Each box is a solid icon cell followed by a tinted message cell, padded so all rows share one
-- width. Continuation rows are overlaid on the following lines at a fixed window column chosen to
-- the right of all covered code, so the box never hides code and never shifts the layout. When
-- that doesn't fit (narrow window, long lines, folds, soft-wrapped lines) the box drops below the
-- cursor line as virtual lines instead.
--
-- Other lines: a small chip with the highest severity icon (and a count when there are several).
-- The box is hidden in insert mode (diagnostics are stale there anyway).
--
-- Highlights (the colorscheme may define them; defaults are derived from Diagnostic* and Normal):
--   DiagBox{Error,Warn,Info,Hint}      message cell and chips (severity fg on a tinted bg)
--   DiagBox{...}Icon                   icon cell (solid severity bg)
--   DiagBox{...}Meta                   source · code suffix (muted, on the tinted bg)
local M = {}

local api = vim.api
local sev = vim.diagnostic.severity
local NAMES = { "Error", "Warn", "Info", "Hint" }

M.config = {
  -- Nerd Font glyphs (nf-fa-times_circle, exclamation_triangle, info_circle, lightbulb_o).
  icons = { [sev.ERROR] = "\239\129\151", [sev.WARN] = "\239\129\177", [sev.INFO] = "\239\129\154", [sev.HINT] = "\239\131\171" },
  gap = 3, -- columns between the code and the box
  min_width = 24, -- smallest message width worth drawing to the right; otherwise go below
  max_width = 80, -- message cell width cap (text wraps inside it)
  max_items = 5, -- diagnostics per box stack; the rest are summarised in a "+N more" row
  chips = true, -- icon chips on lines other than the cursor line
  priority = 2048,
}

local ns_box = api.nvim_create_namespace("diagbox.box")
local ns_chip = api.nvim_create_namespace("diagbox.chip")
local store = {} ---@type table<integer, table<integer, vim.Diagnostic[]>> bufnr -> namespace -> diagnostics
local cursor_row = {} ---@type table<integer, integer|false> bufnr -> row the box was last drawn for

-- ── Highlights ──────────────────────────────────────────────────────────────

local function blend(fg, bg, alpha)
  local function ch(n, shift)
    return math.floor(n / shift) % 256
  end
  local out = 0
  for _, shift in ipairs({ 65536, 256, 1 }) do
    out = out + math.floor(ch(fg, shift) * alpha + ch(bg, shift) * (1 - alpha) + 0.5) * shift
  end
  return out
end
M.blend = blend

function M.set_default_highlights()
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
  local bg = normal.bg or (vim.o.background == "light" and 0xffffff or 0x1e1e1e)
  for _, name in ipairs(NAMES) do
    local fg = api.nvim_get_hl(0, { name = "Diagnostic" .. name, link = false }).fg or 0xff0000
    local tint = blend(fg, bg, 0.18)
    api.nvim_set_hl(0, "DiagBox" .. name, { fg = fg, bg = tint, default = true })
    api.nvim_set_hl(0, "DiagBox" .. name .. "Icon", { fg = bg, bg = fg, bold = true, default = true })
    api.nvim_set_hl(0, "DiagBox" .. name .. "Meta", { fg = blend(fg, tint, 0.6), bg = tint, italic = true, default = true })
  end
end

-- ── Text layout (pure) ──────────────────────────────────────────────────────

local width = api.nvim_strwidth

--- Wrap `text` to `max` display cells: honours newlines, breaks on spaces, hard-splits long words.
---@return string[]
function M.wrap(text, max)
  local rows = {}
  for para in (text .. "\n"):gmatch("(.-)\r?\n") do
    para = para:gsub("%s+$", "")
    local row = ""
    for word in para:gmatch("%S+") do
      while width(word) > max do
        if row ~= "" then
          rows[#rows + 1], row = row, ""
        end
        local cut = vim.fn.strcharpart(word, 0, max)
        rows[#rows + 1], word = cut, word:sub(#cut + 1)
      end
      if row == "" then
        row = word
      elseif width(row) + 1 + width(word) <= max then
        row = row .. " " .. word
      else
        rows[#rows + 1], row = row, word
      end
    end
    if row ~= "" or para == "" then
      rows[#rows + 1] = row
    end
  end
  while #rows > 1 and rows[#rows] == "" do
    rows[#rows] = nil
  end
  return rows
end

local function meta(d, show_source)
  local parts = {}
  if show_source and d.source then
    parts[#parts + 1] = tostring(d.source):gsub("%.$", "")
  end
  if d.code ~= nil and d.code ~= "" then
    parts[#parts + 1] = tostring(d.code)
  end
  return table.concat(parts, " · ")
end

--- Build the box rows (lists of virt_text chunks) for `diags` with message cells `inner` wide.
--- Returns rows and the total display width of each row.
---@param diags vim.Diagnostic[]
---@param inner integer
---@param show_source boolean
function M.layout(diags, inner, show_source)
  local rows = {}
  local shown = math.min(#diags, M.config.max_items)
  for i = 1, shown do
    local d = diags[i]
    local name = NAMES[d.severity] or "Error"
    local hl, icon_hl, meta_hl = "DiagBox" .. name, "DiagBox" .. name .. "Icon", "DiagBox" .. name .. "Meta"
    local icon = M.config.icons[d.severity] or "●"
    local lines = M.wrap(d.message, inner)
    local suffix = meta(d, show_source)
    -- The suffix shares the last row when it fits, otherwise it gets a row of its own.
    local last = lines[#lines]
    local suffix_inline = suffix ~= "" and width(last) + 2 + width(suffix) <= inner
    if suffix ~= "" and not suffix_inline then
      local fitted = M.wrap(suffix, inner)
      for _, s in ipairs(fitted) do
        lines[#lines + 1] = { suffix = s }
      end
    end
    for r, line in ipairs(lines) do
      local cell = r == 1 and (" " .. icon .. " ") or (" " .. string.rep(" ", width(icon)) .. " ")
      local row = { { cell, icon_hl } }
      if type(line) == "table" then
        row[#row + 1] = { " " .. string.rep(" ", inner - width(line.suffix)), hl }
        row[#row + 1] = { line.suffix .. " ", meta_hl }
      elseif r == #lines and suffix_inline then
        row[#row + 1] = { " " .. line .. string.rep(" ", inner - width(line) - width(suffix)), hl }
        row[#row + 1] = { suffix .. " ", meta_hl }
      else
        row[#row + 1] = { " " .. line .. string.rep(" ", inner - width(line)) .. " ", hl }
      end
      rows[#rows + 1] = row
    end
  end
  if #diags > shown then
    local text = string.format("+%d more", #diags - shown)
    local name = NAMES[diags[shown + 1].severity] or "Error"
    local pad = string.rep(" ", width(M.config.icons[sev.ERROR]) + 2)
    rows[#rows + 1] = {
      { pad, "DiagBox" .. name .. "Icon" },
      { " " .. text .. string.rep(" ", inner - width(text)) .. " ", "DiagBox" .. name .. "Meta" },
    }
  end
  return rows, inner + width(M.config.icons[sev.ERROR]) + 4
end

--- Message cell width that fits every diagnostic without wrapping, capped at max_width.
function M.natural_width(diags, show_source)
  local w = 0
  for i = 1, math.min(#diags, M.config.max_items) do
    local d = diags[i]
    local s = meta(d, show_source)
    local msg = M.wrap(d.message, M.config.max_width)
    for r, line in ipairs(msg) do
      local lw = width(line)
      if r == #msg and s ~= "" then
        lw = lw + 2 + width(s)
      end
      w = math.max(w, lw)
    end
  end
  return math.max(math.min(w, M.config.max_width), 8)
end

-- ── Diagnostics per line ────────────────────────────────────────────────────

local cache = {} ---@type table<integer, table<integer, vim.Diagnostic[]>> bufnr -> row -> diagnostics

local function line_diagnostics(bufnr)
  if cache[bufnr] then
    return cache[bufnr]
  end
  local lines = {}
  for _, diags in pairs(store[bufnr] or {}) do
    for _, d in ipairs(diags) do
      local list = lines[d.lnum] or {}
      list[#list + 1] = d
      lines[d.lnum] = list
    end
  end
  cache[bufnr] = lines
  return lines
end

local function count_sources(bufnr)
  local seen, n = {}, 0
  for _, diags in pairs(store[bufnr] or {}) do
    for _, d in ipairs(diags) do
      if d.source and not seen[d.source] then
        seen[d.source], n = true, n + 1
      end
    end
  end
  return n
end

local function chip_chunks(diags)
  local top = diags[1].severity
  for _, d in ipairs(diags) do
    top = math.min(top, d.severity)
  end
  local name = NAMES[top] or "Error"
  local text = " " .. (M.config.icons[top] or "●") .. (#diags > 1 and (" " .. #diags) or "") .. " "
  return { { text, "DiagBox" .. name } }, width(text)
end

-- ── Rendering ───────────────────────────────────────────────────────────────

local function in_insert()
  return api.nvim_get_mode().mode:sub(1, 1) == "i"
end

local function render_chips(bufnr, skip_row)
  api.nvim_buf_clear_namespace(bufnr, ns_chip, 0, -1)
  if not M.config.chips then
    return
  end
  local last = api.nvim_buf_line_count(bufnr) - 1
  for row, diags in pairs(line_diagnostics(bufnr)) do
    if row ~= skip_row and row <= last then
      pcall(api.nvim_buf_set_extmark, bufnr, ns_chip, row, 0, {
        virt_text = (chip_chunks(diags)),
        virt_text_pos = "eol",
        hl_mode = "combine",
        priority = M.config.priority,
      })
    end
  end
end

--- Display width of buffer row `row` in `win` (tabs, inline virtual text), minus horizontal scroll.
local function row_width(win, row)
  return api.nvim_win_call(win, function()
    if vim.fn.foldclosed(row + 1) ~= -1 then
      return math.huge
    end
    return vim.fn.virtcol({ row + 1, "$" }) - 1 - vim.fn.winsaveview().leftcol
  end)
end

local function sort_for_cursor(diags, col)
  local sorted = vim.list_extend({}, diags)
  table.sort(sorted, function(a, b)
    local au = a.col <= col and col <= math.max(a.end_col or a.col, a.col) and (a.end_lnum or a.lnum) == a.lnum
    local bu = b.col <= col and col <= math.max(b.end_col or b.col, b.col) and (b.end_lnum or b.lnum) == b.lnum
    if au ~= bu then
      return au
    end
    if a.severity ~= b.severity then
      return a.severity < b.severity
    end
    return a.col < b.col
  end)
  return sorted
end

--- Plan where the box goes: returns { mode = "right"|"below", col, inner }.
--- Pure apart from `measure(row) -> width` (math.huge = unusable row) and the window geometry.
---@param opts { row: integer, last: integer, text_width: integer, natural: integer, gap: integer, min: integer, height: fun(inner: integer): integer, measure: fun(row: integer): number, chip: fun(row: integer): integer }
function M.plan(opts)
  local inner = opts.natural
  for _ = 1, 6 do
    local h = opts.height(inner)
    local right = 0
    for r = opts.row, math.min(opts.row + h - 1, opts.last) do
      local w = opts.measure(r)
      if w >= opts.text_width then
        right = math.huge
        break
      end
      right = math.max(right, w + (r ~= opts.row and opts.chip(r) or 0))
    end
    local col = right + opts.gap
    local frame = 4 + 1 -- icon cell (3 + icon) and trailing pad around the message
    local avail = opts.text_width - col - frame
    if avail >= inner then
      return { mode = "right", col = col, inner = inner }
    end
    if avail < opts.min or avail < 1 then
      break
    end
    inner = avail -- narrower box wraps taller; re-check the rows it now covers
  end
  return { mode = "below", inner = math.max(1, math.min(opts.natural, opts.text_width - 5)) }
end

local function render_box(bufnr, win, inserting)
  api.nvim_buf_clear_namespace(bufnr, ns_box, 0, -1)
  if inserting then
    return false
  end
  local cursor = api.nvim_win_get_cursor(win)
  local row = cursor[1] - 1
  local diags = line_diagnostics(bufnr)[row]
  if not diags then
    return false
  end
  diags = sort_for_cursor(diags, cursor[2])
  local show_source = count_sources(bufnr) > 1
  local info = vim.fn.getwininfo(win)[1]
  local text_width = info.width - info.textoff
  local last = api.nvim_buf_line_count(bufnr) - 1
  local lines = line_diagnostics(bufnr)
  local plan = M.plan({
    row = row,
    last = last,
    text_width = text_width,
    natural = M.natural_width(diags, show_source),
    gap = M.config.gap,
    min = M.config.min_width,
    height = function(inner)
      return #(M.layout(diags, inner, show_source))
    end,
    measure = function(r)
      return row_width(win, r)
    end,
    chip = function(r)
      return lines[r] and M.config.chips and select(2, chip_chunks(lines[r])) or 0
    end,
  })
  local rows = M.layout(diags, plan.inner, show_source)
  local mark = { hl_mode = "combine", priority = M.config.priority }

  if plan.mode == "right" then
    local overflow = {}
    for i, chunks in ipairs(rows) do
      local r = row + i - 1
      if r <= last then
        api.nvim_buf_set_extmark(bufnr, ns_box, r, 0, vim.tbl_extend("force", mark, {
          virt_text = chunks,
          virt_text_win_col = plan.col,
        }))
      else
        overflow[#overflow + 1] = vim.list_extend({ { string.rep(" ", plan.col) } }, chunks)
      end
    end
    if #overflow > 0 then
      api.nvim_buf_set_extmark(bufnr, ns_box, last, 0, vim.tbl_extend("force", mark, { virt_lines = overflow }))
    end
  else
    local indent = api.nvim_win_call(win, function()
      return vim.fn.indent(row + 1) - vim.fn.winsaveview().leftcol
    end)
    local _, total = M.layout(diags, plan.inner, show_source)
    local pad = string.rep(" ", math.max(0, math.min(indent, text_width - total)))
    local virt_lines = {}
    for _, chunks in ipairs(rows) do
      virt_lines[#virt_lines + 1] = vim.list_extend({ { pad } }, chunks)
    end
    api.nvim_buf_set_extmark(bufnr, ns_box, row, 0, vim.tbl_extend("force", mark, { virt_lines = virt_lines }))
  end
  return true
end

--- Redraw `bufnr` as seen from the current window (or just its chips when it isn't current).
---@param inserting? boolean override insert-mode detection (InsertEnter fires before the switch)
function M.refresh(bufnr, inserting)
  if inserting == nil then
    inserting = in_insert()
  end
  bufnr = bufnr or api.nvim_get_current_buf()
  if not api.nvim_buf_is_valid(bufnr) then
    return
  end
  local win = api.nvim_get_current_win()
  if api.nvim_win_get_buf(win) ~= bufnr or not store[bufnr] then
    api.nvim_buf_clear_namespace(bufnr, ns_box, 0, -1)
    cursor_row[bufnr] = false
    render_chips(bufnr)
    return
  end
  local drawn = render_box(bufnr, win, inserting)
  local row = drawn and api.nvim_win_get_cursor(win)[1] - 1 or false
  render_chips(bufnr, row or nil)
  cursor_row[bufnr] = row
end

-- ── vim.diagnostic handler ──────────────────────────────────────────────────

M.handler = {
  show = function(namespace, bufnr, diagnostics)
    bufnr = bufnr == 0 and api.nvim_get_current_buf() or bufnr
    if not api.nvim_buf_is_loaded(bufnr) then
      return
    end
    store[bufnr] = store[bufnr] or {}
    store[bufnr][namespace] = diagnostics
    cache[bufnr] = nil
    M.refresh(bufnr)
  end,
  hide = function(namespace, bufnr)
    bufnr = bufnr == 0 and api.nvim_get_current_buf() or bufnr
    cache[bufnr] = nil
    if store[bufnr] then
      store[bufnr][namespace] = nil
      if next(store[bufnr]) == nil then
        store[bufnr] = nil
      end
    end
    if api.nvim_buf_is_valid(bufnr) then
      M.refresh(bufnr)
    end
  end,
}

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  vim.diagnostic.handlers.diagbox = M.handler
  M.set_default_highlights()

  local group = api.nvim_create_augroup("diagbox", { clear = true })
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.set_default_highlights })
  api.nvim_create_autocmd({ "CursorMoved", "InsertEnter", "InsertLeave", "BufEnter", "WinEnter" }, {
    group = group,
    callback = function(ev)
      if not store[ev.buf] then
        return
      end
      -- Cheap path: same row as the drawn box, or moving between rows without diagnostics.
      if ev.event == "CursorMoved" then
        local row, prev = api.nvim_win_get_cursor(0)[1] - 1, cursor_row[ev.buf]
        if prev == row or (prev == false and not line_diagnostics(ev.buf)[row]) then
          return
        end
      end
      M.refresh(ev.buf, ev.event == "InsertEnter" or (ev.event ~= "InsertLeave" and nil))
    end,
  })
  api.nvim_create_autocmd({ "WinResized", "WinScrolled" }, {
    group = group,
    callback = function()
      local buf = api.nvim_get_current_buf()
      if store[buf] then
        M.refresh(buf)
      end
    end,
  })
  api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function(ev)
      if store[ev.buf] then
        api.nvim_buf_clear_namespace(ev.buf, ns_box, 0, -1)
        cursor_row[ev.buf] = false
        render_chips(ev.buf)
      end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      store[ev.buf], cursor_row[ev.buf], cache[ev.buf] = nil, nil, nil
    end,
  })
end

M.namespaces = { box = ns_box, chip = ns_chip }

return M
