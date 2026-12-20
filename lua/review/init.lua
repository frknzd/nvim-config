local ipc = require("review.ipc")
local ui = require("review.ui")

local M = {}

local configured = false

function M.setup()
  if configured then
    return
  end
  configured = true

  local group = vim.api.nvim_create_augroup("PiReviewSocket", { clear = true })
  local function register()
    ipc.register_socket(ipc.repo_root())
  end
  register()
  vim.api.nvim_create_autocmd({ "DirChanged", "FocusGained", "VimEnter" }, {
    group = group,
    callback = register,
  })

  vim.api.nvim_create_user_command("ReviewOpen", function(opts)
    if opts.args and opts.args ~= "" then
      M.open(opts.args)
    else
      M.open_latest()
    end
  end, { nargs = "?", complete = "file", desc = "Open Pi review tab" })

  vim.api.nvim_create_user_command("ReviewList", function()
    M.pick()
  end, { desc = "List pending Pi review turns" })

  vim.api.nvim_create_user_command("ReviewStatus", function()
    M.status()
  end, { desc = "Show Pi review-mode connection status" })
end

--- Called by Pi via `nvim --server <sock> --remote-expr "v:lua.require('review').open('...')"`.
function M.open(manifest_path)
  local mf, err = ipc.read_json(manifest_path)
  if not mf then
    vim.notify("review: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  vim.schedule(function()
    ui.open_manifest(mf)
  end)
  return true
end

function M.open_latest()
  local pending = ipc.list_pending(ipc.repo_root())
  if #pending == 0 then
    vim.notify("review: no pending turns for this repository", vim.log.levels.INFO)
    return false
  end
  ui.open_manifest(pending[1])
  return true
end

function M.pick()
  local pending = ipc.list_pending(ipc.repo_root())
  if #pending == 0 then
    vim.notify("review: no pending turns for this repository", vim.log.levels.INFO)
    return
  end
  vim.ui.select(pending, {
    prompt = "Pending Pi reviews:",
    format_item = function(mf)
      return string.format("Turn #%d  (%d files, +%d -%d)", mf.turnId, mf.summary.files, mf.summary.additions, mf.summary.deletions)
    end,
  }, function(choice)
    if choice then
      ui.open_manifest(choice)
    end
  end)
end

function M.status()
  local root = ipc.repo_root()
  local base = ipc.base_dir(root)
  local pending = ipc.list_pending(root)
  local sock = base .. "/pi.sock"
  ipc.send(sock, { action = "ping" }, function(ok, resp)
    if ok then
      vim.notify(
        string.format(
          "review: Pi connected (mode %s, %d pending)",
          resp.enabled and "ON" or "OFF",
          #pending
        ),
        vim.log.levels.INFO
      )
    else
      vim.notify(
        string.format("review: Pi not reachable (%d pending)", #pending),
        vim.log.levels.WARN
      )
    end
  end)
end

return M
