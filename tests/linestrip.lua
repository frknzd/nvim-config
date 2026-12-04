-- Run: nvim --headless '+luafile tests/linestrip.lua' '+qa!'
require("lazy").load({ plugins = { "linestrip", "satellite.nvim" } })
local linestrip = require("linestrip")
local c = require("groove.palette")

local function bg(group)
  return vim.api.nvim_get_hl(0, { name = group, link = false }).bg
end
local function hex(color)
  return tonumber(color:sub(2), 16)
end

local ok, err = xpcall(function()
  assert(linestrip.config.limit == 100, "The limit is 100 for every file")

  -- Width: tabs expand with the buffer's tabstop.
  assert(linestrip.width("abc", 8) == 3)
  assert(linestrip.width("\tx", 8) == 9)
  assert(linestrip.width("ab\tx", 4) == 5)
  assert(linestrip.width("é€", 8) == 2, "Width counts cells, not bytes")

  -- Smoothing: a triangular window average that ignores rows outside the buffer.
  local ratios = { [0] = 0, 0, 1, 0, 0 }
  local function ratio(row)
    return ratios[row]
  end
  assert(linestrip.smooth(ratio, 2, 4, 0) == 1, "Radius 0 is the line itself")
  assert(math.abs(linestrip.smooth(ratio, 2, 4, 1) - 0.5) < 1e-9, "Weights 1-2-1 around a peak")
  assert(math.abs(linestrip.smooth(ratio, 1, 4, 1) - 0.25) < 1e-9, "Neighbours are warmed")
  assert(linestrip.smooth(ratio, 0, 4, 1) == 0, "Rows before the buffer are ignored")

  -- Gradient: faint at 0, neutral at half the limit, near at the limit, Groove colours.
  assert(bg(linestrip.group_for(0)) == hex(c.strip_faint), "Short lines get the faint strip")
  assert(bg(linestrip.group_for(0.5)) == hex(c.strip_neutral), "Half the limit is neutral")
  assert(bg(linestrip.group_for(1)) == hex(c.strip_near), "The limit gets the near colour")
  assert(bg(linestrip.group_for(2)) == hex(c.strip_near), "Ratios are clamped")
  assert(bg("LineStripOver") == hex(c.strip_over))

  -- OKLab mixing: the ends are exact and the shades never get darker as the ratio rises.
  assert(linestrip.mix(0x282828, 0xff9645, 0) == 0x282828)
  assert(linestrip.mix(0x282828, 0xff9645, 1) == 0xff9645)
  local function luma(n)
    return 0.2126 * math.floor(n / 65536) + 0.7152 * (math.floor(n / 256) % 256) + 0.0722 * (n % 256)
  end
  local previous = -1
  for i = 0, 20 do
    local l = luma(bg(linestrip.group_for(i / 20)))
    assert(l >= previous, "The gradient brightens monotonically")
    previous = l
  end
  assert(luma(bg("LineStripOver")) > previous, "Over the limit is the brightest shade")

  -- Long rows: only lines wider than 100 cells, tabs included.
  local buf = vim.api.nvim_create_buf(true, false)
  vim.bo[buf].tabstop = 8
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    string.rep("x", 100),
    string.rep("x", 101),
    string.rep("\t", 12) .. "x", -- 12 tabs = 96 cells + 1
    string.rep("\t", 12) .. "xxxxx", -- 12 tabs = 96 cells + 5
  })
  assert(vim.deep_equal(linestrip.long_rows(buf), { 1, 3 }), vim.inspect(linestrip.long_rows(buf)))

  -- Satellite: the handler is registered, orange, and marks the long rows.
  local handler
  for _, h in ipairs(require("satellite.handlers").handlers) do
    if h.name == "linelength" then
      handler = h
    end
  end
  assert(handler, "Register the linelength satellite handler")
  assert(vim.api.nvim_get_hl(0, { name = "SatelliteLineLength" }).fg == hex(c.orange))
  vim.api.nvim_set_current_buf(buf)
  local marks
  local function update()
    marks = nil
    require("satellite.async").run(function()
      marks = handler.update(buf, vim.api.nvim_get_current_win())
    end)
    vim.wait(1000, function()
      return marks ~= nil
    end)
  end
  update()
  assert(marks and #marks == 2, "One mark per long line: " .. vim.inspect(marks))
  assert(marks[1].highlight == "SatelliteLineLength")
  linestrip.set_enabled(false)
  update()
  assert(marks and #marks == 0, "No marks while the strip is toggled off")
  linestrip.set_enabled(true)

  -- Rendering: never draw on top of buffer characters or inline virtual text.
  vim.o.columns = 120
  local rbuf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(rbuf)
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn = "no"
  vim.wo.foldcolumn = "0"
  vim.wo.statuscolumn = ""
  vim.api.nvim_buf_set_lines(rbuf, 0, -1, false, {
    string.rep("a", 100) .. "Z" .. "bbbb", -- 105 chars: 'Z' at col 101
    string.rep("a", 95) .. "W", -- 96 chars + 10-char inline hint -> 'W' past col 101
    "short", -- 5 chars: strip should appear at col 101
  })
  local hint_ns = vim.api.nvim_create_namespace("test_hint")
  vim.api.nvim_buf_set_extmark(rbuf, hint_ns, 1, 90, {
    virt_text = { { ": SomeType", "Comment" } },
    virt_text_pos = "inline",
  })
  vim.cmd("redraw!")
  local win = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
  local r1, r2, r3 = win.winrow, win.winrow + 1, win.winrow + 2
  local c0 = win.wincol + win.textoff - 1
  assert(vim.fn.nr2char(vim.fn.screenchar(r1, c0 + 101)) == "Z", "Long line character must remain intact")
  assert(
    vim.fn.screenattr(r1, c0 + 101) == vim.fn.screenattr(r1, c0 + 100),
    "Long line must not get LineStripOver drawn on top of text"
  )
  local row2 = {}
  for col = 91, 106 do
    row2[#row2 + 1] = vim.fn.nr2char(vim.fn.screenchar(r2, c0 + col))
  end
  assert(
    table.concat(row2) == ": SomeTypeaaaaaW",
    "Inline virtual text and trailing chars must not be overwritten: " .. table.concat(row2)
  )
  assert(
    vim.fn.screenattr(r3, c0 + 101) ~= vim.fn.screenattr(r3, c0 + 102),
    "Short line must still render the strip at col 101"
  )
end, debug.traceback)

if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("PASS linestrip")
