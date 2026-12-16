-- Pairs with ~/.tmux.conf (vim-tmux-navigator + tmux-mmux.conf) and ~/.mmux.conf,
-- so <C-h/j/k/l> crosses nvim splits -> tmux panes -> mmux app windows (and
-- nvim splits -> mmux directly when outside tmux). These `keys` entries take
-- over LazyVim's default <C-w>h/j/k/l window maps.
local dirs = {
  h = { flag = "L", edge = "left" },
  j = { flag = "D", edge = "bottom" },
  k = { flag = "U", edge = "top" },
  l = { flag = "R", edge = "right" },
}

local function find_mmux()
  local bin = vim.fn.exepath("mmux")
  if bin ~= "" then
    return bin
  end
  local local_bin = vim.fn.expand("~/.local/bin/mmux")
  if vim.fn.executable(local_bin) == 1 then
    return local_bin
  end
  return nil
end

local function navigate(dir)
  local spec = dirs[dir]
  local win = vim.api.nvim_get_current_win()
  pcall(vim.cmd, "wincmd " .. dir)
  if vim.api.nvim_get_current_win() ~= win then
    return
  end

  local mmux = find_mmux()
  local tmux = vim.env.TMUX
  if tmux and tmux ~= "" then
    local socket = vim.split(tmux, ",", { plain = true })[1]
    local pane = vim.env.TMUX_PANE
    if mmux then
      local cond = string.format("#{||:#{pane_at_%s},#{window_zoomed_flag}}", spec.edge)
      local at_edge = string.format('run-shell -b "%s select-pane -%s"', mmux, spec.flag)
      local in_tmux = pane and pane ~= ""
          and string.format("select-pane -t %s -%s", pane, spec.flag)
        or string.format("select-pane -%s", spec.flag)
      local cmd = { "tmux", "-S", socket, "if-shell" }
      if pane and pane ~= "" then
        vim.list_extend(cmd, { "-t", pane })
      end
      vim.list_extend(cmd, { "-F", cond, at_edge, in_tmux })
      vim.system(cmd)
    else
      local cmd = { "tmux", "-S", socket, "select-pane" }
      if pane and pane ~= "" then
        vim.list_extend(cmd, { "-t", pane })
      end
      table.insert(cmd, "-" .. spec.flag)
      vim.system(cmd)
    end
  elseif mmux then
    vim.system({ mmux, "select-pane", "-" .. spec.flag })
  end
end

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
