-- Pre-warm a hidden lazygit terminal for the current git root so `<leader>gg`
-- opens immediately instead of waiting for `lazygit -cd` and process startup.
local M = {}

local defaults = {
  configure = true,
  config = {
    os = { editPreset = "nvim-remote" },
    gui = {
      nerdFontsVersion = "3",
    },
  },
  theme_path = vim.fs.normalize(vim.fn.stdpath("cache") .. "/lazygit-theme.yml"),
  -- stylua: ignore
  theme = {
    [241]                      = { fg = "Special" },
    activeBorderColor          = { fg = "MatchParen", bold = true },
    cherryPickedCommitBgColor  = { fg = "Identifier" },
    cherryPickedCommitFgColor  = { fg = "Function" },
    defaultFgColor             = { fg = "Normal" },
    inactiveBorderColor        = { fg = "FloatBorder" },
    optionsTextColor           = { fg = "Function" },
    searchingActiveBorderColor = { fg = "MatchParen", bold = true },
    selectedLineBgColor        = { bg = "Visual" },
    unstagedChangesColor       = { fg = "DiagnosticError" },
  },
  win = {
    style = "lazygit",
  },
}

local dirty = true
local config_dir ---@type string?
local warm ---@type { cwd: string, win: snacks.win, buf: integer, job_id: integer }?
local active ---@type { cwd: string, win: snacks.win }?
local warming_cwd ---@type string?
local setup_done = false

---@param path string?
---@return string?
local function norm(path)
  if not path or path == "" then
    return nil
  end
  return vim.fs.normalize(path)
end

---@param dir string?
---@return boolean
local function is_git_repo(dir)
  if not dir or vim.fn.isdirectory(dir) ~= 1 then
    return false
  end
  return vim.fs.find(".git", { path = dir, upward = true })[1] ~= nil
end

---@param v { fg?: string, bg?: string, bold?: boolean }
---@return string[]
local function get_color(v)
  local color = {}
  for _, c in ipairs({ "fg", "bg" }) do
    if v[c] then
      local hl = vim.api.nvim_get_hl(0, { name = v[c], link = false })
      local hl_color = c == "fg" and (hl and (hl.fg or hl.foreground)) or (hl and (hl.bg or hl.background))
      if hl_color then
        table.insert(color, string.format("#%06x", hl_color))
      end
    end
  end
  if v.bold then
    table.insert(color, "bold")
  end
  return color
end

---@param opts snacks.lazygit.Config
local function update_theme(opts)
  local theme = {}
  for k, v in pairs(opts.theme or {}) do
    if type(k) == "number" then
      local color = get_color(v)
      if color[1] then
        pcall(io.write, ("\27]4;%d;%s\7"):format(k, color[1]))
      end
    else
      theme[k] = get_color(v)
    end
  end

  local config = vim.tbl_deep_extend("force", { gui = { theme = theme } }, opts.config or {})

  local function yaml_val(val)
    if type(val) == "boolean" then
      return tostring(val)
    end
    return type(val) == "string" and not val:find("^\"'`") and ("%q"):format(val) or val
  end

  local function to_yaml(tbl, indent)
    indent = indent or 0
    local lines = {}
    for k, v in pairs(tbl) do
      table.insert(lines, string.rep(" ", indent) .. k .. (type(v) == "table" and ":" or ": " .. yaml_val(v)))
      if type(v) == "table" then
        if vim.islist(v) then
          for _, item in ipairs(v) do
            table.insert(lines, string.rep(" ", indent + 2) .. "- " .. yaml_val(item))
          end
        else
          vim.list_extend(lines, to_yaml(v, indent + 2))
        end
      end
    end
    return lines
  end

  vim.fn.mkdir(vim.fs.dirname(opts.theme_path), "p")
  vim.fn.writefile(to_yaml(config), opts.theme_path)
  dirty = false
end

---@param opts snacks.lazygit.Config
---@param dir string?
local function apply_env(opts, dir)
  if not dir or dir == "" then
    return
  end
  local config_files = vim.tbl_filter(function(v)
    return v:match("%S")
  end, vim.split(vim.env.LG_CONFIG_FILE or "", ",", { plain = true }))

  if #config_files == 0 then
    local default_config = vim.fs.normalize(dir .. "/config.yml")
    if vim.uv.fs_stat(default_config) then
      config_files[1] = default_config
    end
  end

  if not vim.tbl_contains(config_files, opts.theme_path) then
    table.insert(config_files, opts.theme_path)
  end

  vim.env.LG_CONFIG_FILE = table.concat(config_files, ",")
end

---@param cb fun(dir?: string)
local function resolve_config_dir(cb)
  if config_dir then
    return cb(config_dir)
  end
  vim.system({ "lazygit", "-cd" }, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 and res.stdout then
        local first = vim.trim(vim.split(res.stdout, "\n", { plain = true })[1] or "")
        if first ~= "" then
          config_dir = first
        end
      end
      cb(config_dir)
    end)
  end)
end

---@param entry { win: snacks.win, buf: integer, job_id: integer }?
---@return boolean
local function is_alive(entry)
  return entry ~= nil
    and entry.win:buf_valid()
    and entry.job_id > 0
    and vim.fn.jobwait({ entry.job_id }, 0)[1] == -1
end

---@param dim number?
---@param total integer
---@return integer
local function resolve_dim(dim, total)
  if not dim or dim == 0 then
    return total
  end
  if dim > 0 and dim < 1 then
    return math.max(1, math.floor(total * dim))
  end
  return math.min(total, math.floor(dim))
