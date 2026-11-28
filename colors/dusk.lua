-- Dusk: a balanced dark colorscheme (cool slate backgrounds, warm text).
-- Accents share one perceived brightness: hue says *what*, gray steps say *how
-- important*. Blue is the UI accent. One colour = one meaning everywhere
-- (kitty, tmux, delta/bat, pi, fzf, prompt, lazygit).

vim.cmd("highlight clear")
if vim.fn.exists("syntax_on") == 1 then
  vim.cmd("syntax reset")
end
vim.o.termguicolors = true
vim.o.background = "dark"
vim.g.colors_name = "dusk"

---@class DuskPalette
local c = {
  -- base
  bg0 = "#0b0e14",
  bg = "#11151c",
  bg1 = "#171c24",
  bg2 = "#1e232d",
  bg3 = "#292f3a",
  sel = "#293345",
  fg_faint = "#4d535e",
  fg_dim = "#767c87",
  fg_muted = "#9399a2",
  fg_sub = "#aeb5bd",
  fg = "#ddd9d0",
  fg_bright = "#f3f0e9",
  -- accents
  red = "#f47b74",
  orange = "#f7a974",
  yellow = "#ecce7e",
  green = "#95ca89",
  cyan = "#77cfcf",
  blue = "#8bbcfb",
  violet = "#c3aaf3",
  pink = "#ec9cc9",
  red_bright = "#ff9e96",
  orange_bright = "#ffc396",
  yellow_bright = "#f5dc99",
  green_bright = "#b1dfa7",
  cyan_bright = "#9be3e3",
  blue_bright = "#a8d3ff",
  violet_bright = "#d8c3ff",
  pink_bright = "#fdb7dd",
  -- tinted backgrounds
  red_bg = "#361919",
  red_emph = "#562323",
  green_bg = "#172617",
  green_emph = "#203d21",
  yellow_bg = "#2b230f",
  blue_bg = "#17273c",
}
package.loaded["dusk.palette"] = c -- lets other config files reuse the palette

local ansi = {
  c.bg3, c.red, c.green, c.yellow, c.blue, c.violet, c.cyan, c.fg,
  c.fg_dim, c.red_bright, c.green_bright, c.yellow_bright, c.blue_bright, c.violet_bright, c.cyan_bright, c.fg_bright,
}
for i, colour in ipairs(ansi) do
  vim.g["terminal_color_" .. (i - 1)] = colour
end

---@type table<string, vim.api.keyset.highlight>
local hl = {}
local function link(to)
  return { link = to }
end

-- ── Editor UI ───────────────────────────────────────────────────────────────
hl.Normal = { fg = c.fg, bg = c.bg }
hl.NormalNC = link("Normal")
hl.NormalFloat = { fg = c.fg, bg = c.bg1 }
hl.FloatBorder = { fg = c.bg3, bg = c.bg1 }
hl.FloatTitle = { fg = c.blue, bg = c.bg1 }
hl.FloatFooter = { fg = c.fg_dim, bg = c.bg1 }
hl.WinSeparator = { fg = c.bg3 }
hl.VertSplit = link("WinSeparator")
hl.CursorLine = { bg = c.bg1 }
hl.CursorColumn = { bg = c.bg1 }
hl.ColorColumn = { bg = c.bg1 }
hl.CursorLineNr = { fg = c.blue }
hl.LineNr = { fg = c.fg_faint }
hl.LineNrAbove = link("LineNr")
hl.LineNrBelow = link("LineNr")
hl.SignColumn = { fg = c.fg_faint }
hl.CursorLineSign = link("SignColumn")
hl.FoldColumn = { fg = c.fg_faint }
hl.CursorLineFold = link("FoldColumn")
hl.Cursor = { fg = c.bg, bg = c.blue }
hl.lCursor = link("Cursor")
hl.CursorIM = link("Cursor")
hl.TermCursor = link("Cursor")
hl.Visual = { bg = c.sel }
hl.VisualNOS = link("Visual")
hl.Search = { fg = c.blue_bright, bg = c.blue_bg }
hl.MatchParen = { fg = c.blue_bright, bg = c.blue_bg }
hl.IncSearch = { fg = c.bg, bg = c.blue }
hl.CurSearch = link("IncSearch")
hl.Substitute = link("IncSearch")
hl.QuickFixLine = { bg = c.bg2 }
hl.Pmenu = { fg = c.fg, bg = c.bg1 }
hl.PmenuSel = { fg = c.fg_bright, bg = c.bg2 }
hl.PmenuKind = { fg = c.fg_muted, bg = c.bg1 }
hl.PmenuKindSel = { fg = c.fg_muted, bg = c.bg2 }
hl.PmenuExtra = { fg = c.fg_dim, bg = c.bg1 }
hl.PmenuExtraSel = { fg = c.fg_dim, bg = c.bg2 }
hl.PmenuMatch = { fg = c.blue, bg = c.bg1 }
hl.PmenuMatchSel = { fg = c.blue, bg = c.bg2 }
hl.PmenuSbar = { bg = c.bg1 }
hl.PmenuThumb = { bg = c.bg3 }
hl.PmenuBorder = link("FloatBorder")
hl.WildMenu = link("PmenuSel")
hl.StatusLine = { fg = c.fg_muted, bg = c.bg0 }
hl.StatusLineNC = { fg = c.fg_faint, bg = c.bg0 }
hl.StatusLineTerm = link("StatusLine")
hl.StatusLineTermNC = link("StatusLineNC")
hl.WinBar = { fg = c.fg_muted }
hl.WinBarNC = { fg = c.fg_faint }
hl.TabLineSel = { fg = c.blue, bg = c.bg2 }
hl.TabLine = { fg = c.fg_faint, bg = c.bg0 }
hl.TabLineFill = { fg = c.fg_faint, bg = c.bg0 }
hl.Folded = { fg = c.fg_dim, bg = c.bg1 }
hl.NonText = { fg = c.bg3 }
hl.Whitespace = { fg = c.bg3 }
hl.EndOfBuffer = { fg = c.bg3 }
hl.Directory = { fg = c.blue }
hl.Title = { fg = c.fg_bright, bold = true }
hl.Question = { fg = c.green }
hl.MoreMsg = { fg = c.green }
hl.ModeMsg = { fg = c.fg_muted }
hl.MsgArea = { fg = c.fg }
hl.MsgSeparator = { fg = c.bg3, bg = c.bg0 }
hl.ErrorMsg = { fg = c.red }
hl.WarningMsg = { fg = c.yellow }
hl.Conceal = { fg = c.fg_dim }
hl.SpecialKey = { fg = c.fg_dim }
hl.SpellBad = { undercurl = true, sp = c.red }
hl.SpellCap = { undercurl = true, sp = c.yellow }
hl.SpellRare = { undercurl = true, sp = c.violet }
hl.SpellLocal = { undercurl = true, sp = c.cyan }
hl.IblIndent = { fg = c.bg2, nocombine = true }
hl.IblScope = { fg = c.bg3, nocombine = true }
hl.IblWhitespace = link("Whitespace")
hl.SnippetTabstop = { bg = c.blue_bg }
hl.debugPC = { bg = c.blue_bg }
hl.debugBreakpoint = { fg = c.red }
hl.Underlined = { underline = true }
hl.Bold = { bold = true }
hl.Italic = { italic = true }
hl.Ignore = { fg = c.fg_faint }
hl.Error = { fg = c.red }
hl.Todo = { fg = c.bg, bg = c.blue }

