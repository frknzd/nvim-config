local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Store = H.load("rdbg.watch_store")
  local uv = vim.uv
  local a, b = H.state .. "/one", H.state .. "/two"
  vim.fn.mkdir(a, "p")
  vim.fn.mkdir(b, "p")
  local dir = H.state .. "/rdbg"
  local function path(root)
    return dir .. "/" .. vim.fn.sha256(root) .. ".json"
  end
  local function write(file, text)
    local fd = assert(io.open(file, "w"))
    fd:write(text)
    fd:close()
  end
  local function read(file)
    local fd = assert(io.open(file, "r"))
    local text = fd:read("*a")
    fd:close()
    return text
  end
  local function leftovers()
    local found = {}
    for name in vim.fs.dir(dir) do
      if not name:match("%.json$") then
        table.insert(found, name)
      end
    end
    return found
  end

  -- root(): absolute existing directories only, canonicalized.
  a = assert(uv.fs_realpath(a))
  b = assert(uv.fs_realpath(b))
  H.eq(nil, Store.root(nil))
  H.eq(nil, Store.root(42))
  H.eq(nil, Store.root("relative/dir"))
  H.eq(nil, Store.root(H.state .. "/missing"))
  write(H.state .. "/plain", "")
  H.eq(nil, Store.root(H.state .. "/plain"))
  assert(uv.fs_symlink(a, H.state .. "/alias"))
  H.eq(a, Store.root(H.state .. "/alias"))
  H.eq(a, Store.root(a .. "/../one"))

  -- Session-local store: no path, save is a no-op.
  local session, list = Store.new(nil)
  H.eq({}, list)
  H.eq(nil, session.path)
  session:save({ "x" })
  H.eq(nil, uv.fs_stat(dir))

  -- Missing file loads empty; save creates dir 0700 and file 0600 atomically.
  local store
  store, list = Store.new(a)
  H.eq({}, list)
  H.eq(path(a), store.path)
  H.eq(nil, store.error)
  local templates, renames = {}, {}
  local mkstemp, rename = uv.fs_mkstemp, uv.fs_rename
  uv.fs_mkstemp = function(template)
    table.insert(templates, template)
    return mkstemp(template)
  end
  uv.fs_rename = function(from, to)
    table.insert(renames, { from, to })
    return rename(from, to)
  end
  store:save({ "first", "obj.field" })
  uv.fs_mkstemp, uv.fs_rename = mkstemp, rename
  H.eq({ path(a) .. ".XXXXXX" }, templates)
  H.eq(1, #renames)
  H.eq(path(a), renames[1][2])
  assert(vim.startswith(renames[1][1], path(a) .. "."), "temp in same directory")
  H.eq(nil, uv.fs_stat(renames[1][1]), "temp renamed away")
  H.eq(nil, store.error)
  H.eq("rwx------", vim.fn.getfperm(dir))
  H.eq("rw-------", vim.fn.getfperm(path(a)))
  H.eq({ "first", "obj.field" }, vim.json.decode(read(path(a))))
  H.eq({}, leftovers())

  -- Roundtrip, repeated saves, and per-project keying.
  local again
  again, list = Store.new(a)
  H.eq({ "first", "obj.field" }, list)
  again:save({ "second" })
  H.eq({ "second" }, select(2, Store.new(a)))
  H.eq({}, select(2, Store.new(b)))
  assert(path(a) ~= path(b))
  H.eq(path(a), (Store.new(Store.root(H.state .. "/alias"))).path, "alias keys to real root")

  -- External modification after load blocks the stale writer.
  local stale = Store.new(a)
  write(path(a), '["external"]')
  stale:save({ "clobber" })
  assert(stale.error and stale.error:find("Watch file changed externally", 1, true), stale.error)
  H.eq('["external"]', read(path(a)))
  stale:save({ "later" })
  H.eq('["external"]', read(path(a)), "errored store stays read-only")

  -- Rename failure removes the temp file and reports an error.
  local failing = Store.new(a)
  uv.fs_rename = function()
    return nil, "EXDEV: injected"
  end
  failing:save({ "never" })
  uv.fs_rename = rename
  assert(failing.error and failing.error:find("EXDEV: injected", 1, true), failing.error)
  H.eq('["external"]', read(path(a)))
  H.eq({}, leftovers())

  -- Corrupt or invalid files load empty, mark error, and are never overwritten.
  for _, text in ipairs({ "{not json", '{"a":1}', '"str"', "[1]", '["ok", "  "]' }) do
    write(path(b), text)
    local bad, loaded = Store.new(b)
    H.eq({}, loaded, text)
    assert(vim.startswith(bad.error, "Invalid watch file; repair and reload: " .. path(b)), text)
    bad:save({ "x" })
    H.eq(text, read(path(b)), text)
  end
  write(path(b), "[]")
  H.eq({}, select(2, Store.new(b)))
  H.eq(nil, (Store.new(b)).error)

  -- Non-regular watch file (directory or symlink) is rejected.
  os.remove(path(b))
  vim.fn.mkdir(path(b), "p")
  assert(vim.startswith((Store.new(b)).error, "Invalid watch file; repair and reload: " .. path(b)))
  vim.fn.delete(path(b), "d")
  assert(uv.fs_symlink(path(a), path(b)))
  assert(vim.startswith((Store.new(b)).error, "Invalid watch file; repair and reload: " .. path(b)))
  os.remove(path(b))

  -- State dir that is not a directory blocks loading.
  vim.fn.delete(dir, "rf")
  write(dir, "")
  assert(vim.startswith((Store.new(a)).error, "Invalid watch file; repair and reload: " .. path(a)))
  os.remove(dir)
  local fresh = Store.new(a)
  H.eq(nil, fresh.error)
  fresh:save({ "back" })
  H.eq({ "back" }, select(2, Store.new(a)))
end)
