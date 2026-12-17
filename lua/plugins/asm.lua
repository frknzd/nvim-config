-- Assembly tooling:
--   * splitasm.nvim: objdump of the built binary in a right split, cursor-synced with the source.
--     <leader>cx builds the current Cargo package first and opens its binary (`:SplitAsmOpen <path>`
--     works for anything else). In the asm split: q close, r reload, s toggle sync.
--   * asmdoc (lua/asmdoc): K on an instruction shows its docs from godbolt.org, in splitasm and
--     in the debugger's Disassembly tab.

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

--- splitasm runs a fixed objdump command line; wrap its dump step to add `--dsym` on macOS.
local function patch_dsym()
  local runtime = require("splitasm.runtime")
  local orig = runtime.get_objdump_output
  runtime.get_objdump_output = function(config, exe)
    local dwarf = ensure_dsym(exe)
    if not dwarf then
      return orig(config, exe)
    end
    -- Same flags as splitasm's LLVM backend (macOS `objdump` is LLVM's) plus --dsym.
    local cmd = { "objdump", "-d", "-M", "intel", "--no-show-raw-insn", "-l", "-C", "--dsym=" .. dwarf, exe }
    local res = vim.system(cmd, { text = true }):wait()
    if res.code == 0 then
      return res.stdout
    end
    return orig(config, exe)
  end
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
      if is_mac then
        patch_dsym()
      end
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
