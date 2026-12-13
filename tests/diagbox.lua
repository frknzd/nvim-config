-- Run: nvim --headless '+luafile tests/diagbox.lua' '+qa!'
require("lazy").load({ plugins = { "nvim-lspconfig" } })
local diagbox = require("diagbox")
local api = vim.api
local sev = vim.diagnostic.severity
local ns = api.nvim_create_namespace("diagbox-test")

local function marks(which)
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(0, diagbox.namespaces[which], 0, -1, { details = true })) do
    out[#out + 1] = { row = m[2], d = m[4] }
  end
  table.sort(out, function(a, b)
    return a.row < b.row
  end)
  return out
end
local function text(chunks)
  local s = ""
  for _, ch in ipairs(chunks) do
    s = s .. ch[1]
  end
  return s
end
local function diag(lnum, severity, message, extra)
  return vim.tbl_extend("force", { lnum = lnum, col = 0, severity = severity, message = message }, extra or {})
end

local ok, err = xpcall(function()
  -- Wiring: the handler replaces native virtual text, the float is styled, line numbers coloured.
  local cfg = vim.diagnostic.config()
  assert(vim.diagnostic.handlers.diagbox == diagbox.handler, "diagbox handler is registered at startup")
  assert(cfg.virtual_text == false and type(cfg.diagbox) == "table", vim.inspect(cfg))
  assert(cfg.float.border == "rounded" and cfg.signs.numhl[sev.ERROR] == "DiagnosticSignError")
  local c = require("groove.palette")
  local box_hl = api.nvim_get_hl(0, { name = "DiagBoxError", link = false })
  assert(box_hl.bg == tonumber(c.diag_error_bg:sub(2), 16) and box_hl.fg == tonumber(c.error:sub(2), 16))
  assert(api.nvim_get_hl(0, { name = "DiagBoxWarnIcon", link = false }).bg == tonumber(c.warning:sub(2), 16))

  -- Pure helpers.
  assert(vim.deep_equal(diagbox.wrap("aa bb cc", 5), { "aa bb", "cc" }))
  assert(vim.deep_equal(diagbox.wrap("abcdefgh", 3), { "abc", "def", "gh" }), "Long words are split")
  assert(vim.deep_equal(diagbox.wrap("one\n\ntwo\n", 10), { "one", "", "two" }), "Newlines are kept")
  local rows, total = diagbox.layout({ diag(0, sev.ERROR, "bad thing", { code = "E1" }) }, 20, false)
  assert(#rows == 1 and total == 20 + api.nvim_strwidth(diagbox.config.icons[sev.ERROR]) + 4)
  assert(api.nvim_strwidth(text(rows[1])) == total, "Rows are exactly the box width: " .. text(rows[1]))
  assert(rows[1][1][2] == "DiagBoxErrorIcon" and rows[1][#rows[1]][2] == "DiagBoxErrorMeta")
  rows = diagbox.layout({ diag(0, sev.WARN, "aaaa bbbb cccc dddd") }, 9, false)
  assert(#rows == 2, "Messages wrap inside the box")
  for _, r in ipairs(rows) do
    assert(api.nvim_strwidth(text(r)) == total - 20 + 9, "Every wrapped row shares one width")
  end

  -- Rendering in a real window.
  vim.o.columns, vim.o.lines = 120, 40
  vim.cmd("enew")
  vim.wo.number, vim.wo.signcolumn, vim.wo.wrap = false, "no", false
  api.nvim_buf_set_lines(0, 0, -1, false, { "short", "a much longer line of code here", "x", "", "last" })
  vim.diagnostic.set(ns, 0, {
    diag(0, sev.ERROR, "first problem", { source = "a" }),
    diag(0, sev.WARN, "second problem", { source = "b", code = "W9" }),
    diag(2, sev.HINT, "hint here"),
    diag(2, sev.INFO, "info here"),
  })
  api.nvim_win_set_cursor(0, { 3, 0 })
  diagbox.refresh()
  local box, chips = marks("box"), marks("chip")
  assert(#box == 2 and box[1].row == 2 and box[2].row == 3, "Two stacked rows from the cursor line: " .. vim.inspect(box))
  assert(box[1].d.virt_text_win_col == 1 + diagbox.config.gap, "Box sits gap columns after the code")
  assert(text(box[1].d.virt_text):find("info here", 1, true), "Cursor line shows the highest severity first")
  assert(#chips == 1 and chips[1].row == 0 and text(chips[1].d.virt_text):find("2", 1, true), "Other lines get a counted chip")

  -- Two-diagnostic stack overlays the next line, to the right of its (longer) code.
  api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  box = marks("box")
  assert(#box == 2 and box[1].row == 0 and box[2].row == 1, vim.inspect(box))
  local longer = api.nvim_strwidth("a much longer line of code here")
  assert(box[1].d.virt_text_win_col == longer + diagbox.config.gap, "Box clears the covered line's code")
  assert(box[1].d.virt_text_win_col == box[2].d.virt_text_win_col, "Stacked rows are aligned")
  assert(text(box[1].d.virt_text):find("a", 1, true) and text(box[2].d.virt_text):find("b · W9", 1, true), "Source shown when many")
  chips = marks("chip")
  assert(#chips == 1 and chips[1].row == 2, "The cursor line's chip is replaced by the box")

  -- Narrow window: the box drops below the line as virtual lines.
  vim.cmd("vsplit")
  vim.cmd("vertical resize 30")
  diagbox.refresh()
  box = marks("box")
  assert(#box == 1 and box[1].d.virt_lines and #box[1].d.virt_lines >= 2, "Narrow window falls back below: " .. vim.inspect(box))
  vim.cmd("only")

  -- Insert mode hides the box; Disabling diagnostics clears everything.
  _G.diagbox_insert_marks = nil
  local probe = "#vim.api.nvim_buf_get_extmarks(0, require('diagbox').namespaces.box, 0, -1, {})"
  api.nvim_feedkeys(vim.keycode("i<Cmd>lua _G.diagbox_insert_marks = " .. probe .. "<CR><Esc>"), "nx", false)
  assert(_G.diagbox_insert_marks == 0, "No box in insert mode: " .. tostring(_G.diagbox_insert_marks))
  assert(#marks("box") > 0, "Box returns after InsertLeave")
  vim.diagnostic.enable(false)
  assert(#marks("box") == 0 and #marks("chip") == 0, "Disabled diagnostics leave nothing behind")
  vim.diagnostic.enable(true)
  assert(#marks("chip") > 0, "Re-enabling restores chips")

  -- The <leader>uv toggle turns the handler off and back on.
  vim.diagnostic.config({ diagbox = false })
  assert(#marks("box") == 0 and #marks("chip") == 0, "diagbox = false hides boxes and chips")
  vim.diagnostic.config({ diagbox = {} })
  assert(#marks("chip") > 0)
end, debug.traceback)

if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("PASS diagbox")
