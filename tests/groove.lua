-- Run: nvim --headless '+luafile tests/groove.lua' '+qa!'
local function check()
  local c = require("groove.palette")
  assert(vim.g.colors_name == "groove" and vim.o.termguicolors and vim.o.background == "dark")
  local function hl(group, role)
    local got = vim.api.nvim_get_hl(0, { name = group, link = false })
    assert(got.fg == tonumber(c[role]:sub(2), 16), group .. " expected " .. role .. ": " .. vim.inspect(got))
  end
  for g, r in pairs({
    ["@keyword"] = "keyword",
    ["@function"] = "function",
    ["@function.builtin"] = "function",
    ["@string"] = "string",
    ["@type"] = "type",
    ["@number"] = "constant",
    ["@property"] = "property",
    ["@variable.builtin"] = "special",
    ["@variable.parameter"] = "special",
    ["@constructor"] = "special",
    ["@operator"] = "fg_sub",
    ["@module"] = "module",
    ["@lsp.typemod.class.defaultLibrary"] = "type",
  }) do
    hl(g, r)
  end
  assert(vim.api.nvim_get_hl(0, { name = "DiagnosticUnderlineError" }).undercurl)
  assert(vim.api.nvim_get_hl(0, { name = "DiagnosticVirtualTextError" }).italic)
  assert(vim.api.nvim_get_hl(0, { name = "@keyword.return" }).italic)
  assert(not vim.api.nvim_get_hl(0, { name = "@keyword.function" }).italic)
  for i, color in ipairs(c.ansi) do
    assert(vim.g["terminal_color_" .. (i - 1)] == color)
  end
  local theme = require("lualine.themes.groove")
  for mode, role in pairs({
    normal = "focus",
    insert = "success",
    visual = "keyword",
    replace = "error",
    command = "warning",
    terminal = "path",
  }) do
    assert(theme[mode].a.bg == c[role])
  end
  local config = require("lazy.core.config")
  local values = require("lazy.core.plugin").values
  local todo = values(config.plugins["todo-comments.nvim"], "opts", false)
  assert(todo.colors.info[1] == c.focus, "TODO badge must resolve to orange, not its dark foreground")
  local diagnostics = values(config.plugins["nvim-lspconfig"], "opts", false).diagnostics
  assert(diagnostics.underline and diagnostics.signs and diagnostics.diagbox and diagnostics.virtual_text == false)
  print("PASS highlights, ANSI, diagnostics, statusline modes, TODO focus")
  local function captures(lang, lines)
    local b = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(b)
    vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
    vim.bo[b].filetype = lang
    vim.treesitter.start(b, lang)
    vim.treesitter.get_parser(b):parse()
    return b
  end
  local buf = captures("c", {
    "struct Item { int field; };",
    "int run(struct Item obj) {",
    'const char *text = "hello";',
    "if (obj.field == 42) return 1;",
    "return 0;",
    "}",
  })
  local wanted = {
    ["keyword.conditional"] = "keyword",
    ["function"] = "function",
    ["string"] = "string",
    ["type"] = "type",
    ["number"] = "constant",
    ["variable.member"] = "property",
    ["property"] = "property",
  }
  local seen = {}
  for row = 0, 5 do
    local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    for col = 0, #line - 1 do
      -- inspect_pos is also the source of :Inspect's Treesitter information.
      for _, cap in
        ipairs(
          vim.inspect_pos(
            buf,
            row,
            col,
            { treesitter = true, semantic_tokens = false, extmarks = false, syntax = false }
          ).treesitter
        )
      do
        if wanted[cap.capture] then
          hl("@" .. cap.capture, wanted[cap.capture])
          seen[wanted[cap.capture]] = true
        end
      end
    end
  end
  for _, role in ipairs({ "keyword", "function", "string", "type", "constant", "property" }) do
    assert(seen[role], "Missing actual :Inspect role " .. role)
  end
  buf = captures("lua", { "print(self)" })
  local found = false
  for _, cap in
    ipairs(
      vim.inspect_pos(buf, 0, 1, { treesitter = true, semantic_tokens = false, extmarks = false, syntax = false }).treesitter
    )
  do
    if cap.capture == "function.builtin" then
      hl("@" .. cap.capture, "function")
      found = true
    end
  end
  assert(found, "Missing actual builtin capture")
  buf = captures("javascript", { "JSON.stringify(true); Date.now(); console.log(42);" })
  for _, col in ipairs({ 0, 22, 34 }) do
    local caps = vim.treesitter.get_captures_at_pos(buf, 0, col)
    local builtin = false
    for _, cap in ipairs(caps) do
      if cap.capture == "variable.builtin" then
        builtin = true
      end
    end
    assert(builtin, "Missing JS builtin capture at " .. col .. ": " .. vim.inspect(caps))
  end
  for g, r in pairs({
    ["@string.special.symbol.clojure"] = "special",
    ["@function.macro.clojure"] = "keyword",
    ["@function.builtin.clojure"] = "function",
    ["@lsp.type.keyword.clojure"] = "special",
    ["@lsp.type.macro.clojure"] = "keyword",
    ["@lsp.type.type.clojure"] = "module",
    ["@lsp.type.event.clojure"] = "fg_muted",
  }) do
    hl(g, r)
  end
  print(
    "PASS actual :Inspect captures: keyword/function/string/type/number/property/builtin; JSON/Date/console; Clojure"
  )
end
local ok, err = xpcall(check, debug.traceback)
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
