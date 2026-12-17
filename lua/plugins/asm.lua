-- Assembly tooling:
--   * splitasm.nvim: objdump of the built binary in a right split, cursor-synced with the source.
--     <leader>cx builds the current Cargo package first and opens its binary (`:SplitAsmOpen <path>`
--     works for anything else). In the asm split: q close, r reload, s toggle sync.
--     Shows only your project's functions (`:SplitAsmScope` toggles all); dumps are cached.
--   * asmdoc (lua/asmdoc): K on an instruction shows its docs (Compiler Explorer's tables, cached
--     locally), in splitasm and in the debugger's Disassembly tab.

local is_mac = vim.uv.os_uname().sysname == "Darwin"

--- macOS keeps DWARF out of the linked binary (in the .o files, or a .dSYM), so `objdump -l` finds
--- no source lines and splitasm cannot map asm to source. Build/refresh the .dSYM and point objdump
--- at it. Returns the DWARF file inside the bundle, or nil.
---@param exe string
local function ensure_dsym(exe)
  local dwarf = vim.fs.joinpath(exe .. ".dSYM", "Contents", "Resources", "DWARF", vim.fs.basename(exe))
  local exe_stat, dwarf_stat = vim.uv.fs_stat(exe), vim.uv.fs_stat(dwarf)
  if not exe_stat then
    return nil
  end
  if not dwarf_stat or dwarf_stat.mtime.sec < exe_stat.mtime.sec then
    local res = vim.system({ "dsymutil", exe }, { text = true }):wait()
    if res.code ~= 0 then
      return nil
    end
  end
  return vim.uv.fs_stat(dwarf) and dwarf or nil
end

--- Root of the project an executable belongs to (workspace root for Cargo: the dir with Cargo.lock).
---@param exe string
local function project_root(exe)
  return vim.fs.root(vim.fs.dirname(exe), { "Cargo.lock", "Cargo.toml", ".git" })
end

