-- Per-project source breakpoint persistence in stdpath("state")/rdbg (0700 dir, 0600 atomic file).
-- Keyed by canonical root, mirroring watch_store.lua.
local uv = vim.uv
local Store = {}
Store.__index = Store

local function read(path)
  local stat = uv.fs_lstat(path)
  if not stat then
    return nil
  end
  assert(stat.type == "file", "Breakpoint file is not a regular file")
  local fd = assert(uv.fs_open(path, "r", 384))
  local text = uv.fs_read(fd, stat.size, 0)
  assert(uv.fs_close(fd))
  return assert(text)
end

local function valid_entry(item)
  return type(item) == "table"
    and type(item.path) == "string"
    and item.path ~= ""
    and type(item.line) == "number"
    and item.line >= 1
end

local function load(self)
  local dir = uv.fs_lstat(self.dir)
  if dir then
    assert(dir.type == "directory", "State path is not a directory")
  end
  local text = read(self.path)
  self.original = text
  if not text then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, text)
  assert(ok and type(decoded) == "table", "Invalid JSON breakpoint list")
  local list = {}
  for _, item in ipairs(decoded) do
    if valid_entry(item) then
      list[#list + 1] = {
        path = item.path,
        line = math.floor(item.line),
        condition = type(item.condition) == "string" and item.condition or nil,
        hitCondition = type(item.hitCondition) == "string" and item.hitCondition or nil,
        logMessage = type(item.logMessage) == "string" and item.logMessage or nil,
        enabled = item.enabled ~= false,
      }
    end
  end
  return list
end

function Store.new(root)
  local self = setmetatable({}, Store)
  if not root or type(root) ~= "string" then
    return self, {}
  end
  local real = uv.fs_realpath(root)
  if not real then
    return self, {}
  end
  self.dir = vim.fn.stdpath("state") .. "/rdbg"
  self.path = self.dir .. "/bp-" .. vim.fn.sha256(real) .. ".json"
  local ok, items = pcall(load, self)
  if not ok then
    self.error = "Invalid breakpoint file: " .. self.path .. " (" .. tostring(items) .. ")"
    return self, {}
  end
  return self, items
end

function Store:save(items)
  if not self.path or self.error then
    return
  end
  local ok, err = pcall(function()
    local text = vim.json.encode(items)
    vim.fn.mkdir(self.dir, "p", 448)
    assert(uv.fs_lstat(self.dir).type == "directory")
    assert(uv.fs_chmod(self.dir, 448))
    assert(read(self.path) == self.original, "Breakpoint file changed externally")
    local fd, tmp = uv.fs_mkstemp(self.path .. ".XXXXXX")
    assert(fd, tmp)
    local written, werr = uv.fs_write(fd, text, 0)
    local closed, cerr = uv.fs_close(fd)
    if written ~= #text or not closed then
      uv.fs_unlink(tmp)
      error(werr or cerr or "Incomplete breakpoint write")
    end
    local renamed, rerr = uv.fs_rename(tmp, self.path)
    if not renamed then
      uv.fs_unlink(tmp)
      error(rerr)
    end
    self.original = text
  end)
  if not ok then
    self.error = "Breakpoints not saved: " .. tostring(err)
  end
end

return Store
