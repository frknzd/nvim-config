-- Invoked via run.sh --configured, without --clean or -l: exercise real LazyVim startup.
vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })
local plugins = require("lazy.core.config").plugins
for _, name in ipairs({ "nvim-dap-view", "nvim-dap-disasm", "nvim-dap-ui" }) do
  assert(not plugins[name], "unexpected debugger UI: " .. name)
end
-- Load by module, as for a language-plugin launch, before the harness can change runtimepath.
local dap = require("dap")
local handle = assert(require("rdbg").handle(), "rdbg not installed on first dap load")
assert(handle.dap == dap and package.loaded["nvim-dap-virtual-text"])
for _, lhs in ipairs({ "<F5>", "<leader>du", "<leader>dm", "<leader>dc", "<leader>dk" }) do
  assert(vim.fn.maparg(lhs, "n", false, true).callback, "missing mapping: " .. lhs)
end
assert(not package.loaded["dap-view"] and not package.loaded["dap-disasm"])
dofile("tests/rdbg-live/workspace.lua")
