-- Fixture-only smoke preview for tests/rdbg-live/capture.sh.
-- Exercises the real rdbg.layout adaptive panes, winbars, and Groove Rdbg* highlights
-- with synthetic public data only (no private buffers, no installed plugin changes).

local api = vim.api

local root = vim.env.RDBG_CAPTURE_ROOT
if not root or root == "" then
  local script = debug.getinfo(1, "S").source:sub(2)
  root = vim.fn.fnamemodify(script, ":p:h:h:h")
end
if not vim.tbl_contains(vim.opt.runtimepath:get(), root) then
  vim.opt.runtimepath:prepend(root)
end

vim.o.termguicolors = true
vim.o.laststatus = 2
vim.o.number = true
vim.o.signcolumn = "yes"
if vim.g.colors_name ~= "groove" then
  vim.cmd.colorscheme("groove")
end

local layout_file = api.nvim_get_runtime_file("lua/rdbg/layout.lua", false)[1]
assert(
  layout_file and vim.startswith(assert(vim.uv.fs_realpath(layout_file)), assert(vim.uv.fs_realpath(root)) .. "/lua/"),
  "rdbg.layout must load from checkout"
)

local Layout = require("rdbg.layout")
local layout = Layout.new()

local ctx = {
  phase = "paused",
  reason = "breakpoint",
  session_id = 1,
  stop_id = 2,
  thread_id = 7,
  stopped_thread_id = 7,
  stopped_frame = {
    id = 11,
    name = "mix",
    source = { name = "main.rs", path = root .. "/src/main.rs" },
    line = 4,
    column = 5,
    instructionPointerReference = "0xffff800000001004",
  },
  frame = {
    id = 11,
    name = "mix",
    source = { name = "main.rs", path = root .. "/src/main.rs" },
    line = 4,
    column = 5,
    instructionPointerReference = "0xffff800000001004",
  },
}

local ns = api.nvim_create_namespace("rdbg_capture_smoke")

local function scratch_buf(filetype, lines, marks)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = filetype
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, m in ipairs(marks or {}) do
    api.nvim_buf_set_extmark(buf, ns, m.row, m.col or 0, m.opts)
  end
  vim.bo[buf].modifiable = false
  return buf
end

local fixtures = {
  source = function()
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "rust"
    api.nvim_buf_set_lines(buf, 0, -1, false, {
      "fn mix(x: i32, y: i32) -> i32 {",
      "    let acc = x.wrapping_add(y);",
      "    let out = acc ^ 0x2a;",
      "    out + 1",
      "}",
      "",
      "fn main() {",
      "    let result = mix(19, 23);",
      "    println!(\"{result}\");",
      "}",
    })
    api.nvim_buf_set_extmark(buf, ns, 3, 0, {
      line_hl_group = "RdbgSource",
      virt_text = { { "-> ", "RdbgPC" } },
      virt_text_pos = "inline",
    })
    return buf
  end,
  assembly = function()
    return scratch_buf("dap-disassembly", {
      "0xffff800000001000  nop",
      "0xffff800000001004  add  eax, ecx        ; mix+0x4",
      "0xffff800000001006  xor  eax, 0x2a",
      "0xffff800000001008  ret",
    }, {
      { row = 1, opts = { line_hl_group = "RdbgPC", virt_text = { { "-> ", "RdbgPC" } }, virt_text_pos = "inline" } },
      { row = 2, opts = { line_hl_group = "RdbgSelected", virt_text = { { "^  ", "RdbgSelected" } }, virt_text_pos = "inline" } },
    })
  end,
  locals = function()
    return scratch_buf("rdbg_locals", {
      "  acc = 42        i32",
      "  out = 0         i32",
      "> pair = Pair { left: 7, right: 9 }  Pair",
    }, {
      { row = 0, col = 8, opts = { end_col = 10, hl_group = "RdbgChanged" } },
      { row = 0, col = 18, opts = { end_col = 21, hl_group = "RdbgType" } },
      { row = 1, col = 18, opts = { end_col = 21, hl_group = "RdbgType" } },
      { row = 2, col = 37, opts = { end_col = 41, hl_group = "RdbgType" } },
    })
  end,
  stack = function()
    return scratch_buf("rdbg_stack", {
      "-> #0 mix   main.rs:4",
      "   #1 main  main.rs:8",
      "   #2 _start  <no source>",
    }, {
      { row = 0, opts = { line_hl_group = "RdbgPC" } },
    })
  end,
  output = function()
    return scratch_buf("rdbg_output", {
      "[fixture] launching synthetic mix target",
      "[fixture] stopped at breakpoint #1 (main.rs:4)",
    }, {
      { row = 1, col = 0, opts = { end_col = 9, hl_group = "RdbgExit" } },
    })
  end,
}

local function populate()
  for view, build in pairs(fixtures) do
    local win = layout:win(view)
    if win and api.nvim_win_is_valid(win) then
      local buf = build()
      api.nvim_win_set_buf(win, buf)
      if view == "source" then
        api.nvim_win_set_cursor(win, { 4, 4 })
      end
    end
  end
  layout:update(ctx, "data")
end

layout:update(ctx, "session")
populate()

-- Keep the layout reference alive for interactive inspection.
_G._rdbg_capture_smoke_layout = layout

vim.schedule(function()
  vim.cmd("redraw!")
  local ready = vim.env.RDBG_CAPTURE_READY
  if ready and ready ~= "" then
    local tmp = ready .. ".tmp"
    local f = assert(io.open(tmp, "w"))
    f:write(("%dx%d\n"):format(vim.o.columns, vim.o.lines))
    f:close()
    assert(os.rename(tmp, ready))
  end
end)
