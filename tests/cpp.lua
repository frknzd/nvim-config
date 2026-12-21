-- Run: nvim --headless '+luafile tests/cpp.lua' '+qa!'
-- Compile commands for scratch C/C++ files (shared by clangd and <leader>cx).
local cpp = require("config.cpp")
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
dir = assert(vim.uv.fs_realpath(dir))

local function buffer(path, ft)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({}, path)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  vim.bo[buf].filetype = ft
  return buf
end

local ok, err = xpcall(function()
  local toolchains = cpp.toolchains()
  assert(#toolchains > 0, "No C/C++ toolchain found")
  local state = cpp.state()
  state.toolchain, state.cxx_std, state.c_std = toolchains[1].id, "c++23", "c17"

  local main = buffer(dir .. "/main.cpp", "cpp")
  local cmd = assert(cpp.compile_command(main))
  assert(cmd[1] == toolchains[1].cxx and vim.tbl_contains(cmd, "-std=c++23"), vim.inspect(cmd))
  assert(not vim.tbl_contains(cmd, "-x"), "Sources need no explicit language")
  assert(cpp.is_scratch(main), "Loose files are scratch files")

  local build, program = cpp.build_command(main, { "-g" })
  assert(build and program, "Sources are buildable")
  assert(build[#build - #(toolchains[1].link or {})] == program, vim.inspect(build))

  local c = buffer(dir .. "/c.c", "c")
  cmd = assert(cpp.compile_command(c))
  assert(cmd[1] == toolchains[1].cc and vim.tbl_contains(cmd, "-std=c17"), vim.inspect(cmd))
  build = assert(cpp.build_command(c))
  assert(not vim.tbl_contains(build, "-Wl,-rpath," .. "/opt/homebrew/opt/llvm/lib/c++"), "No libc++ for C")

  local header = buffer(dir .. "/util.h", "cpp")
  cmd = assert(cpp.compile_command(header))
  assert(vim.tbl_contains(cmd, "c++-header"), "C++ headers are parsed as C++")
  assert(cpp.build_command(header) == nil, "Headers are not buildable")

  vim.fn.writefile({}, dir .. "/.clangd")
  assert(not cpp.is_scratch(buffer(dir .. "/src/a.c", "c")), ".clangd projects keep their own flags")
  vim.fn.delete(dir .. "/.clangd")

  vim.fn.mkdir(dir .. "/proj", "p")
  vim.fn.writefile({}, dir .. "/proj/compile_flags.txt")
  assert(not cpp.is_scratch(buffer(dir .. "/proj/src/a.cpp", "cpp")), "Project flags win over scratch flags")
end, debug.traceback)

vim.fn.delete(dir, "rf")
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
