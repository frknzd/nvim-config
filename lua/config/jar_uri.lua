-- Read-only buffers for files inside jars. clojure-lsp answers go-to-definition
-- into dependencies and the standard library with `zipfile:///a.jar::x/y.clj`
-- (its default `:dependency-scheme`). Neovim's zipPlugin is disabled
-- (lazy.lua), so without this those buffers open empty.
local M = {}

M.patterns = { "zipfile://*" }

---@param name string buffer name / URI
---@return string? jar, string? entry
function M.parse(name)
  local jar, entry = name:match("^zipfile://(.-)::(.+)$")
  if jar then
    return vim.uri_decode(jar), entry
  end
end

function M.is_jar_uri(name)
  return M.parse(name) ~= nil
end

function M.read(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local jar, entry = M.parse(name)
  local result = jar and vim.system({ "unzip", "-p", jar, entry }, { text = true }):wait()
  local lines
  if result and result.code == 0 then
    lines = vim.split(result.stdout:gsub("\r\n", "\n"):gsub("\n$", ""), "\n", { plain = true })
  else
    lines = {}
    vim.notify(("Cannot read %s: %s"):format(name, result and result.stderr or "bad URI"), vim.log.levels.ERROR)
  end

  local bo = vim.bo[buf]
  bo.modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  -- Keep buftype "": vim.lsp.enable only attaches to normal buffers.
  -- Writes are refused by the BufWriteCmd below.
  bo.swapfile = false
  bo.modified = false
  bo.modifiable = false
  bo.readonly = true
  local ft = entry and vim.filetype.match({ buf = buf, filename = entry })
  if ft then
    bo.filetype = ft
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("jar_uri", { clear = true })
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = M.patterns,
    callback = function(event)
      M.read(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWriteCmd", "FileWriteCmd", "FileAppendCmd" }, {
    group = group,
    pattern = M.patterns,
    callback = function()
      vim.notify("Files inside jars are read-only", vim.log.levels.ERROR)
    end,
  })
end

return M
