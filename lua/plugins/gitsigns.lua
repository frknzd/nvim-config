-- <leader>ghP: signs, hunks and <leader>ghd in every buffer of this repository compare against
-- where the branch left a picked base (stack parent, origin/HEAD, ...; same picker as <leader>gvp).
-- Press again to go back to the index.
local repo_base = {} ---@type table<string, { ref: string, sha: string }>
local pending = {} ---@type table<string, boolean>

local function buf_root(bufnr)
  local status = vim.b[bufnr].gitsigns_status_dict
  return status and status.root or nil
end

local function toggle_base(bufnr)
  local git_base = require("config.git_base")
  local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(bufnr))
  local top = buf_root(bufnr) or git_base.toplevel(dir)
  if not top then
    return vim.notify("Not inside a git repository", vim.log.levels.WARN)
  end
  if pending[top] then
    return
  end

  local gs = require("gitsigns")
  local function apply(sha, ref)
    local targets = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(b) and buf_root(b) == top then
        targets[#targets + 1] = b
      end
    end
    if #targets == 0 then
      targets[1] = bufnr
    end

    pending[top] = true
    local remaining = #targets
    local first_err
    for _, b in ipairs(targets) do
      vim.api.nvim_buf_call(b, function()
        gs.change_base(
          sha,
          false,
          vim.schedule_wrap(function(err)
            first_err = first_err or err
            remaining = remaining - 1
            if remaining > 0 then
              return
            end
            pending[top] = nil
            if first_err then
              return vim.notify(tostring(first_err), vim.log.levels.WARN)
            end
            repo_base[top] = ref and { ref = ref, sha = sha } or nil
            vim.notify(ref and ("Git signs: comparing with " .. ref) or "Git signs: comparing with index")
          end)
        )
      end)
    end
  end

  if repo_base[top] then
    return apply(nil, nil)
  end
  git_base.pick(function(ref)
    local sha, err = git_base.merge_base(ref, top)
    if not sha then
      return vim.notify("Could not find a merge base with " .. ref .. ": " .. (err or ""), vim.log.levels.WARN)
    end
    apply(sha, ref)
  end, top)
end

return {
  {
    "lewis6991/gitsigns.nvim",
    opts = function(_, opts)
      opts.preview_config = opts.preview_config or {}
      opts.preview_config.border = require("config.popup").border()
      local on_attach = opts.on_attach
      opts.on_attach = function(bufnr)
        if on_attach and on_attach(bufnr) == false then
          return false
        end
        local base = repo_base[buf_root(bufnr) or ""]
        if base then
          vim.api.nvim_buf_call(bufnr, function()
            require("gitsigns").change_base(base.sha, false)
          end)
        end
        vim.keymap.set("n", "<leader>ghP", function()
          toggle_base(bufnr)
        end, { buffer = bufnr, desc = "Toggle Diff Base (stack parent/origin)" })
      end
    end,
  },
}
