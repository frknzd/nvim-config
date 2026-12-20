-- Only JSON string arrays under editor state. Never read from the project.
local uv = vim.uv
local Store = {}
Store.__index = Store

function Store.root(root)
  if type(root) ~= "string" or not vim.startswith(root, "/") then
    return
  end
  local path = uv.fs_realpath(root)
  local stat = path and uv.fs_stat(path)
  return stat and stat.type == "directory" and path or nil
end

local function read(path)
  local stat, err, code = uv.fs_lstat(path)
  if code == "ENOENT" then
    return false
  end
  assert(stat, err)
  assert(stat.type == "file", "Not a regular watch file")
  local fd = assert(uv.fs_open(path, "r", 0))
  local text, failure = uv.fs_read(fd, stat.size, 0)
  assert(uv.fs_close(fd))
  assert(text and #text == stat.size, failure or "Incomplete watch file")
  return text
end

local function load(self)
  local dir, err, code = uv.fs_lstat(self.dir)
  if code ~= "ENOENT" then
    assert(dir and dir.type == "directory", err or "Invalid watch directory")
  end
  self.original = read(self.path)
  if not self.original then
    return {}
  end
  local list = vim.json.decode(self.original)
  assert(type(list) == "table" and vim.islist(list), "Expected an array of watches")
  for _, expression in ipairs(list) do
    assert(type(expression) == "string" and expression:find("%S"), "Invalid watch expression")
  end
  return list
end

-- root is canonical, or nil for a session-local list.
function Store.new(root)
  local self = setmetatable({}, Store)
  if not root then
    return self, {}
  end
  self.dir = vim.fn.stdpath("state") .. "/rdbg"
  self.path = self.dir .. "/" .. vim.fn.sha256(root) .. ".json"
  local ok, expressions = pcall(load, self)
  if not ok then
    self.error = "Invalid watch file; repair and reload: " .. self.path .. " (" .. tostring(expressions) .. ")"
    return self, {}
  end
  return self, expressions
end

local function write(self, expressions)
  local text = vim.json.encode(expressions)
  vim.fn.mkdir(self.dir, "p", 448) -- 0700
  assert(uv.fs_lstat(self.dir).type == "directory")
  assert(uv.fs_chmod(self.dir, 448))
  assert(read(self.path) == self.original, "Watch file changed externally")
  local fd, tmp = uv.fs_mkstemp(self.path .. ".XXXXXX") -- 0600, same filesystem
  assert(fd, tmp)
  local written, err = uv.fs_write(fd, text, 0)
  local closed, close_err = uv.fs_close(fd)
  if written ~= #text or not closed then
    uv.fs_unlink(tmp)
    error(err or close_err or "Incomplete watch write")
  end
  local ok, failure = uv.fs_rename(tmp, self.path)
  if not ok then
    uv.fs_unlink(tmp)
    error(failure)
  end
  self.original = text
end

function Store:save(expressions)
  if self.path and not self.error then
    local ok, err = pcall(write, self, expressions)
    if not ok then
      self.error = "Watches not saved; check file and reload: " .. tostring(err)
    end
  end
end

return Store
