-- Base picked with <leader>ghP (shared by all buffers), nil = index.
local stack_ref ---@type string?
local stack_pending = false

return {
  {
    "lewis6991/gitsigns.nvim",
    opts = function(_, opts)
      local on_attach = opts.on_attach
      opts.on_attach = function(bufnr)
        if on_attach and on_attach(bufnr) == false then
          return false
        end

        local gs = require("gitsigns")
        local comparing_origin = false
        local pending = false
        vim.keymap.set("n", "<leader>gho", function()
          if pending then
            return
          end

          local base
          local next_origin = not comparing_origin
          if next_origin then
            -- Match the merge-base comparison used by Snacks' <leader>gD.
            local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(bufnr))
            local result = vim.system({ "git", "-C", dir, "merge-base", "HEAD", "origin" }, { text = true }):wait()
            if result.code ~= 0 then
              vim.notify("Could not find a merge base with origin: " .. vim.trim(result.stderr or ""), vim.log.levels.WARN)
              return
            end
            base = vim.trim(result.stdout)
          end

          pending = true
          gs.change_base(base, false, vim.schedule_wrap(function(err)
            pending = false
            if err then
              vim.notify(tostring(err), vim.log.levels.WARN)
              return
            end
            comparing_origin = next_origin
            vim.notify(comparing_origin and "Git signs: comparing with origin merge base" or "Git signs: comparing with index")
          end))
        end, { buffer = bufnr, desc = "Toggle Origin Diff Signs" })

        -- Signs, hunks and <leader>ghd in every buffer compare against where
        -- this branch left its stack parent (same base as <leader>gvp).
        vim.keymap.set("n", "<leader>ghP", function()
          if stack_pending then
            return
          end
          local function apply(sha, ref)
            stack_pending = true
            gs.change_base(sha, true, vim.schedule_wrap(function(err)
              stack_pending = false
              if err then
                vim.notify(tostring(err), vim.log.levels.WARN)
                return
              end
              stack_ref = ref
              vim.notify(ref and ("Git signs: comparing with stack parent " .. ref) or "Git signs: comparing with index")
            end))
          end

          if stack_ref then
            return apply(nil, nil)
          end
          local git_base = require("config.git_base")
          local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(bufnr))
          git_base.pick(function(ref)
            local sha, err = git_base.merge_base(ref, dir)
            if not sha then
              vim.notify("Could not find a merge base with " .. ref .. ": " .. (err or ""), vim.log.levels.WARN)
              return
            end
            apply(sha, ref)
          end, dir)
        end, { buffer = bufnr, desc = "Toggle Stack Parent Diff Signs" })
      end
    end,
  },
}
