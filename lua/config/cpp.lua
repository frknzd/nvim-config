-- C/C++ toolchain selection, single-file build/run/debug, and matching clangd flags.
--
-- Files outside a project (no clangd configuration or compile flags found upward) are
-- "scratch" files. For those, clangd is told the exact command that <leader>cx uses, via its
-- `compilationDatabaseChanges` setting, so diagnostics match the selected compiler and standard.
-- `--query-driver` (see plugins/cpp.lua) lets clangd read GCC's libstdc++ include paths.
local M = {}

local uv = vim.uv
local brew = vim.env.HOMEBREW_PREFIX or "/opt/homebrew"
local llvm = brew .. "/opt/llvm"

M.cxx_standards = { "c++2c", "c++23", "c++20", "c++17" }
M.c_standards = { "c2y", "c23", "c17", "c11" }

local function executable(path)
  return vim.fn.executable(path) == 1
end

-- Newest Homebrew GCC, e.g. /opt/homebrew/bin/g++-16 (`/usr/bin/g++` is Apple clang).
local function newest_gcc()
  local best
  for _, path in ipairs(vim.fn.glob(brew .. "/bin/g++-*", false, true)) do
    local version = tonumber(path:match("g%+%+%-(%d+)$"))
    if version and (not best or version > best) then
      best = version
    end
  end
  return best
end

local os_version ---@type string|false|nil
local function macos_version()
  if os_version == nil then
    local out = vim.fn.system({ "sw_vers", "-productVersion" })
    os_version = vim.v.shell_error == 0 and vim.trim(out) or false
  end
  return os_version or nil
end

---@class CppToolchain
---@field id string
---@field name string
---@field cc string
---@field cxx string
---@field link? string[] extra flags for linking C++ only