-- ── Legacy syntax groups ────────────────────────────────────────────────────
hl.Comment = { fg = c.fg_dim, italic = true }
hl.SpecialComment = { fg = c.fg_dim, italic = true }
hl.Constant = { fg = c.orange }
hl.Number = { fg = c.orange }
hl.Float = { fg = c.orange }
hl.Boolean = { fg = c.orange }
hl.String = { fg = c.green }
hl.Character = { fg = c.green }
hl.Identifier = { fg = c.fg }
hl.Function = { fg = c.blue }
hl.Statement = { fg = c.violet }
hl.Keyword = { fg = c.violet }
hl.Conditional = { fg = c.violet, italic = true }
hl.Repeat = { fg = c.violet, italic = true }
hl.Exception = { fg = c.violet, italic = true }
hl.Label = { fg = c.violet }
hl.Operator = { fg = c.cyan }
hl.StorageClass = { fg = c.violet }
hl.Structure = { fg = c.violet }
hl.Typedef = { fg = c.violet }
hl.Include = { fg = c.violet }
hl.PreProc = { fg = c.pink }
hl.Define = { fg = c.pink }
hl.Macro = { fg = c.pink }
hl.PreCondit = { fg = c.pink }
hl.Type = { fg = c.yellow }
hl.Special = { fg = c.pink }
hl.SpecialChar = { fg = c.pink }
hl.Tag = { fg = c.blue }
hl.Delimiter = { fg = c.fg_muted }
hl.Debug = { fg = c.pink }
hl.Added = { fg = c.green }
hl.Changed = { fg = c.yellow }
hl.Removed = { fg = c.red }
hl.diffAdded = link("Added")
hl.diffChanged = link("Changed")
hl.diffRemoved = link("Removed")
hl.diffFile = { fg = c.blue }
hl.diffLine = { fg = c.fg_dim, italic = true }
hl.diffIndexLine = { fg = c.fg_dim }
hl.gitcommitSummary = { fg = c.fg_bright }
hl.gitcommitBranch = { fg = c.violet }
hl.helpHyperTextJump = { fg = c.blue }
hl.helpCommand = { fg = c.orange, bg = c.bg1 }
hl.qfFileName = { fg = c.cyan }
hl.qfLineNr = { fg = c.fg_dim }

-- ── Treesitter ──────────────────────────────────────────────────────────────
-- keywords: declarations upright, control flow italic
for _, g in ipairs({ "@keyword", "@keyword.function", "@keyword.import", "@keyword.storage", "@keyword.modifier",
  "@keyword.type", "@keyword.debug", "@keyword.directive.define", "@type.qualifier" }) do
  hl[g] = { fg = c.violet }
end
for _, g in ipairs({ "@keyword.return", "@keyword.conditional", "@keyword.repeat", "@keyword.exception",
  "@keyword.coroutine" }) do
  hl[g] = { fg = c.violet, italic = true }
end
hl["@keyword.conditional.ternary"] = { fg = c.cyan }
hl["@keyword.directive"] = { fg = c.pink }
hl["@keyword.operator"] = { fg = c.cyan }

for _, g in ipairs({ "@function", "@function.call", "@function.method", "@function.method.call" }) do
  hl[g] = { fg = c.blue }
end
hl["@function.builtin"] = { fg = c.cyan, italic = true }
hl["@constructor"] = { fg = c.yellow }
hl["@constructor.lua"] = { fg = c.fg_muted } -- `{}` table constructors are brackets

