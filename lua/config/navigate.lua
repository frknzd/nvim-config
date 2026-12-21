-- <C-h/j/k/l> navigation: nvim splits -> tmux panes -> mmux app windows (see plugins/tmux.lua).
-- A module so other buffers (debugger REPL/console) can map the same movement in insert/terminal mode.
local M = {}

local dirs = {
  h = { flag = "L", edge = "left", wezterm = "Left" },
  j = { flag = "D", edge = "bottom", wezterm = "Down" },
  k = { flag = "U", edge = "top", wezterm = "Up" },
  l = { flag = "R", edge = "right", wezterm = "Right" },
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

function M.navigate(dir)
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
  elseif vim.env.WEZTERM_PANE and vim.env.WEZTERM_PANE ~= "" and vim.fn.executable("wezterm") == 1 then
    -- WezTerm (Windows stand-in for tmux): move to the neighbouring pane, or hand
    -- over to mmux at the edge, like the tmux branch above.
    local pane = vim.env.WEZTERM_PANE
    vim.system(
      { "wezterm", "cli", "get-pane-direction", "--pane-id", pane, spec.wezterm },
      { text = true },
      function(res)
        local neighbour = vim.trim(res.stdout or "")
        if res.code == 0 and neighbour ~= "" then
          vim.system({ "wezterm", "cli", "activate-pane-direction", "--pane-id", pane, spec.wezterm })
        elseif mmux then
          vim.system({ mmux, "select-pane", "-" .. spec.flag })
        end
      end
    )
  elseif mmux then
    vim.system({ mmux, "select-pane", "-" .. spec.flag })
  end
end

return M
