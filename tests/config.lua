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
  vim.cmd.colorscheme("dusk")

  local blink = plugin.values(config.plugins["blink.cmp"], "opts", false)
  assert(blink.snippets.preset == "default", "Keep native snippets")
  assert(not blink.completion.list.selection.preselect, "Do not preselect completions")
  assert(not blink.completion.list.selection.auto_insert, "Browsing must not insert text")
  assert(not blink.completion.accept.auto_brackets.enabled, "Do not add call parentheses")
  for _, key in ipairs({ "<CR>", "<Tab>", "<S-Tab>" }) do
    assert(vim.deep_equal(blink.keymap[key], { "fallback" }), key .. " must not accept or jump placeholders")
  end
  assert(blink.keymap["<C-y>"][1] == "select_and_accept", "Explicitly accept with Ctrl-Y")
  assert(blink.keymap["<C-e>"][1] == "cancel", "Cancel with Ctrl-E")
  assert(not vim.tbl_contains(blink.sources.default, "snippets"), "Do not suggest snippet templates")
  assert(blink.signature.enabled, "Keep signature help")
  assert(opts.servers["*"].capabilities.textDocument.completion.completionItem.snippetSupport == false)
  assert(opts.servers.lua_ls.settings.Lua.completion.callSnippet == "Disable")
  local java = plugin.values(config.plugins["nvim-jdtls"], "opts", false)
  assert(java.jdtls.capabilities.textDocument.completion.completionItem.snippetSupport == false)
  local rust = plugin.values(config.plugins.rustaceanvim, "opts", false)
  assert(rust.server.default_settings["rust-analyzer"].completion.callable.snippets == "none")
  assert(not config.plugins["haskell-snippets.nvim"], "Disable unused LuaSnip snippets")
  assert(not config.plugins.LuaSnip, "Do not install an unused snippet engine")
  assert(opts.servers.jsonls.settings.json.validate.enable, "Keep JSON extra settings")
end, debug.traceback)

vim.fn.delete(temporary, "rf")
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit 1")
end
print("PASS config regression checks")