hl["@string"] = { fg = c.green }
hl["@string.documentation"] = { fg = c.green, italic = true }
for _, g in ipairs({ "@string.escape", "@string.regexp", "@string.special", "@string.special.symbol",
  "@punctuation.special", "@character.special" }) do
  hl[g] = { fg = c.pink }
end
hl["@string.special.url"] = { fg = c.cyan, underline = true }
hl["@string.special.path"] = { fg = c.cyan }
hl["@character"] = { fg = c.green }

for _, g in ipairs({ "@number", "@number.float", "@boolean", "@constant", "@constant.builtin" }) do
  hl[g] = { fg = c.orange }
end

hl["@type"] = { fg = c.yellow }
hl["@type.definition"] = { fg = c.yellow }
hl["@type.builtin"] = { fg = c.yellow, italic = true }

hl["@module"] = { fg = c.cyan }
hl["@module.builtin"] = { fg = c.cyan }
hl["@namespace"] = link("@module")

hl["@variable"] = { fg = c.fg }
hl["@variable.parameter"] = { fg = c.fg_sub, italic = true }
hl["@variable.parameter.builtin"] = { fg = c.fg_sub, italic = true }
hl["@variable.member"] = { fg = c.fg }
hl["@property"] = { fg = c.fg }
hl["@variable.builtin"] = { fg = c.cyan, italic = true }

for _, g in ipairs({ "@attribute", "@attribute.builtin", "@function.macro", "@constant.macro" }) do
  hl[g] = { fg = c.pink }
end
hl["@label"] = { fg = c.violet }
hl["@operator"] = { fg = c.cyan }
hl["@punctuation.bracket"] = { fg = c.fg_muted }
hl["@punctuation.delimiter"] = { fg = c.fg_muted }

hl["@comment"] = { fg = c.fg_dim, italic = true }
hl["@comment.documentation"] = { fg = c.fg_dim, italic = true }
hl["@comment.todo"] = { fg = c.bg, bg = c.blue }
hl["@comment.note"] = { fg = c.bg, bg = c.cyan }
hl["@comment.warning"] = { fg = c.bg, bg = c.yellow }
hl["@comment.error"] = { fg = c.bg, bg = c.red }

hl["@tag"] = { fg = c.blue }
hl["@tag.builtin"] = { fg = c.blue, italic = true }
hl["@tag.attribute"] = { fg = c.yellow, italic = true }
hl["@tag.delimiter"] = { fg = c.fg_muted }

