-- <leader>ghP: signs, hunks and <leader>ghd in every buffer compare against where this branch left
-- a picked base (stack parent, origin/HEAD, ...; same picker as <leader>gvp). Press again to go back
-- to the index.
local base_ref ---@type string? nil = index
local pending = false

local function toggle_base(bufnr)
  if pending then
    return
  end
  local gs = require("gitsigns")
  local function apply(sha, ref)
    pending = true
    gs.change_base(
      sha,
      true,
      vim.schedule_wrap(function(err)
        pending = false
        if err then
          return vim.notify(tostring(err), vim.log.levels.WARN)
        end
        base_ref = ref
        vim.notify(ref and ("Git signs: comparing with " .. ref) or "Git signs: comparing with index")
      end)
    )
  end

  if base_ref then
    return apply(nil, nil)
  end
  local git_base = require("config.git_base")
  local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(bufnr))
  git_base.pick(function(ref)
    local sha, err = git_base.merge_base(ref, dir)
    if not sha then
      return vim.notify("Could not find a merge base with " .. ref .. ": " .. (err or ""), vim.log.levels.WARN)
    end
    apply(sha, ref)
  end, dir)
end

return {
  {
    "lewis6991/gitsigns.nvim",
    opts = function(_, opts)
      local on_attach = opts.on_attach
      opts.on_attach = function(bufnr)
        if on_attach and on_attach(bufnr) == false then
          return false
        end
        vim.keymap.set("n", "<leader>ghP", function()
          toggle_base(bufnr)
        end, { buffer = bufnr, desc = "Toggle Diff Base (stack parent/origin)" })
      end
    end,
  },
}