---@return CppToolchain[]
function M.toolchains()
  local list = {}
  if executable(llvm .. "/bin/clang++") then
    -- Link Homebrew's libc++ so library features match its headers. Matching the deployment
    -- target to the running OS silences "dylib built for newer macOS" linker warnings.
    local lib = llvm .. "/lib/c++"
    local link = { "-L" .. lib, "-Wl,-rpath," .. lib }
    local os = macos_version()
    if os then
      table.insert(link, 1, "-mmacosx-version-min=" .. os)
    end
    list[#list + 1] =
      { id = "llvm", name = "Homebrew Clang", cc = llvm .. "/bin/clang", cxx = llvm .. "/bin/clang++", link = link }
  end
  local gcc = newest_gcc()
  if gcc then
    list[#list + 1] = {
      id = "gcc",
      name = "Homebrew GCC " .. gcc,
      cc = ("%s/bin/gcc-%d"):format(brew, gcc),
      cxx = ("%s/bin/g++-%d"):format(brew, gcc),
    }
  end
  if executable("/usr/bin/clang++") then
    list[#list + 1] = { id = "apple", name = "Apple Clang", cc = "/usr/bin/clang", cxx = "/usr/bin/clang++" }
  end
  return list
end

-- Persisted selection ------------------------------------------------------------------------

local state_file = vim.fn.stdpath("state") .. "/cpp-toolchain.json"
local defaults = { toolchain = "llvm", cxx_std = "c++2c", c_std = "c23" }
local state

function M.state()
  if not state then
    state = vim.deepcopy(defaults)
    local ok, data = pcall(function()
      return vim.json.decode(table.concat(vim.fn.readfile(state_file), "\n"))
    end)
    if ok and type(data) == "table" then
      state = vim.tbl_extend("force", state, data)
    end
  end
  return state
end

local function save()
  vim.fn.mkdir(vim.fs.dirname(state_file), "p")
  vim.fn.writefile({ vim.json.encode(M.state()) }, state_file)
end

---@return CppToolchain?
function M.toolchain()
  local list = M.toolchains()
  for _, tc in ipairs(list) do
    if tc.id == M.state().toolchain then
      return tc
    end
  end
  return list[1]
end

-- Commands -----------------------------------------------------------------------------------

local sources = { c = true, cc = true, cpp = true, cxx = true, ["c++"] = true }

local function is_source(file)
  return sources[vim.fn.fnamemodify(file, ":e")] == true
end

local function lang(buf)
  return vim.bo[buf].filetype == "c" and "c" or "cpp"
end

--- Compile command (without output/link flags) for a buffer, as used by both clangd and builds.
---@return string[]?
function M.compile_command(buf)
  local tc = M.toolchain()
  local file = vim.api.nvim_buf_get_name(buf)
  if not tc or file == "" then
    return nil
  end
  local c = lang(buf) == "c"
  local cmd = { c and tc.cc or tc.cxx, "-std=" .. (c and M.state().c_std or M.state().cxx_std), "-Wall", "-Wextra" }
  -- Headers: make the language explicit, `.h` is otherwise parsed as C.
  if not is_source(file) then
    vim.list_extend(cmd, { "-x", c and "c-header" or "c++-header" })
  end
  cmd[#cmd + 1] = file
  return cmd
end

local project_markers = { ".clangd", "compile_commands.json", "compile_flags.txt", "build/compile_commands.json" }

function M.is_scratch(buf)
  local file = vim.api.nvim_buf_get_name(buf)
  if file == "" or vim.bo[buf].buftype ~= "" then
    return false
  end
  return #vim.fs.find(project_markers, { path = vim.fs.dirname(file), upward = true, limit = 1 }) == 0
end

-- clangd -------------------------------------------------------------------------------------

local function clangd_clients(buf)
  return vim.lsp.get_clients({ name = "clangd", bufnr = buf })
end

--- Tell clangd the compile command for a scratch buffer (no-op for project files).
function M.sync_clangd(buf)
  if not M.is_scratch(buf) then
    return
  end
  local cmd = M.compile_command(buf)
  if not cmd then
    return
  end
  local file = vim.api.nvim_buf_get_name(buf)
  local changes = { [file] = { workingDirectory = vim.fs.dirname(file), compilationCommand = cmd } }
  for _, client in ipairs(clangd_clients(buf)) do
    client:notify("workspace/didChangeConfiguration", { settings = { compilationDatabaseChanges = changes } })
  end
end

local function sync_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.tbl_contains({ "c", "cpp" }, vim.bo[buf].filetype) then
      M.sync_clangd(buf)
    end
  end
end

-- Build / run / debug ------------------------------------------------------------------------

local term_buf ---@type integer?

-- Right-hand terminal split, like the Rust runnables. <Esc> or q closes it.
local function terminal(cmd, cwd)
  if term_buf and vim.api.nvim_buf_is_valid(term_buf) then
    vim.api.nvim_buf_delete(term_buf, { force = true })
  end
  local buf = vim.api.nvim_create_buf(false, true)
  term_buf = buf
  vim.api.nvim_open_win(buf, true, {
    split = "right",
    win = -1,
    width = math.max(60, math.floor(vim.o.columns * 0.38)),
  })
  for _, key in ipairs({ "<Esc>", "q" }) do
    vim.keymap.set("n", key, "<cmd>close<cr>", { buffer = buf, nowait = true })
  end
  vim.fn.jobstart(cmd, { term = true, cwd = cwd })
end

local function output_path(file)
  local dir = vim.fn.stdpath("cache") .. "/cpp-run"
  vim.fn.mkdir(dir, "p")
  -- Hash the full path so same-named files in different dirs don't collide.
  return ("%s/%s-%s"):format(dir, vim.fn.fnamemodify(file, ":t:r"), vim.fn.sha256(file):sub(1, 8))
end

---@return string[]? cmd, string? program
function M.build_command(buf, extra)
  local file = vim.api.nvim_buf_get_name(buf)
  if not is_source(file) then
    return nil
  end
  local cmd = assert(M.compile_command(buf))
  local program = output_path(file)
  table.remove(cmd) -- file, re-added after the flags
  vim.list_extend(cmd, extra or {})
  vim.list_extend(cmd, { file, "-o", program })
  if lang(buf) == "cpp" then
    vim.list_extend(cmd, M.toolchain().link or {})
  end
  return cmd, program
end

local function prepare(buf, extra)
  if vim.bo[buf].modified then
    vim.cmd("silent write")
  end
  local cmd, program = M.build_command(buf, extra)
  if not cmd then
    vim.notify("Not a C/C++ source file", vim.log.levels.WARN)
  end
  return cmd, program
end

--- Compile the current file with the selected toolchain and run it in a terminal split.
function M.run()
  local buf = vim.api.nvim_get_current_buf()
  local cmd, program = prepare(buf, { "-g", "-fdiagnostics-color=always" })
  if not cmd then
    return
  end
  local shell = ("printf '\\033[2m%%s\\033[0m\\n' %s && %s && %s"):format(
    vim.fn.shellescape(M.toolchain().name .. ": " .. table.concat(cmd, " ")),
    table.concat(vim.tbl_map(vim.fn.shellescape, cmd), " "),
    vim.fn.shellescape(program)
  )
  terminal(shell, vim.fs.dirname(vim.api.nvim_buf_get_name(buf)))
end

--- Compile the current file unoptimized and start it under codelldb.
function M.debug()
  local buf = vim.api.nvim_get_current_buf()
  local cmd, program = prepare(buf, { "-g", "-O0" })
  if not cmd then
    return
  end
  local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(buf))
  vim.system(cmd, { cwd = dir, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        vim.notify(res.stderr, vim.log.levels.ERROR, { title = "Build failed" })
        return
      end
      require("dap").run({
        type = "codelldb",
        request = "launch",
        name = vim.fs.basename(program),
        program = program,
        cwd = dir,
      })
    end)
  end)
end

-- Selection UI -------------------------------------------------------------------------------

local function describe()
  local tc = M.toolchain()
  return ("%s  ·  %s  ·  %s"):format(tc and tc.name or "none", M.state().cxx_std, M.state().c_std)
end

local function select_toolchain(done)
  vim.ui.select(M.toolchains(), {
    prompt = "C/C++ compiler",
    format_item = function(tc)
      local version = vim.fn.systemlist({ tc.cxx, "--version" })[1] or ""
      return ("%s%s  (%s)"):format(tc.id == M.state().toolchain and "● " or "  ", tc.name, version)
    end,
  }, function(tc)
    if tc then
      M.state().toolchain = tc.id
    end
    done()
  end)
end

local function select_std(key, list, prompt, done)
  vim.ui.select(list, {
    prompt = prompt,
    format_item = function(std)
      return (std == M.state()[key] and "● " or "  ") .. std
    end,
  }, function(std)
    if std then
      M.state()[key] = std
    end
    done()
  end)
end

function M.select()
  local function finish()
    save()
    sync_all()
    vim.notify(describe(), vim.log.levels.INFO, { title = "C/C++ toolchain" })
  end
  vim.ui.select({ "Compiler", "C++ standard", "C standard" }, { prompt = "C/C++: " .. describe() }, function(choice)
    if choice == "Compiler" then
      select_toolchain(finish)
    elseif choice == "C++ standard" then
      select_std("cxx_std", M.cxx_standards, "C++ standard", finish)
    elseif choice == "C standard" then
      select_std("c_std", M.c_standards, "C standard", finish)
    end
  end)
end

function M.setup()
  vim.api.nvim_create_user_command("CppToolchain", M.select, { desc = "Select C/C++ compiler and standard" })
  vim.api.nvim_create_user_command("CppRun", M.run, { desc = "Build and run current C/C++ file" })
  vim.api.nvim_create_user_command("CppDebug", M.debug, { desc = "Build and debug current C/C++ file" })

  local group = vim.api.nvim_create_augroup("config_cpp", { clear = true })
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(ev)
      local client = vim.lsp.get_client_by_id(ev.data.client_id)
      if client and client.name == "clangd" then
        M.sync_clangd(ev.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = { "c", "cpp" },
    callback = function(ev)
      local function map(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, { buffer = ev.buf, desc = desc })
      end
      map("<leader>cx", M.run, "Build & Run File (C/C++)")
      map("<leader>cX", M.debug, "Build & Debug File (C/C++)")
      map("<leader>cv", M.select, "Select Compiler/Standard (C/C++)")
    end,
  })
end

return M
