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
  local border = require("config.popup").border
  local docs, code = border(), border("code")
  local function popup_hl(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  local glyphs = { "┏", "▄", "┓", "│", "┛", "▀", "┗", "│" }
  for name, frame in pairs({ Info = docs, Hint = code, Error = border(1), Warn = border(2) }) do
    for i, cell in ipairs(frame) do
      local hl = popup_hl(cell[2])
      local cap = i == 2 or i == 6
      local fg = cap and popup_hl("NormalFloat").bg or popup_hl("DiagnosticFloating" .. name).fg
      assert(cell[1] == glyphs[i] and hl.fg == fg, "Wrong bracket stroke or fill: " .. cell[2])
      assert(hl.bg == popup_hl("Normal").bg, "Popup fill must not extend outside the brackets")
    end
  end
  assert(vim.deep_equal(blink.completion.menu.border, code) and vim.deep_equal(blink.signature.window.border, code))
  assert(vim.deep_equal(blink.completion.documentation.window.border, docs))
  local noice = plugin.values(config.plugins["noice.nvim"], "opts", false)
  for _, view in ipairs({ "popup", "hover", "confirm" }) do
    assert(vim.deep_equal(noice.views[view].border.style, docs), view)
  end
  for _, view in ipairs({ "popupmenu", "cmdline_popup", "cmdline_popupmenu", "cmdline_input" }) do
    assert(vim.deep_equal(noice.views[view].border.style, code), view)
  end
  local clangd = plugin.values(config.plugins["clangd_extensions.nvim"], "opts", false)
  assert(vim.deep_equal(clangd.symbol_info.border, docs) and vim.deep_equal(clangd.memory_usage.border, docs))
  local git = plugin.values(config.plugins["gitsigns.nvim"], "opts", false)
  assert(vim.deep_equal(git.preview_config.border, docs))
  assert(vim.deep_equal(plugin.values(config.plugins["which-key.nvim"], "opts", false).win.border, docs))
  assert(vim.deep_equal(config.options.ui.border, docs))
  local function float_border(style)
    local win =
      vim.api.nvim_open_win(0, false, { relative = "editor", row = 0, col = 0, width = 10, height = 1, border = style })
    local result = vim.api.nvim_win_get_config(win).border
    vim.api.nvim_win_close(win, true)
    return result
  end
  assert(vim.deep_equal(float_border(), docs) and vim.deep_equal(float_border("rounded"), docs))
  assert(float_border("none") == "none", "Do not frame borderless overlays")
  assert(vim.deep_equal(float_border(code), code), "Do not overwrite per-popup accents")
  local backdrop = vim.api.nvim_open_win(0, false, {
    relative = "editor",
    row = 0,
    col = 0,
    width = vim.o.columns,
    height = vim.o.lines,
    focusable = false,
  })
  assert(vim.api.nvim_win_get_config(backdrop).border == "none", "Do not frame full-screen dimmers")
  vim.api.nvim_win_close(backdrop, true)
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

  local rust = plugin.values(config.plugins.rustaceanvim, "opts", false)
  assert(
    rust.server.default_settings["rust-analyzer"].check.command == "clippy",
    "rust-analyzer must run clippy on save"
  )
  assert(vim.deep_equal(rust.tools.float_win_config.border, docs), "Rust popup brackets")
  assert(not config.plugins.rustaceanvim._.loaded, "rustaceanvim is not loaded without a Rust buffer")
  local crates = plugin.values(config.plugins["crates.nvim"], "opts", false)
  assert(vim.deep_equal(crates.popup.border, docs), "Crate popup brackets")
  assert(
    vim.api.nvim_get_hl(0, { name = "CratesNvimVersion", create = false }).fg,
    "Groove must define crates.nvim highlights"
  )

  assert(config.plugins.neotest, "test.core extra (neotest) must be enabled")
  local neotest = plugin.values(config.plugins.neotest, "opts", false)
  assert(vim.deep_equal(neotest.floating.border, docs), "Neotest bypasses the WinNew fallback")

  -- clojure-lsp definitions into dependencies/stdlib point inside jars.
  local jar_uri = require("config.jar_uri")
  file("jar/clojure/core.clj")
  vim.fn.writefile({ "(ns clojure.core)", "(defn map [])" }, temporary .. "/jar/clojure/core.clj")
  vim.system({ "zip", "-q", "-r", "../dep.jar", "clojure" }, { cwd = temporary .. "/jar" }):wait()
  vim.cmd.edit(vim.fn.fnameescape("zipfile://" .. temporary .. "/dep.jar::clojure/core.clj"))
  assert(vim.api.nvim_buf_get_lines(0, 1, 2, false)[1] == "(defn map [])", "Read zipfile:// jar entry")
  assert(
    vim.bo.filetype == "clojure" and not vim.bo.modifiable and not vim.bo.modified,
    "Jar entry is read-only Clojure"
  )
  vim.cmd("bwipeout!")

  if vim.fn.executable("lazygit") == 1 then
    vim.o.columns = 160
    vim.o.lines = 45
    local lg_repo = temporary .. "/lg"
    vim.fn.mkdir(lg_repo, "p")
    vim.system({ "git", "init", "-q", "-b", "main" }, { cwd = lg_repo }):wait()
    vim.fn.writefile({ "hello" }, lg_repo .. "/a.txt")
    vim.system({ "git", "add", "a.txt" }, { cwd = lg_repo }):wait()
    vim.system({ "git", "-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "-q", "-m", "init" }, {
      cwd = lg_repo,
    }):wait()

    local win = Snacks.lazygit({ cwd = lg_repo })
    assert(win and win:valid(), "lazygit should open in a float")
    assert(vim.deep_equal(vim.api.nvim_win_get_config(win.win).border, docs), "LazyGit popup brackets")
    local ready = vim.wait(3000, function()
      local txt = table.concat(vim.api.nvim_buf_get_lines(win.buf, 0, 20, false), "\n")
      return txt:find("main", 1, true) ~= nil
    end, 10)
    assert(ready, "lazygit should render inside the float")

    -- Focus Branches (where `R` is bound to renameBranch) before hiding.
    vim.api.nvim_chan_send(vim.bo[win.buf].channel, "3")
    vim.wait(150, function()
      return false
    end)

    win:hide()
    assert(not win:valid() and win:buf_valid(), "hiding lazygit should keep the buffer alive")

    vim.fn.writefile({ "new" }, lg_repo .. "/refresh_check.txt")
    local reopened = Snacks.lazygit({ cwd = lg_repo })
    assert(reopened == win and reopened:valid(), "reopening lazygit should reuse the hidden float")
    assert(vim.b[win.buf].lazygit_opened, "lazygit_opened flag should be set")

    -- Must refresh well before refreshInterval (2s) without opening the rename popup.
    local refreshed = vim.wait(500, function()
      local txt = table.concat(vim.api.nvim_buf_get_lines(win.buf, 0, 25, false), "\n")
      return txt:find("refresh_check.txt", 1, true) ~= nil
    end, 10)
    assert(refreshed, "reopening lazygit from Branches should refresh files immediately")
    local screen = table.concat(vim.api.nvim_buf_get_lines(win.buf, 0, 45, false), "\n")
    assert(screen:find("Enter new branch name", 1, true) == nil, "reopening lazygit must not trigger renameBranch")

    vim.api.nvim_chan_send(vim.bo[win.buf].channel, "q")
    assert(
      vim.wait(2000, function()
        return not win:valid()
      end, 10),
      "pressing q should close the lazygit float"
    )
  end
end, debug.traceback)

vim.fn.delete(temporary, "rf")
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("PASS config regression checks")
