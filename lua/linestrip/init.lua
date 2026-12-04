-- linestrip: a line-length strip at column `limit + 1`.
--
-- Every visible line shorter than the limit gets one cell in empty space at column `limit + 1`,
-- coloured by how long the lines around it are (a triangular sliding-window average, so the strip
-- forms a smooth gradient that doesn't depend on the cursor). Lines that reach or exceed column
-- `limit + 1` (including inline or EOL virtual text) are left untouched so the strip never draws
-- on top of characters. Purely visual: no textwidth, no wrapping, no warnings.
--
-- Colours come from four highlight groups, interpolated into `steps` shades:
--   LineStripFaint   ratio 0    (empty and short lines; always visible)
--   LineStripNeutral ratio 0.5  (half the limit)
--   LineStripNear    ratio 1    (at the limit)
--   LineStripOver    lines past the limit
-- The colorscheme may define them (groove does); otherwise defaults are derived from Normal and
-- Special. Shades are mixed in OKLab, so equal steps look equally different (no muddy midpoints).
-- Lines past the limit also get a SatelliteLineLength mark in the scrollbar (linestrip.satellite).
local M = {}

M.config = {
  limit = 100,
  radius = 4, -- smoothing window: this many lines above and below
  max_ratio = 1.25, -- cap a single long line's weight in the average
  steps = 33, -- odd, so one shade sits exactly at the neutral midpoint
  priority = 10, -- low, so syntax foregrounds, search and selection stay on top
}

local api = vim.api
local ns = api.nvim_create_namespace("linestrip")
local enabled = true
local step_groups = {} ---@type string[]
local frames = {} ---@type table<integer, table> per-window state for the current redraw

-- ── Colours ─────────────────────────────────────────────────────────────────

local function to_linear(c)
  c = c / 255
  return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
end

local function to_srgb(c)
  c = c <= 0.0031308 and 12.92 * c or 1.055 * c ^ (1 / 2.4) - 0.055
  return math.max(0, math.min(255, math.floor(c * 255 + 0.5)))
end

local function cbrt(x)
  return x < 0 and -((-x) ^ (1 / 3)) or x ^ (1 / 3)
end

--- 0xRRGGBB -> OKLab {L, a, b}
local function oklab(n)
  local r = to_linear(math.floor(n / 65536) % 256)
  local g = to_linear(math.floor(n / 256) % 256)
  local b = to_linear(n % 256)
  local l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
  local m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
  local s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
  return {
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  }
end

--- OKLab {L, a, b} -> 0xRRGGBB
local function from_oklab(c)
  local l = (c[1] + 0.3963377774 * c[2] + 0.2158037573 * c[3]) ^ 3
  local m = (c[1] - 0.1055613458 * c[2] - 0.0638541728 * c[3]) ^ 3
  local s = (c[1] - 0.0894841775 * c[2] - 1.2914855480 * c[3]) ^ 3
  local r = to_srgb(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s)
  local g = to_srgb(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s)
  local b = to_srgb(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
  return (r * 256 + g) * 256 + b
end

--- Mix two 0xRRGGBB colours in OKLab; `t` = 0 gives `a`, 1 gives `b`. Exposed for tests.
local function mix(a, b, t)
  local x, y = oklab(a), oklab(b)
  return from_oklab({ x[1] + (y[1] - x[1]) * t, x[2] + (y[2] - x[2]) * t, x[3] + (y[3] - x[3]) * t })
end
M.mix = mix

local function attr(name, key)
  local ok, h = pcall(api.nvim_get_hl, 0, { name = name, link = false, create = false })
  return ok and h[key] or nil
end

-- Fallbacks for colorschemes that don't define the LineStrip* groups.
local function define_defaults()
  local bg = attr("Normal", "bg") or 0x1e1e1e
  local fg = attr("Normal", "fg") or 0xd0d0d0
  local accent = attr("Special", "fg") or 0xff9645
  local defaults = {
    LineStripFaint = { bg = mix(bg, fg, 0.025) },
    LineStripNeutral = { bg = mix(bg, fg, 0.07) },
    LineStripNear = { bg = mix(bg, accent, 0.16) },
    LineStripOver = { bg = mix(bg, accent, 0.26) },
    SatelliteLineLength = { fg = accent },
  }
  for name, spec in pairs(defaults) do
    spec.default = true
    api.nvim_set_hl(0, name, spec)
  end
end

local function build_steps()
  define_defaults()
  local faint = attr("LineStripFaint", "bg")
  local neutral = attr("LineStripNeutral", "bg")
  local near = attr("LineStripNear", "bg")
  local n = M.config.steps
  step_groups = {}
  for i = 1, n do
    local t = (i - 1) / (n - 1) -- 0 .. 1
    local bg = t <= 0.5 and mix(faint, neutral, t / 0.5) or mix(neutral, near, (t - 0.5) / 0.5)
    local name = "LineStripStep" .. i
    api.nvim_set_hl(0, name, { bg = bg })
    step_groups[i] = name
  end
end

-- ── Measuring ───────────────────────────────────────────────────────────────

--- Display width of `line`, expanding tabs with the buffer's own tabstop (the current window may
--- show a different buffer while we redraw this one, so strdisplaywidth() would be wrong).
local function width(line, tabstop)
  if not line:find("\t", 1, true) then
    return api.nvim_strwidth(line)
  end
  local col = 0
  for seg, tab in line:gmatch("([^\t]*)(\t?)") do
    col = col + api.nvim_strwidth(seg)
    if tab ~= "" then
      col = col + tabstop - col % tabstop
    end
  end
  return col
end
M.width = width

--- Triangular-weighted average of `ratio(row)` over `row ± radius`, ignoring rows outside
--- `0 .. last`. Exposed for tests.
function M.smooth(ratio, row, last, radius)
  local sum, weights = 0, 0
  for k = -radius, radius do
    local r = row + k
    if r >= 0 and r <= last then
      local w = radius + 1 - math.abs(k)
      sum = sum + w * ratio(r)
      weights = weights + w
    end
  end
  return weights > 0 and sum / weights or 0
end

--- Highlight group for a smoothed ratio. Exposed for tests.
function M.group_for(ratio)
  local n = #step_groups
  local t = math.max(0, math.min(1, ratio))
  return step_groups[math.floor(t * (n - 1) + 0.5) + 1]
end

-- ── Drawing ─────────────────────────────────────────────────────────────────

local function eligible(winid, bufnr)
  return enabled
    and vim.bo[bufnr].buftype == ""
    and api.nvim_win_get_config(winid).relative == ""
    and not vim.wo[winid].diff
end

local function on_win(_, winid, bufnr)
  frames[winid] = nil
  if not eligible(winid, bufnr) then
    return false
  end
  local info = vim.fn.getwininfo(winid)[1]
  local col = M.config.limit - info.leftcol -- 0-based window column of `limit + 1`
  if col < 0 or col >= info.width - info.textoff then
    return false
  end
  local tabstop = vim.bo[bufnr].tabstop
  local limit, cap = M.config.limit, M.config.max_ratio
  local widths = {}
  local frame = { col = col, last = api.nvim_buf_line_count(bufnr) - 1 }
  function frame.width(row)
    local w = widths[row]
    if not w then
      w = width(api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or "", tabstop)
      widths[row] = w
    end
    return w
  end
  function frame.ratio(row)
    return math.min(frame.width(row) / limit, cap)
  end
  frames[winid] = frame
end

local function virt_text_width(chunks)
  local w = 0
  for _, chunk in ipairs(chunks) do
    w = w + api.nvim_strwidth(chunk[1])
  end
  return w
end

--- Extra display cells added on `row` by inline or EOL virtual text from other namespaces.
local function extra_virt_width(bufnr, row)
  local marks = api.nvim_buf_get_extmarks(bufnr, -1, { row, 0 }, { row, -1 }, {
    details = true,
    type = "virt_text",
  })
  local extra = 0
  for _, mark in ipairs(marks) do
    local d = mark[4]
    if d and d.ns_id ~= ns and d.virt_text then
      local pos = d.virt_text_pos
      if pos == "inline" or pos == "eol" or pos == "eol_right_align" then
        extra = extra + virt_text_width(d.virt_text)
      end
    end
  end
  return extra
end

local function on_line(_, winid, bufnr, row)
  local frame = frames[winid]
  if not frame then
    return
  end
  local limit = M.config.limit
  local w = frame.width(row)
  if w > limit or (w + extra_virt_width(bufnr, row)) > limit then
    return
  end
  local ratio = M.smooth(frame.ratio, row, frame.last, M.config.radius)
  api.nvim_buf_set_extmark(bufnr, ns, row, 0, {
    virt_text = { { " ", M.group_for(ratio) } },
    virt_text_win_col = frame.col,
    virt_text_hide = true,
    priority = M.config.priority,
    ephemeral = true,
  })
end

-- ── Public API ──────────────────────────────────────────────────────────────

--- Rows (0-based) of `bufnr` wider than the limit. Used by the satellite handler.
function M.long_rows(bufnr)
  local tabstop = vim.bo[bufnr].tabstop
  local rows = {}
  for i, line in ipairs(api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
    -- Without tabs a line is never wider than its byte length, so most lines skip measuring.
    local maybe_long = #line > M.config.limit or line:find("\t", 1, true)
    if maybe_long and width(line, tabstop) > M.config.limit then
      rows[#rows + 1] = i - 1
    end
  end
  return rows
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(value)
  enabled = value
  vim.cmd("redraw!")
  if package.loaded["satellite.view"] then
    require("satellite.view").schedule_refresh()
  end
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  build_steps()
  api.nvim_create_autocmd("ColorScheme", {
    group = api.nvim_create_augroup("linestrip", { clear = true }),
    callback = build_steps,
  })
  api.nvim_set_decoration_provider(ns, { on_win = on_win, on_line = on_line })
end

return M
