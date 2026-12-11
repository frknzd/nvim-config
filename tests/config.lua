-- Run: nvim --headless '+luafile tests/config.lua' '+qa!'
local config = require("lazy.core.config")
local plugin = require("lazy.core.plugin")
local opts = plugin.values(config.plugins["nvim-lspconfig"], "opts", false)
local root_dir = opts.servers.clojure_lsp.root_dir
local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary, "p")
temporary = assert(vim.uv.fs_realpath(temporary))

local function file(path)
  local name = temporary .. "/" .. path
  vim.fn.mkdir(vim.fs.dirname(name), "p")
  vim.fn.writefile({}, name)
  return name
end

local function root(path)
  local buf = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_name(buf, path)
  local result
  root_dir(buf, function(dir)
    result = dir
  end)
  vim.api.nvim_buf_delete(buf, { force = true })
  return result
end

local ok, err = xpcall(function()
  file("personal/.lsp/config.edn")
  file("personal/project/deps.edn")
  assert(
    root(file("personal/project/src/core.clj")) == temporary .. "/personal/project",
    "Non-Git projects must not inherit personal LSP config"
  )
  assert(root(file("personal/loose/core.clj")) == nil, "Loose files must not inherit personal LSP config")

  local called = false
  local log = vim.api.nvim_create_buf(false, false) -- buftype is still "" when FileType fires
  vim.api.nvim_buf_set_name(log, temporary .. "/personal/project/conjure-log-1.cljc")
  root_dir(log, function()
    called = true
  end)
  vim.api.nvim_buf_delete(log, { force = true })
  assert(not called, "Non-file buffers (Conjure log) must not start clojure-lsp")

  vim.fn.mkdir(temporary .. "/repo/.git", "p")
  file("repo/.lsp/config.edn")
  file("repo/module/.lsp/config.edn")
  file("repo/module/project.clj")
  assert(root(file("repo/module/src/core.clj")) == temporary .. "/repo", "The outermost repository LSP config must win")

  assert(vim.g["conjure#mapping#doc_word"] == "K", "Preserve LazyVim's Conjure init")
  assert(vim.g["conjure#mapping#def_word"] == "gd", "Preserve LSP navigation preferences")
  assert(
    #vim.api.nvim_get_autocmds({ event = "BufWinEnter", pattern = "conjure-log-*" }) > 0,
    "Preserve Conjure log setup"
  )
  assert(
    #vim.api.nvim_get_autocmds({ group = "conjure_state_by_extension" }) > 0,
    "Register custom REPL state selection"
  )
  assert(
    vim.g["conjure#client#clojure#nrepl#connection#auto_repl#enabled"] == false,
    "Do not auto-start a babashka REPL"
  )

  assert(
    vim.api.nvim_get_hl(0, { name = "BlinkCmpSignatureHelpInactive", create = false }).fg,
    "Define inactive signature highlighting"
  )
  vim.cmd.colorscheme("habamax")
  vim.api.nvim_set_hl(0, "FloatBorder", { fg = "#123456" })
  vim.api.nvim_exec_autocmds("ColorScheme", { pattern = "habamax" })
  assert(
    vim.api.nvim_get_hl(0, { name = "FloatBorder" }).fg == 0x123456,
    "Theme overrides must not repaint other themes"
  )
  vim.cmd.colorscheme("groove")

  local blink = plugin.values(config.plugins["blink.cmp"], "opts", false)
  assert(blink.snippets.preset == "default", "Keep native snippets")
  assert(not config.plugins.LuaSnip, "Do not install an unused snippet engine")
  assert(opts.servers.jsonls.settings.json.validate.enable, "Keep JSON extra settings")

  local function tailwind_root(path)
    local buf = vim.api.nvim_create_buf(false, false)
    vim.api.nvim_buf_set_name(buf, path)
    local result
    opts.servers.tailwindcss.root_dir(buf, function(dir)
      result = dir
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    return result
  end
  vim.fn.mkdir(temporary .. "/plain/.git", "p")
  assert(tailwind_root(file("plain/src/core.clj")) == nil, "No Tailwind server in repos without Tailwind")
  file("tw3/tailwind.config.js")
  assert(tailwind_root(file("tw3/src/app/core.cljs")) == temporary .. "/tw3", "Tailwind config is a root")
  vim.fn.mkdir(temporary .. "/tw4", "p")
  vim.fn.writefile({ '{"devDependencies": {"tailwindcss": "^4"}}' }, temporary .. "/tw4/package.json")
  assert(tailwind_root(file("tw4/src/index.html")) == temporary .. "/tw4", "package.json with tailwindcss is a root")

  for _, name in ipairs({ "conjure", "nvim-paredit" }) do
    local spec = config.plugins[name]
    local handlers = spec._.handlers or {}
    assert(
      vim.tbl_isempty(handlers.event or {}) and vim.deep_equal(vim.tbl_keys(handlers.ft or {}), { "clojure" }),
      name .. " loads only for Clojure"
    )
  end
  assert(config.plugins["baleia.nvim"].lazy, "baleia is not loaded at startup")
  assert(not config.plugins.conjure._.loaded, "Conjure is not loaded without a Clojure buffer")

  if vim.fn.executable("lazygit") == 1 then
    vim.o.columns = 160
    vim.o.lines = 45
    local lg = require("config.lazygit")
    local git_root = LazyVim.root.git()
    lg.prewarm(git_root)
    local ready = vim.wait(3000, function()
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[b].filetype == "snacks_terminal" then
          local txt = table.concat(vim.api.nvim_buf_get_lines(b, 0, 3, false), ""):gsub("%s+", "")
          if txt:find("Status") then
            return true
          end
        end
      end
      return false
    end, 10)
    assert(ready, "lazygit prewarm should render in a hidden buffer before opening")

    local win = lg.open({ cwd = git_root })
    assert(win and win:valid(), "lazygit open should show the pre-warmed window")
    local first_line = vim.api.nvim_buf_get_lines(win.buf, 0, 1, false)[1] or ""
    assert(first_line:find("Status"), "pre-warmed lazygit should be rendered on frame 1")

    vim.api.nvim_chan_send(vim.bo[win.buf].channel, "q")
    assert(
      vim.wait(2000, function()
        return not win:valid()
      end, 10),
      "pressing q should close the lazygit float"
    )
    lg.dispose()
  end
end, debug.traceback)

vim.fn.delete(temporary, "rf")
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("PASS config regression checks")
