-- Pairs with ~/.tmux.conf (vim-tmux-navigator + tmux-mmux.conf) and ~/.mmux.conf,
-- so <C-h/j/k/l> crosses nvim splits -> tmux panes -> mmux app windows (and
-- nvim splits -> mmux directly when outside tmux). These `keys` entries take
-- over LazyVim's default <C-w>h/j/k/l window maps.
local navigate = require("config.navigate").navigate

return {
  {
    "christoomey/vim-tmux-navigator",
    init = function()
      vim.g.tmux_navigator_no_mappings = 1
    end,
    cmd = {
      "TmuxNavigatePrevious",
    },
    keys = {
      { "<C-h>", function() navigate("h") end, desc = "Go to Left Window/Pane" },
      { "<C-j>", function() navigate("j") end, desc = "Go to Lower Window/Pane" },
      { "<C-k>", function() navigate("k") end, desc = "Go to Upper Window/Pane" },
      { "<C-l>", function() navigate("l") end, desc = "Go to Right Window/Pane" },
      { "<C-\\>", "<cmd>TmuxNavigatePrevious<cr>", desc = "Go to Previous Window/Pane" },
    },
  },
}
