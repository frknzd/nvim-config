-- LazyVim installs rdbg and its mappings. Supply just the project launch target.
local dap = require("dap")
local rdbg = require("rdbg")
local root = vim.uv.fs_realpath(assert(vim.env.RDBG_CAPTURE_ROOT))
assert(vim.uv.fs_realpath(debug.getinfo(rdbg.setup, "S").source:sub(2)) == root .. "/lua/rdbg/init.lua")
assert(rdbg.handle().dap == dap and vim.g.colors_name == "groove")
-- A duplicate frame selection is indistinguishable in a screenshot.
local actions = rdbg.handle().actions
local dispatch = actions.dispatch
vim.g.rdbg_ui_opens = 0
function actions:dispatch(id, ...)
  if id == "row.open" then
    vim.g.rdbg_ui_opens = vim.g.rdbg_ui_opens + 1
  end
  return dispatch(self, id, ...)
end

dap.adapters["rdbg-ui"] = {
  type = "server",
  host = "127.0.0.1",
  port = "${port}",
  executable = { command = vim.env.RDBG_CODELLDB, args = { "--port", "${port}" }, detached = false },
}
dap.configurations.rust = {
  {
    name = "rdbg-ui",
    type = "rdbg-ui",
    request = "launch",
    program = vim.fn.getcwd() .. "/fixture",
    cwd = vim.fn.getcwd(),
    terminal = "integrated",
  },
}
