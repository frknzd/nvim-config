local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", msg or "assert_eq", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "expected truthy value", 2)
  end
end

vim.opt.rtp:prepend(vim.fn.getcwd())

local ipc = require("review.ipc")
local comments = require("review.comments")
local ui = require("review.ui")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/turns/turn-1/before", "p")
vim.env.PI_REVIEW_DIR = tmp

local before_file = tmp .. "/turns/turn-1/before/foo.lua"
local after_file = tmp .. "/foo.lua"
vim.fn.writefile({ "local x = 1", "return x" }, before_file)
vim.fn.writefile({ "local x = 2", "return x" }, after_file)

-- 1. repo_hash matches 16-char lowercase hex
local h = ipc.repo_hash(tmp)
assert_eq(#h, 16, "repo_hash length")
assert_true(h:match("^[0-9a-f]+$") ~= nil, "repo_hash hex")

-- 2. write_json / read_json + list_pending
local base = ipc.base_dir(tmp)
local mf_dir = base .. "/turns/turn-1"
local mf_path = mf_dir .. "/manifest.json"
local comments_path = mf_dir .. "/comments.json"
local manifest = {
  version = 1,
  turnId = 1,
  root = tmp,
  repoHash = h,
  createdAt = 1000,
  fromAt = 900,
  toAt = 1000,
  summary = { files = 1, additions = 1, deletions = 1 },
  files = {
    {
      path = "foo.lua",
      status = "M",
      additions = 1,
      deletions = 1,
      beforePath = before_file,
      afterPath = after_file,
      beforeExists = true,
    },
  },
  unknown = {},
  gaps = {},
  complete = true,
  piSocket = base .. "/pi.sock",
  commentsPath = comments_path,
  manifestPath = mf_path,
  status = "pending",
}
assert_true(ipc.write_json(mf_path, manifest), "write manifest")
local pending = ipc.list_pending(tmp)
assert_eq(#pending, 1, "list_pending count")
assert_eq(pending[1].turnId, 1, "list_pending turnId")

-- 3. comments formatting, lookup, and extmark rendering
local items = {
  { id = "1", path = "foo.lua", startLine = 1, endLine = 2, side = "after", tag = "change", text = "Rename x to count" },
}
local md = comments.format_markdown(1, items, "Re-run tests", { "foo.lua" })
assert_true(md:find("Review feedback for turn #1:", 1, true) ~= nil, "md header")
assert_true(md:find("`foo.lua`", 1, true) ~= nil, "md file")
assert_true(md:find("L1–L2", 1, true) ~= nil, "md range")
assert_true(md:find("[change]", 1, true) ~= nil, "md tag")
assert_true(md:find("Rename x to count", 1, true) ~= nil, "md text")
assert_true(md:find("Re-run tests", 1, true) ~= nil, "md note")
assert_true(comments.save(comments_path, items), "save comments")
assert_eq(#comments.load(comments_path), 1, "load comments")

local idx, found = comments.find_at_line(items, "foo.lua", "after", 2)
assert_eq(idx, 1, "find_at_line idx")
assert_eq(found.text, "Rename x to count", "find_at_line text")

-- 4. UI opens dedicated tabpage with sidebar + 2-way diff + extmarks
local tabs_before = #vim.api.nvim_list_tabpages()
assert_true(ui.open_manifest(manifest), "open_manifest")
local session = ui.active()
assert_true(session ~= nil, "active session")
assert_eq(#vim.api.nvim_list_tabpages(), tabs_before + 1, "new tab created")
assert_true(vim.api.nvim_win_is_valid(session.sidebar_win), "sidebar win valid")
assert_true(vim.api.nvim_win_is_valid(session.before_win), "before win valid")
assert_true(vim.api.nvim_win_is_valid(session.after_win), "after win valid")
assert_eq(vim.bo[session.before_buf].modifiable, false, "before buffer is read-only")
assert_eq(vim.bo[session.after_buf].modifiable, true, "after buffer is editable")

local marks = vim.api.nvim_buf_get_extmarks(session.after_buf, comments.NS, 0, -1, {})
assert_eq(#marks, 1, "comment extmark rendered")

-- Ensure editable AFTER buffer does not shadow standard Vim keys or diff jumps.
for _, lhs in ipairs({ "a", "A", "c", "d", "e", "f", "m", "x", "X", "q", "]c", "[c" }) do
  assert_eq(vim.fn.maparg(lhs, "n", false, true).buffer or 0, 0, "after buf must not shadow " .. lhs)
end
assert_eq(vim.fn.maparg("<leader>rc", "n", false, true).buffer, 1, "after buf maps <leader>rc")
assert_eq(vim.fn.maparg("<leader>ra", "n", false, true).buffer, 1, "after buf maps <leader>ra")
assert_eq(vim.fn.maparg("<leader>rf", "n", false, true).buffer, 1, "after buf maps <leader>rf")
assert_eq(vim.api.nvim_buf_call(session.sidebar_buf, function() return vim.fn.maparg("a", "n", false, true).buffer end), 1, "sidebar maps a")

-- cleanup
vim.fn.delete(tmp, "rf")
