-- nvim --headless --clean -l tests/neon.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local neon = require("neon")
local ns = vim.api.nvim_create_namespace("neon.afterglow")
local function marks()
  return vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
end
local function glows()
  return vim.tbl_filter(function(m)
    return m[4].hl_group ~= nil
  end, marks())
end
local function fixture(lines)
  vim.cmd("enew!")
  neon.set_enabled(false)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  neon.set_enabled(true)
end
local function type_text(text)
  local keys = vim.api.nvim_replace_termcodes(text .. "<Esc>", true, false, true)
  vim.api.nvim_feedkeys(keys, "xt", false)
  vim.wait(70, function()
    return false
  end, 5)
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
assert(
  vim.wait(500, function()
    return #marks() == 0
  end, 10),
  "afterglow expires while idle"
)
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
vim.wait(45, function()
  return false
end, 5)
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
assert(#marks() == 0, "deleting a glowing character removes its glow and leaves nothing behind")
print("PASS toggle and deletion")

-- Deletions are silent: no ghosts, no virtual text, but other glows survive.
vim.cmd("enew!")
type_text("iabcd<Esc>a<BS><BS>")
assert(vim.api.nvim_get_current_line() == "ab", "backspace really deletes")
assert(#glows() == 2 and #marks() == 2, "surviving characters keep glowing, nothing else drawn")
fixture({ "abcdef" })
type_text("0lxx")
assert(vim.api.nvim_get_current_line() == "adef" and #marks() == 0, "x draws nothing")
fixture({ "one", "two", "three" })
type_text("jdd")
assert(#marks() == 0, "dd draws nothing")
type_text("p")
assert(#glows() == 3, "normal-mode paste glows: " .. #glows())
type_text("u")
assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[2] == "three")
print("PASS silent deletions, paste glow")

fixture({ "hello" })
type_text("0Rxy<BS><BS>")
assert(vim.api.nvim_get_current_line() == "hello", "replace-mode backspace restores")
assert(#glows() == 0, "restored text does not glow")
assert(#marks() == 0, "replace-mode backspace draws nothing")
type_text("0Rz")
assert(#glows() == 1, "replace-mode typing still glows")
print("PASS replace mode")

type_text("<Esc>")
assert(vim.wait(500, function()
  return #marks() == 0
end, 10))
vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, { "outside insert " })
vim.api.nvim_buf_set_text(0, 0, 0, 0, 3, { "" })
vim.wait(45, function()
  return false
end, 5)
assert(#glows() == 10 and #marks() == 10, "API inserts glow; API deletes draw nothing")
fixture({ "abc", "éλ" })
type_text("J")
assert(#marks() == 0, "join does not duplicate the moved text")
type_text("$x")
assert(#marks() == 0)
type_text("u")
local m = glows()
assert(#m == 1 and m[1][3] == 6 and m[1][4].end_col == 8, "undoing a deletion glows the restored λ")
type_text("<C-r>")
assert(#marks() == 0, "redo removes it without drawing")
fixture({ "aaa" })
type_text("0ia")
m = glows()
assert(#m == 1 and m[1][3] == 0, "repeated characters use actual edit position")
fixture({ "" })
assert(vim.api.nvim_paste("αβ\nxyz", false, -1))
assert(
  vim.wait(120, function()
    return #glows() == 5
  end, 5),
  "native paste glows"
)
print("PASS API edits, join, undo/redo, repeated text and native paste")
vim.cmd("enew!")
vim.bo.buftype = "nofile"
type_text("itest")
assert(#marks() == 0, "special buffers excluded")
print("PASS special buffers excluded")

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
assert(
  vim.wait(500, function()
    return #marks() == 0
  end, 10),
  "undo leaves no lingering marks"
)
print("PASS multiline input and undo cleanup")
vim.cmd("qa!")