hl["@markup.heading"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.1"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.2"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.3"] = { fg = c.blue }
hl["@markup.heading.4"] = { fg = c.violet }
hl["@markup.heading.5"] = { fg = c.cyan }
hl["@markup.heading.6"] = { fg = c.fg_sub }
hl["@markup.link"] = { fg = c.blue }
hl["@markup.link.label"] = { fg = c.blue }
hl["@markup.link.url"] = { fg = c.cyan, underline = true }
hl["@markup.raw"] = { fg = c.orange, bg = c.bg1 }
hl["@markup.raw.block"] = { fg = c.orange }
hl["@markup.list"] = { fg = c.blue }
hl["@markup.list.checked"] = { fg = c.green }
hl["@markup.list.unchecked"] = { fg = c.fg_muted }
hl["@markup.quote"] = { fg = c.fg_sub, italic = true }
hl["@markup.italic"] = { italic = true }
hl["@markup.strong"] = { bold = true }
hl["@markup.strikethrough"] = { strikethrough = true }
hl["@markup.underline"] = { underline = true }
hl["@markup.math"] = { fg = c.orange }
hl["@markup.environment"] = { fg = c.pink }

hl["@diff.plus"] = { fg = c.green }
hl["@diff.minus"] = { fg = c.red }
hl["@diff.delta"] = { fg = c.yellow }

-- ── LSP semantic tokens → Treesitter groups ─────────────────────────────────
local semantic = {
  ["@lsp.type.class"] = "@type",
  ["@lsp.type.comment"] = "@comment",
  ["@lsp.type.decorator"] = "@attribute",
  ["@lsp.type.enum"] = "@type",
  ["@lsp.type.enumMember"] = "@constant",
  ["@lsp.type.event"] = "@type",
  ["@lsp.type.function"] = "@function",
  ["@lsp.type.interface"] = "@type",
  ["@lsp.type.keyword"] = "@keyword",
  ["@lsp.type.macro"] = "@function.macro",
  ["@lsp.type.method"] = "@function.method",
  ["@lsp.type.modifier"] = "@keyword.modifier",
  ["@lsp.type.namespace"] = "@module",
  ["@lsp.type.number"] = "@number",
  ["@lsp.type.operator"] = "@operator",
  ["@lsp.type.parameter"] = "@variable.parameter",
  ["@lsp.type.property"] = "@property",
  ["@lsp.type.regexp"] = "@string.regexp",
  ["@lsp.type.string"] = "@string",
  ["@lsp.type.struct"] = "@type",
  ["@lsp.type.type"] = "@type",
  ["@lsp.type.typeParameter"] = "@type.definition",
  ["@lsp.type.variable"] = "@variable",
  ["@lsp.type.builtinType"] = "@type.builtin",
  ["@lsp.type.selfKeyword"] = "@variable.builtin",
  ["@lsp.type.selfTypeKeyword"] = "@variable.builtin",
  ["@lsp.type.lifetime"] = "@label",
  ["@lsp.type.escapeSequence"] = "@string.escape",
  ["@lsp.type.formatSpecifier"] = "@punctuation.special",
  ["@lsp.typemod.function.defaultLibrary"] = "@function.builtin",
  ["@lsp.typemod.method.defaultLibrary"] = "@function.builtin",
  ["@lsp.typemod.variable.defaultLibrary"] = "@variable.builtin",
  ["@lsp.typemod.class.defaultLibrary"] = "@type.builtin",
  ["@lsp.typemod.type.defaultLibrary"] = "@type.builtin",
  ["@lsp.typemod.variable.readonly"] = "@variable",
  ["@lsp.typemod.keyword.async"] = "@keyword.coroutine",
  ["@lsp.typemod.keyword.controlFlow"] = "@keyword.return",
  ["@lsp.mod.deprecated"] = "DiagnosticDeprecated",
}
for from, to in pairs(semantic) do
  hl[from] = link(to)
end

-- ── Diagnostics ─────────────────────────────────────────────────────────────
local diag = { Error = c.red, Warn = c.yellow, Info = c.blue, Hint = c.cyan, Ok = c.green }
for name, colour in pairs(diag) do
  hl["Diagnostic" .. name] = { fg = colour }
  hl["DiagnosticSign" .. name] = { fg = colour }
  hl["DiagnosticFloating" .. name] = { fg = colour }
  hl["DiagnosticVirtualText" .. name] = { fg = colour, italic = true }
  hl["DiagnosticVirtualLines" .. name] = { fg = colour, italic = true }
  hl["DiagnosticUnderline" .. name] = { undercurl = true, sp = colour }
end
hl.DiagnosticUnnecessary = { fg = c.fg_dim }
hl.DiagnosticDeprecated = { strikethrough = true }
hl.LspReferenceText = { bg = c.bg2 }
hl.LspReferenceRead = { bg = c.bg2 }
hl.LspReferenceWrite = { bg = c.bg2 }
hl.LspReferenceTarget = { bg = c.bg2 }
hl.LspInlayHint = { fg = c.fg_faint, italic = true }
hl.LspCodeLens = { fg = c.fg_dim, italic = true }
hl.LspCodeLensSeparator = { fg = c.fg_faint }
hl.LspSignatureActiveParameter = { bg = c.blue_bg }
hl.LspInfoBorder = link("FloatBorder")

-- ── Git and diff ────────────────────────────────────────────────────────────
hl.DiffAdd = { bg = c.green_bg }
hl.DiffDelete = { fg = c.red, bg = c.red_bg }
hl.DiffChange = { bg = c.yellow_bg }
hl.DiffText = { bg = c.green_emph }
hl.GitSignsAdd = { fg = c.green }
hl.GitSignsChange = { fg = c.yellow }
hl.GitSignsDelete = { fg = c.red }
hl.GitSignsTopdelete = link("GitSignsDelete")
hl.GitSignsChangedelete = link("GitSignsChange")
hl.GitSignsUntracked = { fg = c.fg_dim }
hl.GitSignsAddNr = link("GitSignsAdd")
hl.GitSignsChangeNr = link("GitSignsChange")
hl.GitSignsDeleteNr = link("GitSignsDelete")
hl.GitSignsAddLn = link("DiffAdd")
hl.GitSignsChangeLn = link("DiffChange")
hl.GitSignsDeleteLn = link("DiffDelete")
hl.GitSignsAddPreview = link("DiffAdd")
hl.GitSignsDeletePreview = link("DiffDelete")
hl.GitSignsAddInline = { bg = c.green_emph }
hl.GitSignsChangeInline = { bg = c.green_emph }
hl.GitSignsDeleteInline = { bg = c.red_emph }
hl.GitSignsAddLnInline = link("GitSignsAddInline")
hl.GitSignsChangeLnInline = link("GitSignsChangeInline")
hl.GitSignsDeleteLnInline = link("GitSignsDeleteInline")
hl.GitSignsDeleteVirtLn = { fg = c.red, bg = c.red_bg }
hl.GitSignsDeleteVirtLnInLine = { bg = c.red_emph }
hl.GitSignsCurrentLineBlame = { fg = c.fg_dim, italic = true }

-- diffview.nvim (enhanced_diff_hl = true)
hl.DiffviewNormal = { fg = c.fg, bg = c.bg0 }
hl.DiffviewWinSeparator = { fg = c.bg3, bg = c.bg0 }
hl.DiffviewDiffAddAsDelete = { bg = c.red_bg }
hl.DiffviewDiffDelete = { fg = c.bg3 }
hl.DiffviewDiffDeleteDim = { fg = c.bg3 }
hl.DiffviewFilePanelTitle = { fg = c.blue }
hl.DiffviewFilePanelCounter = { fg = c.fg_muted }
hl.DiffviewFilePanelRootPath = { fg = c.fg_muted }
hl.DiffviewFilePanelPath = { fg = c.fg_muted }
hl.DiffviewFilePanelFileName = { fg = c.fg }
hl.DiffviewFilePanelSelected = { fg = c.yellow }
hl.DiffviewFilePanelInsertions = { fg = c.green }
hl.DiffviewFilePanelDeletions = { fg = c.red }
hl.DiffviewFilePanelConflicts = { fg = c.red }
hl.DiffviewFolderName = { fg = c.blue }
hl.DiffviewFolderSign = { fg = c.blue }
hl.DiffviewHash = { fg = c.yellow }
hl.DiffviewReference = { fg = c.violet }
hl.DiffviewStatusAdded = { fg = c.green }
hl.DiffviewStatusUntracked = { fg = c.fg_dim }
hl.DiffviewStatusModified = { fg = c.yellow }
hl.DiffviewStatusRenamed = { fg = c.yellow }
hl.DiffviewStatusCopied = { fg = c.green }
hl.DiffviewStatusTypeChange = { fg = c.yellow }
hl.DiffviewStatusUnmerged = { fg = c.red }
hl.DiffviewStatusDeleted = { fg = c.red }
hl.DiffviewStatusBroken = { fg = c.red }
hl.DiffviewStatusUnknown = { fg = c.fg_dim }
hl.DiffviewDim1 = { fg = c.fg_dim }
hl.DiffviewSecondary = { fg = c.fg_muted }

-- ── Plugins ─────────────────────────────────────────────────────────────────
-- Shared float surfaces
for _, g in ipairs({ "LazyNormal", "MasonNormal", "WhichKeyNormal", "NoiceCmdlinePopup", "NoicePopup",
  "NoiceConfirm", "NoiceSplit", "NoiceMini", "NoicePopupmenu", "NoiceHover", "SnacksNormal", "SnacksNormalNC",
  "SnacksInputNormal", "SnacksNotifierHistory", "SnacksNotifierMinimal", "NotifyBackground", "TroubleNormal",
  "TroubleNormalNC", "DapUIFloatNormal", "GrugFarNormal" }) do
  hl[g] = link("NormalFloat")
end
for _, g in ipairs({ "LazyBorder", "MasonBorder", "WhichKeyBorder", "NoiceCmdlinePopupBorder", "NoicePopupBorder",
  "NoiceConfirmBorder", "NoiceSplitBorder", "NoicePopupmenuBorder", "NoiceHoverBorder", "SnacksInputBorder",
  "SnacksWinSeparator", "DapUIFloatBorder" }) do
  hl[g] = link("FloatBorder")
end
for _, g in ipairs({ "WhichKeyTitle", "NoiceCmdlinePopupTitle", "NoiceConfirmTitle", "SnacksTitle", "SnacksInputTitle" }) do
  hl[g] = link("FloatTitle")
end
hl.SnacksFooter = link("FloatFooter")
hl.SnacksBackdrop = { bg = c.bg0 }
hl.SnacksWinBar = { fg = c.fg_muted, bg = c.bg1 }
hl.SnacksWinKey = { fg = c.blue }
hl.SnacksInputIcon = { fg = c.blue, bg = c.bg1 }
hl.SnacksInputPrompt = { fg = c.blue, bg = c.bg1 }

-- Pickers (snacks): matches blue, selected row bg2, prompt blue, borders bg3,
-- title bg on blue, paths fg_muted / filename fg.
for _, win in ipairs({ "", "List", "Input", "Preview", "Box" }) do
  hl["SnacksPicker" .. win] = { fg = c.fg, bg = c.bg1 }
  hl["SnacksPicker" .. win .. "Border"] = { fg = c.bg3, bg = c.bg1 }
  hl["SnacksPicker" .. win .. "Title"] = { fg = c.bg, bg = c.blue }
  hl["SnacksPicker" .. win .. "Footer"] = { fg = c.fg_dim, bg = c.bg1 }
end
hl.SnacksPickerCursorLine = { bg = c.bg2 }
hl.SnacksPickerListCursorLine = { bg = c.bg2 }
hl.SnacksPickerPreviewCursorLine = { bg = c.bg2 }
hl.SnacksPickerMatch = { fg = c.blue }
hl.SnacksPickerPrompt = { fg = c.blue, bg = c.bg1 }
hl.SnacksPickerSelected = { fg = c.blue }
hl.SnacksPickerUnselected = { fg = c.fg_faint }
hl.SnacksPickerSpinner = { fg = c.blue }
hl.SnacksPickerTotals = { fg = c.fg_dim }
hl.SnacksPickerToggle = { fg = c.violet, bg = c.bg2 }
hl.SnacksPickerDir = { fg = c.fg_muted }
hl.SnacksPickerFile = { fg = c.fg }
hl.SnacksPickerDirectory = { fg = c.blue }
hl.SnacksPickerPathHidden = { fg = c.fg_dim }
hl.SnacksPickerPathIgnored = { fg = c.fg_faint }
hl.SnacksPickerLink = { fg = c.cyan }
hl.SnacksPickerLinkBroken = { fg = c.red }
hl.SnacksPickerTree = { fg = c.fg_faint }
hl.SnacksPickerRow = { fg = c.fg_dim }
hl.SnacksPickerCol = { fg = c.fg_faint }
hl.SnacksPickerComment = link("Comment")
hl.SnacksPickerLabel = { fg = c.pink }
hl.SnacksPickerGitStatusAdded = { fg = c.green }
hl.SnacksPickerGitStatusStaged = { fg = c.green }
hl.SnacksPickerGitStatusModified = { fg = c.yellow }
hl.SnacksPickerGitStatusRenamed = { fg = c.yellow }
hl.SnacksPickerGitStatusCopied = { fg = c.green }
hl.SnacksPickerGitStatusDeleted = { fg = c.red }
hl.SnacksPickerGitStatusUnmerged = { fg = c.red }
hl.SnacksPickerGitStatusUntracked = { fg = c.fg_dim }
hl.SnacksPickerGitStatusIgnored = { fg = c.fg_faint }
hl.SnacksPickerGitBranch = { fg = c.violet }
hl.SnacksPickerGitBranchCurrent = { fg = c.violet }
hl.SnacksPickerGitCommit = { fg = c.yellow }
hl.SnacksPickerGitDate = { fg = c.fg_dim }
hl.SnacksPickerGitAuthor = { fg = c.fg_muted }
hl.SnacksPickerGitType = { fg = c.violet }
hl.SnacksPickerGitScope = { fg = c.fg_muted }
hl.SnacksPickerGitMsg = { fg = c.fg }
hl.SnacksPickerGitIssue = { fg = c.cyan }
-- snacks git diff preview
hl.SnacksDiffAdd = link("DiffAdd")
hl.SnacksDiffDelete = link("DiffDelete")
hl.SnacksDiffContext = { bg = c.bg1 }
hl.SnacksDiffAddLineNr = { fg = c.green, bg = c.green_bg }
hl.SnacksDiffDeleteLineNr = { fg = c.red, bg = c.red_bg }
hl.SnacksDiffContextLineNr = { fg = c.fg_faint, bg = c.bg1 }
hl.SnacksDiffHeader = { fg = c.blue, bg = c.bg2 }
hl.SnacksHunkHeader = { fg = c.fg_dim, italic = true }

-- snacks dashboard / indent / notifier / words
hl.SnacksDashboardHeader = { fg = c.blue }
hl.SnacksDashboardIcon = { fg = c.blue }
hl.SnacksDashboardKey = { fg = c.blue }
hl.SnacksDashboardDesc = { fg = c.fg }
hl.SnacksDashboardFooter = { fg = c.fg_dim }
hl.SnacksDashboardSpecial = { fg = c.violet }
hl.SnacksDashboardTitle = { fg = c.fg_bright, bold = true }
hl.SnacksDashboardFile = { fg = c.fg }
hl.SnacksDashboardDir = { fg = c.fg_muted }
hl.SnacksIndent = { fg = c.bg2, nocombine = true }
hl.SnacksIndentScope = { fg = c.bg3, nocombine = true }
hl.SnacksIndentChunk = { fg = c.bg3, nocombine = true }
hl.SnacksScratchKey = { fg = c.blue }
hl.SnacksScratchDesc = { fg = c.fg_muted }
local levels = { Error = c.red, Warn = c.yellow, Info = c.blue, Debug = c.fg_dim, Trace = c.fg_faint }
for level, colour in pairs(levels) do
  hl["SnacksNotifier" .. level] = link("NormalFloat")
  hl["SnacksNotifierBorder" .. level] = link("FloatBorder")
  hl["SnacksNotifierTitle" .. level] = { fg = colour, bg = c.bg1 }
  hl["SnacksNotifierIcon" .. level] = { fg = colour, bg = c.bg1 }
  hl["SnacksNotifierFooter" .. level] = { fg = c.fg_dim, bg = c.bg1 }
  local up = level:upper()
  hl["Notify" .. up .. "Body"] = link("NormalFloat")
  hl["Notify" .. up .. "Border"] = link("FloatBorder")
  hl["Notify" .. up .. "Title"] = { fg = colour, bg = c.bg1 }
  hl["Notify" .. up .. "Icon"] = { fg = colour, bg = c.bg1 }
end

-- Completion (blink.cmp)
for _, win in ipairs({ "Menu", "Doc", "SignatureHelp" }) do
  hl["BlinkCmp" .. win] = { fg = c.fg, bg = c.bg1 }
  hl["BlinkCmp" .. win .. "Border"] = { fg = c.bg3, bg = c.bg1 }
end
hl.BlinkCmpMenuSelection = { bg = c.bg2 }
hl.BlinkCmpLabel = { fg = c.fg }
hl.BlinkCmpLabelMatch = { fg = c.blue }
hl.BlinkCmpLabelDetail = { fg = c.fg_dim }
hl.BlinkCmpLabelDescription = { fg = c.fg_dim }
hl.BlinkCmpLabelDeprecated = { fg = c.fg_dim, strikethrough = true }
hl.BlinkCmpSource = { fg = c.fg_faint }
hl.BlinkCmpGhostText = { fg = c.fg_dim, italic = true }
hl.BlinkCmpDocSeparator = { fg = c.bg3, bg = c.bg1 }
hl.BlinkCmpDocCursorLine = { bg = c.bg2 }
hl.BlinkCmpScrollBarThumb = { bg = c.bg3 }
hl.BlinkCmpScrollBarGutter = { bg = c.bg1 }
-- Active parameter keeps its syntax colour (see lua/plugins/lsp.lua); the rest
-- of the signature is dimmed.
hl.BlinkCmpSignatureHelpActiveParameter = { bg = c.blue_bg }
hl.BlinkCmpSignatureHelpInactive = { fg = c.fg_dim }
local kinds = {
  Function = c.blue, Method = c.blue, Constructor = c.yellow,
  Keyword = c.violet, Operator = c.cyan,
  Type = c.yellow, Class = c.yellow, Struct = c.yellow, Interface = c.yellow, TypeParameter = c.yellow,
  Variable = c.fg, Field = c.fg, Property = c.fg,
  Constant = c.orange, Enum = c.orange, EnumMember = c.orange, Value = c.orange, Unit = c.orange, Color = c.orange,
  Module = c.cyan, Namespace = c.cyan, Package = c.cyan, Reference = c.cyan,
  Snippet = c.pink, Event = c.pink,
  Text = c.fg_muted, File = c.fg, Folder = c.blue,
}
for kind, colour in pairs(kinds) do
  hl["BlinkCmpKind" .. kind] = { fg = colour }
  hl["CmpItemKind" .. kind] = { fg = colour }
end
hl.BlinkCmpKind = { fg = c.fg_muted }

-- mini.icons: map its named hues onto Dusk
hl.MiniIconsAzure = { fg = c.cyan }
hl.MiniIconsBlue = { fg = c.blue }
hl.MiniIconsCyan = { fg = c.cyan }
hl.MiniIconsGreen = { fg = c.green }
hl.MiniIconsGrey = { fg = c.fg_muted }
hl.MiniIconsOrange = { fg = c.orange }
hl.MiniIconsPurple = { fg = c.violet }
hl.MiniIconsRed = { fg = c.red }
hl.MiniIconsYellow = { fg = c.yellow }

-- which-key
hl.WhichKey = { fg = c.blue }
hl.WhichKeyGroup = { fg = c.violet }
hl.WhichKeyDesc = { fg = c.fg }
hl.WhichKeySeparator = { fg = c.fg_faint }
hl.WhichKeyValue = { fg = c.fg_dim }
hl.WhichKeyIcon = { fg = c.blue }

-- noice
hl.NoiceCmdlineIcon = { fg = c.blue }
hl.NoiceCmdlineIconSearch = { fg = c.blue }
hl.NoiceCmdlinePopupBorderSearch = { fg = c.blue, bg = c.bg1 }
hl.NoiceCmdlinePrompt = { fg = c.blue }
hl.NoiceFormatProgressDone = { fg = c.bg, bg = c.blue }
hl.NoiceFormatProgressTodo = { fg = c.fg_muted, bg = c.bg2 }
hl.NoiceLspProgressTitle = { fg = c.fg_dim }
hl.NoiceLspProgressClient = { fg = c.fg_muted }
hl.NoiceLspProgressSpinner = { fg = c.blue }
hl.NoiceVirtualText = { fg = c.fg_dim, italic = true }

-- flash: labels are the only pink fill
hl.FlashLabel = { fg = c.bg, bg = c.pink }
hl.FlashMatch = { fg = c.blue_bright, bg = c.blue_bg }
hl.FlashCurrent = { fg = c.bg, bg = c.blue }
hl.FlashBackdrop = { fg = c.fg_dim }
hl.FlashPrompt = link("NormalFloat")
hl.FlashPromptIcon = { fg = c.blue }

-- trouble
hl.TroubleText = { fg = c.fg }
hl.TroubleCount = { fg = c.fg_muted, bg = c.bg2 }
hl.TroubleFilename = { fg = c.fg }
hl.TroubleDirectory = { fg = c.fg_muted }
hl.TroubleSource = { fg = c.fg_dim }
hl.TroublePos = { fg = c.fg_dim }
hl.TroubleCode = { fg = c.fg_dim }
hl.TroubleIndent = { fg = c.fg_faint }
hl.TroubleIndentFoldClosed = { fg = c.fg_muted }
hl.TroublePreview = link("Visual")

-- todo-comments (keyword fill matches @comment.*; see lua/plugins/colorschemes.lua)
hl.DuskTodoDefault = { fg = c.fg_muted }

-- satellite.nvim scrollbar (foreground glyphs only; a bg would fill the cell)
hl.SatelliteBar = { bg = c.bg2 }
hl.SatelliteBackground = {}
hl.SatelliteCursor = { fg = c.fg_muted }
hl.SatelliteSearch = { fg = c.blue }
hl.SatelliteSearchCurrent = { fg = c.blue_bright }
hl.SatelliteMark = { fg = c.fg_muted }
hl.SatelliteQuickfix = { fg = c.cyan }
hl.SatelliteGitSignsAdd = { fg = c.green }
hl.SatelliteGitSignsChange = { fg = c.yellow }
hl.SatelliteGitSignsDelete = { fg = c.red }
hl.SatelliteDiagnosticError = { fg = c.red }
hl.SatelliteDiagnosticWarn = { fg = c.yellow }
hl.SatelliteDiagnosticInfo = { fg = c.blue }
hl.SatelliteDiagnosticHint = { fg = c.cyan }

-- lazy.nvim
hl.LazyH1 = { fg = c.bg, bg = c.blue, bold = true }
hl.LazyH2 = { fg = c.fg_bright, bold = true }
hl.LazyButton = { fg = c.fg_muted, bg = c.bg2 }
hl.LazyButtonActive = { fg = c.bg, bg = c.blue, bold = true }
hl.LazySpecial = { fg = c.blue }
hl.LazyProgressDone = { fg = c.blue }
hl.LazyProgressTodo = { fg = c.bg3 }
hl.LazyProp = { fg = c.fg_dim }
hl.LazyDimmed = { fg = c.fg_dim }
hl.LazyComment = { fg = c.fg_dim, italic = true }
hl.LazyCommit = { fg = c.yellow }
hl.LazyCommitType = { fg = c.violet }
hl.LazyCommitScope = { fg = c.fg_muted }
hl.LazyUrl = { fg = c.cyan, underline = true }
hl.LazyValue = { fg = c.green }
hl.LazyReasonPlugin = { fg = c.blue }
hl.LazyReasonEvent = { fg = c.violet }
hl.LazyReasonKeys = { fg = c.pink }
hl.LazyReasonCmd = { fg = c.cyan }
hl.LazyReasonFt = { fg = c.yellow }
hl.LazyReasonStart = { fg = c.fg }
hl.LazyReasonSource = { fg = c.cyan }
hl.LazyReasonRuntime = { fg = c.fg_muted }
hl.LazyReasonImport = { fg = c.fg_muted }
hl.LazyReasonRequire = { fg = c.fg_muted }

-- mason
hl.MasonHeader = { fg = c.bg, bg = c.blue, bold = true }
hl.MasonHeaderSecondary = { fg = c.bg, bg = c.violet, bold = true }
hl.MasonHighlight = { fg = c.blue }
hl.MasonHighlightBlock = { fg = c.bg, bg = c.blue }
hl.MasonHighlightBlockBold = { fg = c.bg, bg = c.blue, bold = true }
hl.MasonHighlightSecondary = { fg = c.violet }
hl.MasonMuted = { fg = c.fg_dim }
hl.MasonMutedBlock = { fg = c.fg_muted, bg = c.bg2 }
hl.MasonMutedBlockBold = { fg = c.fg_muted, bg = c.bg2, bold = true }
hl.MasonError = { fg = c.red }
hl.MasonWarning = { fg = c.yellow }

-- render-markdown
for i = 1, 6 do
  hl["RenderMarkdownH" .. i] = link("@markup.heading." .. i)
  hl["RenderMarkdownH" .. i .. "Bg"] = { bg = c.bg1 }
end
hl.RenderMarkdownCode = { bg = c.bg1 }
hl.RenderMarkdownCodeBorder = { bg = c.bg2 }
hl.RenderMarkdownCodeInline = { fg = c.orange, bg = c.bg1 }
hl.RenderMarkdownBullet = { fg = c.blue }
hl.RenderMarkdownQuote = { fg = c.bg3 }
hl.RenderMarkdownDash = { fg = c.bg3 }
hl.RenderMarkdownLink = { fg = c.blue }
hl.RenderMarkdownChecked = { fg = c.green }
hl.RenderMarkdownUnchecked = { fg = c.fg_muted }
hl.RenderMarkdownTodo = { fg = c.blue }
hl.RenderMarkdownTableHead = { fg = c.fg_muted }
hl.RenderMarkdownTableRow = { fg = c.bg3 }
hl.RenderMarkdownTableFill = { fg = c.bg3 }
hl.RenderMarkdownSign = { fg = c.fg_faint }
hl.RenderMarkdownInfo = { fg = c.blue }
hl.RenderMarkdownSuccess = { fg = c.green }
hl.RenderMarkdownHint = { fg = c.cyan }
hl.RenderMarkdownWarn = { fg = c.yellow }
hl.RenderMarkdownError = { fg = c.red }

-- nvim-dap / dap-ui / virtual text
hl.DapStoppedLine = { bg = c.blue_bg }
hl.NvimDapVirtualText = { fg = c.fg_dim, italic = true }
hl.NvimDapVirtualTextChanged = { fg = c.yellow, italic = true }
hl.NvimDapVirtualTextError = { fg = c.red, italic = true }
hl.DapUIScope = { fg = c.blue }
hl.DapUIType = { fg = c.yellow }
hl.DapUIValue = { fg = c.fg }
hl.DapUIVariable = { fg = c.fg }
hl.DapUIModifiedValue = { fg = c.yellow }
hl.DapUIDecoration = { fg = c.fg_faint }
hl.DapUIThread = { fg = c.green }
hl.DapUIStoppedThread = { fg = c.blue }
hl.DapUIFrameName = { fg = c.fg }
hl.DapUISource = { fg = c.cyan }
hl.DapUILineNumber = { fg = c.fg_dim }
hl.DapUIWatchesEmpty = { fg = c.fg_dim }
hl.DapUIWatchesValue = { fg = c.fg }
hl.DapUIWatchesError = { fg = c.red }
hl.DapUIBreakpointsPath = { fg = c.cyan }
hl.DapUIBreakpointsInfo = { fg = c.blue }
hl.DapUIBreakpointsCurrentLine = { fg = c.blue }
hl.DapUIBreakpointsDisabledLine = { fg = c.fg_faint }
hl.DapUICurrentFrameName = { fg = c.blue }
hl.DapUIPlayPause = { fg = c.green }
hl.DapUIRestart = { fg = c.green }
hl.DapUIStop = { fg = c.red }
hl.DapUIUnavailable = { fg = c.fg_faint }
for _, g in ipairs({ "DapUIStepOver", "DapUIStepInto", "DapUIStepBack", "DapUIStepOut" }) do
  hl[g] = { fg = c.blue }
end

-- grug-far
hl.GrugFarResultsMatch = { fg = c.blue_bright, bg = c.blue_bg }
hl.GrugFarResultsPath = { fg = c.cyan }
hl.GrugFarResultsLineNo = { fg = c.fg_dim }
hl.GrugFarInputLabel = { fg = c.blue }
hl.GrugFarHelpHeader = { fg = c.fg_dim }

-- lazygit (snacks.lazygit generates its theme from these; see lua/plugins/snacks.lua)
hl.LazyGitGrey = { fg = c.fg_dim }
hl.LazyGitDefaultFg = { fg = c.fg }
hl.LazyGitActiveBorder = { fg = c.blue }
hl.LazyGitInactiveBorder = { fg = c.bg3 }
hl.LazyGitSearchingBorder = { fg = c.blue_bright }
hl.LazyGitOptionsText = { fg = c.fg_dim }
hl.LazyGitSelectedLine = { bg = c.bg2 }
hl.LazyGitUnstagedChanges = { fg = c.red }
hl.LazyGitCherryPickedFg = { fg = c.bg }
hl.LazyGitCherryPickedBg = { fg = c.violet }

-- statusline helpers used by lualine (lua/lualine/themes/dusk.lua)
hl.DuskStatusFile = { fg = c.fg_muted }
hl.DuskStatusModified = { fg = c.fg_bright }
hl.DuskStatusDir = { fg = c.fg_dim }

for name, val in pairs(hl) do
  vim.api.nvim_set_hl(0, name, val)
end