end

function M.dispose()
  warming_cwd = nil
  local entry = warm
  warm = nil
  if not entry then
    return
  end
  if entry.job_id > 0 then
    pcall(vim.fn.jobstop, entry.job_id)
  end
  if entry.buf and vim.api.nvim_buf_is_valid(entry.buf) then
    pcall(vim.api.nvim_buf_delete, entry.buf, { force = true })
  end
  pcall(function()
    entry.win:close()
  end)
end

---@param cwd? string
local function schedule_warm(cwd)
  if #vim.api.nvim_list_uis() == 0 then
    return
  end
  vim.defer_fn(function()
    M.prewarm(cwd or LazyVim.root.git())
  end, 300)
end

---@param cwd? string
function M.prewarm(cwd)
  if vim.fn.executable("lazygit") ~= 1 then
    return
  end
  cwd = norm(cwd or LazyVim.root.git())
  if not is_git_repo(cwd) then
    return
  end
  if warm and warm.cwd == cwd and is_alive(warm) and not dirty then
    return
  end
  if warming_cwd == cwd then
    return
  end
  warming_cwd = cwd

  -- Make sure snacks' lazygit style is registered before resolving window opts.
  require("snacks.lazygit")
  local opts = Snacks.config.get("lazygit", defaults)

  resolve_config_dir(function(dir)
    if warming_cwd ~= cwd then
      return
    end
    warming_cwd = nil

    if warm and warm.cwd == cwd and is_alive(warm) and not dirty then
      return
    end
    M.dispose()

    if opts.configure then
      if dirty then
        update_theme(opts)
      end
      apply_env(opts, dir)
    end

    local win_opts = Snacks.win.resolve("terminal", {
      position = "float",
    }, opts.win, { show = false })
    win_opts = vim.deepcopy(win_opts)
    win_opts.wo = win_opts.wo or {}
    win_opts.wo.winbar = win_opts.wo.winbar or ""

    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = "snacks_terminal"
    vim.b[buf].snacks_terminal = { cmd = { "lazygit" }, id = 1, cwd = cwd }

    win_opts.buf = buf
    local win = Snacks.win(win_opts)
    win.buf = buf
    win.scratch_buf = buf

    local width = resolve_dim(win_opts.width, vim.o.columns)
    local height = resolve_dim(win_opts.height, vim.o.lines)

    local job_id = -1
    vim.api.nvim_buf_call(buf, function()
      job_id = vim.fn.jobstart({ "lazygit" }, {
        cwd = cwd,
        term = true,
        width = width,
        height = height,
      })
    end)

    if job_id <= 0 then
      if vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
      return
    end

    local entry = { cwd = cwd, win = win, buf = buf, job_id = job_id }
    warm = entry

    win:on("BufEnter", function()
      if warm ~= entry then
        vim.cmd.startinsert()
      end
    end, { buf = true })

    win:on("TermClose", function()
      if warm == entry then
        warm = nil
        if vim.api.nvim_buf_is_valid(buf) then
          pcall(vim.api.nvim_buf_delete, buf, { force = true })
        end
        return
      end
      if active and active.win == win then
        active = nil
      end
      if type(vim.v.event) == "table" and vim.v.event.status ~= 0 then
        Snacks.notify.error("Terminal exited with code " .. vim.v.event.status .. ".\nCheck for any errors.")
        return
      end
      win:close()
      vim.cmd.checktime()
      schedule_warm(cwd)
    end, { buf = true })

    win:on("BufWipeout", function()
      if warm == entry then
        warm = nil
      end
      if active and active.win == win then
        active = nil
      end
      vim.schedule(function()
        win:close()
      end)
    end, { buf = true })
  end)
end

---@param opts? snacks.lazygit.Config
---@return snacks.win
function M.open(opts)
  opts = opts or {}
  local cwd = norm(opts.cwd or vim.fn.getcwd(0))

  if active and active.cwd == cwd and active.win:buf_valid() and not opts.args then
    return active.win:toggle()
  end

  if not opts.args and warm and warm.cwd == cwd and is_alive(warm) then
    local entry = warm
    warm = nil
    active = { cwd = cwd, win = entry.win }

    entry.win:show()
    vim.cmd.startinsert()
    vim.cmd("noh")
    -- Refresh git status immediately in case files changed since pre-warming.
    pcall(vim.api.nvim_chan_send, entry.job_id, "R")
    return entry.win
  end

  local win = Snacks.lazygit(opts)
  if win and not opts.args then
    win:on("TermClose", function()
      if type(vim.v.event) == "table" and vim.v.event.status == 0 then
        schedule_warm(cwd)
      end
    end, { buf = true })
  end
  return win
end

function M.setup()
  if setup_done then
    return
  end
  setup_done = true

  local group = vim.api.nvim_create_augroup("lazygit_prewarm", { clear = true })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      dirty = true
      if warm then
        local cwd = warm.cwd
        M.dispose()
        schedule_warm(cwd)
      end
    end,
  })

  vim.api.nvim_create_autocmd("ExitPre", {
    group = group,
    callback = function()
      M.dispose()
      if active and active.win then
        pcall(function()
          active.win:close()
        end)
        active = nil
      end
    end,
  })

  if vim.v.vim_did_enter == 1 then
    schedule_warm()
  else
    vim.api.nvim_create_autocmd("User", {
      group = group,
      pattern = "VeryLazy",
      once = true,
      callback = function()
        schedule_warm()
      end,
    })
  end
end

return M
