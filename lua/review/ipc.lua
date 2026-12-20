local M = {}

local uv = vim.uv or vim.loop

--- Return canonical repo root (git toplevel, else cwd).
function M.repo_root(dir)
  local base = dir or vim.fn.getcwd()
  local out = vim.fn.systemlist({ "git", "-C", base, "rev-parse", "--show-toplevel" })
  if vim.v.shell_error == 0 and out[1] and out[1] ~= "" then
    return vim.fn.resolve(out[1])
  end
  return vim.fn.resolve(base)
end

--- Match Pi's repoHash (first 16 hex chars of sha256(realpath(root))).
function M.repo_hash(root)
  local norm = vim.fn.resolve(root or M.repo_root())
  return vim.fn.sha256(norm):sub(1, 16)
end

function M.base_dir(root)
  local override = vim.env.PI_REVIEW_DIR
  local base = (override and override ~= "") and override or (vim.fn.expand("~/.cache/pi-review"))
  return base .. "/" .. M.repo_hash(root)
end

function M.ensure_dir(path)
  vim.fn.mkdir(path, "p", tonumber("700", 8))
end

--- Register this Neovim server socket at ~/.cache/pi-review/<repo-hash>/nvim.sock.
function M.register_socket(root)
  local srv = vim.v.servername
  if not srv or srv == "" then
    return nil
  end
  local dir = M.base_dir(root)
  M.ensure_dir(dir)
  local link = dir .. "/nvim.sock"
  pcall(uv.fs_unlink, link)
  local ok = pcall(uv.fs_symlink, srv, link)
  if ok then
    return link
  end
  return nil
end

function M.read_json(path)
  local f = io.open(path, "r")
  if not f then
    return nil, "File not found: " .. path
  end
  local data = f:read("*a")
  f:close()
  local ok, parsed = pcall(vim.json.decode, data)
  if not ok then
    return nil, "Invalid JSON in " .. path
  end
  return parsed
end

function M.write_json(path, tbl)
  local dir = vim.fn.fnamemodify(path, ":h")
  M.ensure_dir(dir)
  local tmp = path .. "." .. vim.fn.getpid() .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then
    return false, "Cannot open " .. tmp
  end
  f:write(vim.json.encode(tbl))
  f:close()
  local ok, err = os.rename(tmp, path)
  if not ok then
    pcall(os.remove, tmp)
    return false, err
  end
  return true
end

function M.list_pending(root)
  local turns_dir = M.base_dir(root) .. "/turns"
  if vim.fn.isdirectory(turns_dir) == 0 then
    return {}
  end
  local entries = {}
  local handle = uv.fs_scandir(turns_dir)
  if not handle then
    return {}
  end
  while true do
    local name = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local mf_path = turns_dir .. "/" .. name .. "/manifest.json"
    local mf = M.read_json(mf_path)
    if mf and mf.version == 1 and mf.status == "pending" then
      table.insert(entries, mf)
    end
  end
  table.sort(entries, function(a, b)
    if (a.turnId or 0) ~= (b.turnId or 0) then
      return (a.turnId or 0) > (b.turnId or 0)
    end
    return (a.createdAt or 0) > (b.createdAt or 0)
  end)
  return entries
end

--- Send a single JSON action to Pi's Unix socket and invoke callback(ok, resp_or_err).
function M.send(sock_path, payload, cb)
  if not sock_path or sock_path == "" then
    if cb then
      cb(false, "No Pi socket path configured.")
    end
    return
  end
  local pipe = uv.new_pipe(false)
  local done = false
  local function finish(ok, res)
    if done then
      return
    end
    done = true
    if not pipe:is_closing() then
      pipe:close()
    end
    if cb then
      vim.schedule(function()
        cb(ok, res)
      end)
    end
  end

  pipe:connect(sock_path, function(err)
    if err then
      finish(false, "Cannot connect to Pi (" .. sock_path .. "): " .. tostring(err))
      return
    end
    local req_id = tostring(uv.hrtime())
    payload.reqId = req_id
    local buf = ""
    pipe:read_start(function(rerr, chunk)
      if rerr then
        finish(false, tostring(rerr))
        return
      end
      if not chunk then
        finish(false, "Pi closed connection before responding.")
        return
      end
      buf = buf .. chunk
      local nl = buf:find("\n", 1, true)
      if nl then
        local line = buf:sub(1, nl - 1)
        local ok, parsed = pcall(vim.json.decode, line)
        if not ok then
          finish(false, "Invalid response from Pi: " .. line)
        elseif parsed.ok == false then
          finish(false, parsed)
        else
          finish(true, parsed)
        end
      end
    end)
    pipe:write(vim.json.encode(payload) .. "\n")
  end)
end

return M
