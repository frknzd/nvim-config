local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

local function hl(name)
  return api.nvim_get_hl(0, { name = name, link = false, create = false })
end

-- Relative luminance of an RGB highlight (sRGB).
local function luminance(rgb)
  local function channel(divisor)
    local v = math.floor(rgb / divisor) % 256 / 255
    return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * channel(65536) + 0.7152 * channel(256) + 0.0722 * channel(1)
end

local function styles()
  local groups = {}
  for _, name in ipairs({
    "TabActive", "TabInactive", "Hint", "Source", "PC", "Changed", "Type", "Selected",
    "BreakpointEnabled", "BreakpointDisabled", "BreakpointPending", "BreakpointRejected", "Exit", "Error",
    "FrameSelected", "Dim", "Header", "Status",
  }) do
    local group = hl("Rdbg" .. name)
    groups[name] = group
    if name == "Source" then
      assert(group.bg and group.bg ~= hl("Normal").bg and not group.fg, "preserve source syntax")
    else
      local fg = luminance(assert(group.fg, name))
      local bg = luminance(group.bg or hl("Normal").bg)
      assert((fg + 0.05) / (bg + 0.05) >= 4.5, name .. " text contrast")
    end
  end
  assert(groups.TabActive.bg and groups.TabInactive.bg and groups.TabActive.bg ~= groups.TabInactive.bg)
  assert(not groups.TabActive.underline and not groups.TabActive.bold and not groups.TabInactive.bold)
  assert(groups.PC.bg and groups.Selected.bg and groups.PC.bg ~= groups.Selected.bg)
  assert(groups.Changed.bold and groups.Type.italic)
  assert(not groups.Header.bold and not groups.Header.underline and groups.Status.bg)
  assert(groups.PC.bg == hl("DapStoppedLine").bg)
  assert(groups.PC.fg ~= groups.FrameSelected.fg and groups.PC.fg ~= groups.Changed.fg)
  assert(groups.BreakpointDisabled.strikethrough and groups.BreakpointPending.italic)
  assert(groups.BreakpointRejected.underline and groups.Error.bold and groups.Exit.italic)
  assert(hl("DapStoppedLine").bg and hl("NvimDapVirtualTextChanged").italic)
  return groups
end

H.run(function()
  local excluded = H.load("plugins.satellite")[1].opts.excluded_filetypes
  for _, ft in ipairs({
    "dap-disassembly", "dap-repl",
    "rdbg_locals", "rdbg_watch", "rdbg_registers", "rdbg_memory", "rdbg_stack", "rdbg_threads", "rdbg_breakpoints", "rdbg_output",
  }) do
    assert(vim.tbl_contains(excluded, ft), ft)
  end

  local source = api.nvim_get_current_buf()
  api.nvim_buf_set_name(source, H.state .. "/main.rs")
  vim.bo[source].filetype = "rust"
  api.nvim_buf_set_lines(source, 0, -1, false, { "fn main() {}" })
  vim.cmd.colorscheme("groove")
  local initial = styles()
  vim.cmd.colorscheme("groove")
  H.eq(initial, styles(), "Groove reload")

  local session = {}
  function session:request(_, _, _, reply)
    reply(nil, { instructions = {
      { address = "0x10", instruction = "nop" },
      { address = "0x14", instruction = "ret" },
    } })
  end
  vim.cmd.vsplit()
  local win = api.nvim_get_current_win()
  local panel = H.load("rdbg.disassembly").new({
    session = session,
    layout = { win = function() return win end },
    refresh = function() end,
  })
  panel:attach(win)
  panel:render({
    phase = "paused",
    capabilities = { supportsDisassembleRequest = true },
    stopped_frame = { instructionPointerReference = "0x10" },
    frame = { instructionPointerReference = "0x14" },
  })
  H.eq("dap-disassembly", vim.bo.filetype)
  local marks = api.nvim_buf_get_extmarks(0, panel.ns, 0, -1, { details = true })
  for i, group in ipairs({ "RdbgPC", "RdbgSelected" }) do
    local mark = marks[i][4]
    H.eq(group, mark.line_hl_group)
    H.eq("inline", mark.virt_text_pos)
    H.eq({ { i == 1 and "->" or "^", group } }, mark.virt_text, "plain execution/inspection marker")
  end
  panel:dispose()
  assert(vim.bo[source].modifiable and vim.bo[source].modified and vim.bo[source].buftype == "")
  H.eq("rust", vim.bo[source].filetype)
  assert(not vim.tbl_contains(excluded, vim.bo[source].filetype))
  H.eq({ "fn main() {}" }, api.nvim_buf_get_lines(source, 0, -1, false))
end)
