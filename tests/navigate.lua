-- <C-h/j/k/l> from a sidebar's float goes by the split under it, and leaves nvim at the edge.
local calls = {}
vim.system = function(cmd)
  calls[#calls + 1] = table.concat(cmd, " ")
end
vim.env.TMUX, vim.env.WEZTERM_PANE = nil, nil
vim.fn.exepath = function()
  return "mmux"
end
package.loaded["config.navigate"] = nil
local navigate = require("config.navigate").navigate
local api = vim.api

vim.cmd("silent! only")
local code = api.nvim_get_current_win()
vim.cmd("topleft vsplit")
local side = api.nvim_get_current_win()
api.nvim_set_current_win(code)
local config = { relative = "win", win = side, row = 0, col = 0, width = 5, height = 5 }
local box = api.nvim_open_win(api.nvim_create_buf(false, true), false, config)
config.win = box
local list = api.nvim_open_win(api.nvim_create_buf(false, true), true, config)

navigate("h")
assert(api.nvim_get_current_win() == list and calls[1] == "mmux select-pane -L", "left edge leaves nvim")
navigate("l")
assert(api.nvim_get_current_win() == code and #calls == 1, "right goes to the code")
navigate("l")
assert(calls[2] == "mmux select-pane -R", "right edge leaves nvim")
