-- diffview.nvim: tabpage-based git diff / file history viewer, under <leader>gv (unused by LazyVim).
-- Inside a view use diffview's own keys: <leader>b file panel, R refresh, q close (below).
return {
  {
    "sindrets/diffview.nvim",
    cmd = { "DiffviewOpen", "DiffviewClose", "DiffviewFileHistory" },
    keys = {
      {
        "<leader>gvv",
        function()
          if next(require("diffview.lib").views) == nil then
            vim.cmd("DiffviewOpen")
          else
            vim.cmd("DiffviewClose")
          end
        end,
        desc = "Toggle Diffview (working tree)",
      },
      { "<leader>gvs", "<cmd>DiffviewOpen --staged<cr>", desc = "Staged Changes" },
      {
        "<leader>gvm",
        "<cmd>DiffviewOpen origin/HEAD...HEAD --imply-local<cr>",
        desc = "Branch vs Default (PR review)",
      },
      {
        "<leader>gvp",
        function()
          require("config.git_base").pick(function(ref)
            vim.cmd("DiffviewOpen " .. ref .. "...HEAD --imply-local")
          end)
        end,
        desc = "Branch vs Stack Parent",
      },
      {
        "<leader>gvl",
        function()
          require("config.git_base").pick(function(ref)
            vim.cmd("DiffviewFileHistory --range=" .. ref .. "..HEAD")
          end)
        end,
        desc = "Stack Commits (one by one)",
      },
      { "<leader>gvh", "<cmd>DiffviewFileHistory %<cr>", desc = "File History (current file)" },
      { "<leader>gvH", "<cmd>DiffviewFileHistory<cr>", desc = "Repo History" },
      { "<leader>gvh", ":DiffviewFileHistory<cr>", mode = "x", desc = "Selection History" },
    },
    opts = {
      enhanced_diff_hl = true,
      view = {
        merge_tool = { layout = "diff3_mixed" },
      },
      -- `q` closes diffview from any of its windows (diffview removes these
      -- buffer-local maps again when the view closes).
      keymaps = {
        view = { { "n", "q", "<cmd>DiffviewClose<cr>", { desc = "Close Diffview" } } },
        file_panel = { { "n", "q", "<cmd>DiffviewClose<cr>", { desc = "Close Diffview" } } },
        file_history_panel = { { "n", "q", "<cmd>DiffviewClose<cr>", { desc = "Close Diffview" } } },
      },
    },
  },
  {
    "folke/which-key.nvim",
    opts = {
      spec = {
        { "<leader>gv", group = "diffview", mode = { "n", "x" } },
      },
    },
  },
}