--- Keep only the functions that have line info inside `root` (your code, plus std code inlined into
--- it). A Rust binary is ~100k lines of objdump, nearly all std; this is what makes splitasm slow.
---@param text string
---@param root string
---@return string|nil filtered text, or nil when nothing matched (e.g. no debug info)
local function filter_project(text, root)
  local function norm(path)
    return is_mac and path:lower() or path -- APFS is case-insensitive: ~/workspace == ~/Workspace
  end
  local prefix = norm(root) .. "/"
  local out, block, keep, kept = {}, nil, false, 0
  local function flush()
    if block and keep then
      vim.list_extend(out, block)
      out[#out + 1] = ""
      kept = kept + 1
    end
    block, keep = nil, false
  end
  for line in vim.gsplit(text, "\n", { plain = true }) do
    if block then
      if line == "" then
        flush()
      else
        block[#block + 1] = line
        if not keep then
          -- LLVM: "; /path/file.rs:12"; GNU: "/path/file.rs:12"
          local path = line:match("^;?%s*(/[^:]+):%d+")
          if path and vim.startswith(norm(path), prefix) then
            keep = true
          end
        end
      end
    elseif line:match("^%x+ <.*>:$") then
      block = { line }
    elseif kept == 0 and line ~= "" then
      out[#out + 1] = line -- file header ("…: file format …", "Disassembly of section …")
    end
  end
  flush()
  return kept > 0 and table.concat(out, "\n") or nil
end

local cache_dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "splitasm")
local memo = {} ---@type table<string, { key: string, text: string }>

--- splitasm runs objdump on every open/refresh and parses the whole output. Wrap its dump step:
--- add `--dsym` on macOS, keep only project functions (`:SplitAsmScope` toggles), and cache the
--- result per binary in memory and on disk, keyed by size + mtime, so reopening is instant.
local function patch_runtime()
  local runtime = require("splitasm.runtime")
  local orig = runtime.get_objdump_output

  local function dump(config, exe)
    local dwarf = is_mac and ensure_dsym(exe)
    if dwarf then
      -- Same flags as splitasm's LLVM backend (macOS `objdump` is LLVM's) plus --dsym.
      local cmd = { "objdump", "-d", "-M", "intel", "--no-show-raw-insn", "-l", "-C", "--dsym=" .. dwarf, exe }
      local res = vim.system(cmd, { text = true }):wait()
      if res.code == 0 then
        return res.stdout
      end
    end
    return orig(config, exe)
  end

  runtime.get_objdump_output = function(config, exe)
    local stat = vim.uv.fs_stat(exe)
    if not stat then
      return orig(config, exe)
    end
    local all = vim.g.splitasm_all_functions == true
    local key = table.concat({ stat.size, stat.mtime.sec, stat.mtime.nsec, all and "all" or "project" }, ":")
    local file = vim.fs.joinpath(cache_dir, vim.fn.sha256(exe) .. ".txt")

    if memo[exe] and memo[exe].key == key then
      return memo[exe].text
    end
    local fd = io.open(file, "r")
    if fd then
      local header = fd:read("*l")
      if header == key then
        local text = fd:read("*a")
        fd:close()
        memo[exe] = { key = key, text = text }
        return text
      end
      fd:close()
    end

    local text = dump(config, exe)
    if not text then
      return nil
    end
    local root = not all and project_root(exe)
    text = root and filter_project(text, root) or text

    memo[exe] = { key = key, text = text }
    vim.fn.mkdir(cache_dir, "p")
    fd = io.open(file, "w")
    if fd then
      fd:write(key, "\n", text)
      fd:close()
    end
    return text
  end

  vim.api.nvim_create_user_command("SplitAsmScope", function()
    vim.g.splitasm_all_functions = not vim.g.splitasm_all_functions
    local scope = vim.g.splitasm_all_functions and "all functions" or "project functions only"
    vim.notify("SplitAsm: " .. scope .. " (press r in the asm split to reload)", vim.log.levels.INFO)
  end, { desc = "SplitAsm: toggle project-only / all functions" })
end

--- Build the Cargo package that owns the current file and open its binary in splitasm.
local function open_cargo()
  local file = vim.api.nvim_buf_get_name(0)
  local root = vim.fs.root(0, "Cargo.toml")
  if not root then
    vim.cmd("SplitAsmOpen")
    return
  end
  vim.notify("cargo build…", vim.log.levels.INFO, { title = "splitasm" })
  vim.system(
    { "cargo", "build", "--message-format=json-render-diagnostics" },
    { cwd = root, text = true },
    vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        vim.notify("cargo build failed:\n" .. (res.stderr or ""), vim.log.levels.ERROR, { title = "splitasm" })
        return
      end
      local exes, seen = {}, {}
      for line in vim.gsplit(res.stdout or "", "\n", { plain = true, trimempty = true }) do
        local ok, msg = pcall(vim.json.decode, line)
        if ok and type(msg) == "table" and msg.reason == "compiler-artifact" and type(msg.executable) == "string" then
          if not seen[msg.executable] then
            seen[msg.executable] = true
            exes[#exes + 1] = msg.executable
          end
        end
      end
      local function open(exe)
        if exe and vim.api.nvim_buf_get_name(0) == file then
          require("splitasm").open(exe)
        end
      end
      if #exes == 0 then
        vim.notify("No binary target in " .. root .. "; use :SplitAsmOpen <path>", vim.log.levels.WARN, {
          title = "splitasm",
        })
      elseif #exes == 1 then
        open(exes[1])
      else
        vim.ui.select(exes, {
          prompt = "Binary to disassemble",
          format_item = function(p)
            return vim.fs.basename(p)
          end,
        }, open)
      end
    end)
  )
end

return {
  {
    "NickTsaizer/splitasm.nvim",
    cmd = {
      "SplitAsm",
      "SplitAsmOpen",
      "SplitAsmSetup",
      "SplitAsmConfig",
      "SplitAsmToggleSync",
      "SplitAsmToggleLineNumbers",
      "SplitAsmToggleHideAddress",
    },
    keys = {
      { "<leader>cx", open_cargo, desc = "Assembly View (SplitAsm)" },
    },
    opts = {
      auto_sync = true,
      source_row_colors = true,
      show_line_numbers = true,
    },
    config = function(_, opts)
      require("splitasm").setup(opts)
      patch_runtime()
    end,
  },

  {
    "asmdoc",
    virtual = true,
    event = "VeryLazy",
    opts = { filetypes = { "asm", "dap-disassembly" } },
    config = function(_, opts)
      require("asmdoc").setup(opts)
    end,
  },

  {
    "nvim-treesitter/nvim-treesitter",
    opts = { ensure_installed = { "asm" } },
  },
}
