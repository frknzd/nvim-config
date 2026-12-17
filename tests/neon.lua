-- nvim --headless --clean -l tests/neon.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local neon = require("neon")
local ns = vim.api.nvim_create_namespace("neon.afterglow")
local function marks()
  return vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
end
local function type_text(text)
  local keys = vim.api.nvim_replace_termcodes(text .. "<Esc>", true, false, true)
  vim.api.nvim_feedkeys(keys, "xt", false)
  vim.wait(70, function() return false end, 5)
end
neon.setup({ duration = 250 })
vim.api.nvim_set_hl(0, "Normal", { fg = "#aabbcc" })

-- Input through Neovim's real insert-mode path, not direct calls to the renderer.
type_text("iabc")
assert(vim.api.nvim_get_current_line() == "abc", "typed text unchanged")
assert(#marks() == 3, "one afterglow per typed character")
for _, mark in ipairs(marks()) do
  assert(mark[4].hl_group:match("NeonAfterglow"), "animated foreground installed")
  assert(mark[4].end_col == mark[3] + 1, "single character range")
end
assert(vim.wait(500, function() return #marks() == 0 end, 10), "afterglow expires while idle")
assert(vim.api.nvim_get_current_line() == "abc", "expiry never edits text")
print("PASS per-character input, rendering and idle expiry")

type_text("Aéλ")
assert(#marks() == 2, "Unicode codepoints get separate marks")
for _, mark in ipairs(marks()) do
  assert(mark[4].end_col == mark[3] + 2, "UTF-8 byte boundaries preserved")
end
print("PASS UTF-8 ranges")

-- The underlying highlight can change after parsing or an LSP response.
vim.api.nvim_set_hl(0, "Normal", { fg = "#334455" })
vim.wait(45, function() return false end, 5)
for _, mark in ipairs(marks()) do
  assert(mark[4].hl_group:match("334455"), "fade follows updated underlying color")
end
print("PASS late highlight resampling")

neon.set_enabled(false)
assert(#marks() == 0, "disable immediately clears effects")
type_text("Az")
assert(#marks() == 0, "disabled typing has no effects")
neon.set_enabled(true)
type_text("Ax")
assert(#marks() == 1, "enable resumes effects")
type_text("A<BS>")
assert(#marks() == 0, "deleting a glowing character clears it")
print("PASS toggle and deletion")

type_text("<Esc>")
vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, { "outside insert " })
assert(#marks() == 0, "normal-mode programmatic edits do not glow")
vim.cmd("enew!")
vim.bo.buftype = "nofile"
type_text("itest")
assert(#marks() == 0, "special buffers excluded")
print("PASS normal-mode edits and special buffers excluded")

vim.cmd("enew!")
neon.setup({ duration = 250, max_chars = 4 })
type_text("iabcdef")
assert(#marks() <= 4, "live extmarks are bounded")
neon.setup()
assert(#marks() == 0, "setup is repeatable and clears effects")
print("PASS bounded work and repeatable setup")

vim.cmd("enew!")
type_text("ione<CR>two")
assert(#marks() == 4, "multiline input still obeys character bound")
for _, mark in ipairs(marks()) do
  assert(mark[2] == mark[4].end_row, "character range never crosses a newline")
end
vim.cmd("undo")
assert(vim.wait(500, function() return #marks() == 0 end, 10), "undo leaves no lingering marks")
print("PASS multiline input and undo cleanup")
vim.cmd("qa!")
