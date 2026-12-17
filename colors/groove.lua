-- Groove: role-based highlights, with coverage for installed LazyVim plugins.
local c = require("groove.palette")
vim.o.termguicolors = true
vim.o.background = "dark"
vim.cmd("highlight clear")
if vim.fn.exists("syntax_on") == 1 then
  vim.cmd("syntax reset")
end
vim.g.colors_name = "groove"
for i, color in ipairs(c.ansi) do
  vim.g["terminal_color_" .. (i - 1)] = color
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
hl.FloatTitle = { fg = c.focus, bg = c.bg1 }
hl.FloatFooter = { fg = c.fg_dim, bg = c.bg1 }
hl.WinSeparator = { fg = c.bg3 }
hl.VertSplit = link("WinSeparator")
hl.CursorLine = { bg = c.bg1 }
hl.CursorColumn = { bg = c.bg1 }
hl.ColorColumn = { bg = c.bg1 }
hl.CursorLineNr = { fg = c.focus }
hl.LineNr = { fg = c.fg_faint }
hl.LineNrAbove = link("LineNr")
hl.LineNrBelow = link("LineNr")
hl.SignColumn = { fg = c.fg_faint }
hl.CursorLineSign = link("SignColumn")
hl.FoldColumn = { fg = c.fg_faint }
hl.CursorLineFold = link("FoldColumn")
hl.Cursor = { fg = c.bg, bg = c.focus }
hl.lCursor = link("Cursor")
hl.CursorIM = link("Cursor")
hl.TermCursor = link("Cursor")
hl.Visual = { bg = c.sel }
hl.VisualNOS = link("Visual")
hl.Search = { fg = c.fg_bright, bg = c.info_bg }
hl.MatchParen = { fg = c.fg_bright, bg = c.info_bg }
hl.IncSearch = { fg = c.bg, bg = c.focus }
hl.CurSearch = link("IncSearch")
hl.Substitute = link("IncSearch")
hl.QuickFixLine = { bg = c.bg2 }
hl.Pmenu = { fg = c.fg, bg = c.bg1 }
hl.PmenuSel = { fg = c.fg_bright, bg = c.bg2 }
hl.PmenuKind = { fg = c.fg_muted, bg = c.bg1 }
hl.PmenuKindSel = { fg = c.fg_muted, bg = c.bg2 }
hl.PmenuExtra = { fg = c.fg_dim, bg = c.bg1 }
hl.PmenuExtraSel = { fg = c.fg_dim, bg = c.bg2 }
hl.PmenuMatch = { fg = c.focus, bg = c.bg1 }
hl.PmenuMatchSel = { fg = c.focus, bg = c.bg2 }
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
hl.TabLineSel = { fg = c.focus, bg = c.bg2 }
hl.TabLine = { fg = c.fg_faint, bg = c.bg0 }
hl.TabLineFill = { fg = c.fg_faint, bg = c.bg0 }
hl.Folded = { fg = c.fg_dim, bg = c.bg1 }
hl.NonText = { fg = c.bg3 }
hl.Whitespace = { fg = c.bg3 }
hl.EndOfBuffer = { fg = c.bg3 }
hl.Directory = { fg = c.focus }
hl.Title = { fg = c.fg_bright, bold = true }
hl.Question = { fg = c.string }
hl.MoreMsg = { fg = c.string }
hl.ModeMsg = { fg = c.fg_muted }
hl.MsgArea = { fg = c.fg }
hl.MsgSeparator = { fg = c.bg3, bg = c.bg0 }
hl.ErrorMsg = { fg = c.error }
hl.WarningMsg = { fg = c.type }
hl.Conceal = { fg = c.fg_dim }
hl.SpecialKey = { fg = c.fg_dim }
hl.SpellBad = { undercurl = true, sp = c.error }
hl.SpellCap = { undercurl = true, sp = c.type }
hl.SpellRare = { undercurl = true, sp = c.keyword }
hl.SpellLocal = { undercurl = true, sp = c.module }
hl.IblIndent = { fg = c.bg2, nocombine = true }
hl.IblScope = { fg = c.bg3, nocombine = true }
hl.IblWhitespace = link("Whitespace")
hl.SnippetTabstop = { bg = c.info_bg }
hl.debugPC = { bg = c.info_bg }
hl.debugBreakpoint = { fg = c.error }
hl.Underlined = { underline = true }
hl.Bold = { bold = true }
hl.Italic = { italic = true }
hl.Ignore = { fg = c.fg_faint }
hl.Error = { fg = c.error }
hl.Todo = { fg = c.bg, bg = c.focus }

-- ── Legacy syntax groups ────────────────────────────────────────────────────
hl.Comment = { fg = c.fg_dim, italic = true }
hl.SpecialComment = { fg = c.fg_dim, italic = true }
hl.Constant = { fg = c.constant }
hl.Number = { fg = c.constant }
hl.Float = { fg = c.constant }
hl.Boolean = { fg = c.constant }
hl.String = { fg = c.string }
hl.Character = { fg = c.string }
hl.Identifier = { fg = c.fg }
hl.Function = { fg = c.focus }
hl.Statement = { fg = c.keyword }
hl.Keyword = { fg = c.keyword }
hl.Conditional = { fg = c.keyword, italic = true }
hl.Repeat = { fg = c.keyword, italic = true }
hl.Exception = { fg = c.keyword, italic = true }
hl.Label = { fg = c.keyword }
hl.Operator = { fg = c.module }
hl.StorageClass = { fg = c.keyword }
hl.Structure = { fg = c.keyword }
hl.Typedef = { fg = c.keyword }
hl.Include = { fg = c.keyword }
hl.PreProc = { fg = c.special }
hl.Define = { fg = c.special }
hl.Macro = { fg = c.special }
hl.PreCondit = { fg = c.special }
hl.Type = { fg = c.type }
hl.Special = { fg = c.special }
hl.SpecialChar = { fg = c.special }
hl.Tag = { fg = c.focus }
hl.Delimiter = { fg = c.fg_muted }
hl.Debug = { fg = c.special }
hl.Added = { fg = c.string }
hl.Changed = { fg = c.type }
hl.Removed = { fg = c.error }
hl.diffAdded = link("Added")
hl.diffChanged = link("Changed")
hl.diffRemoved = link("Removed")
hl.diffFile = { fg = c.focus }
hl.diffLine = { fg = c.fg_dim, italic = true }
hl.diffIndexLine = { fg = c.fg_dim }
hl.gitcommitSummary = { fg = c.fg_bright }
hl.gitcommitBranch = { fg = c.keyword }
hl.helpHyperTextJump = { fg = c.focus }
hl.helpCommand = { fg = c.constant, bg = c.bg1 }
hl.qfFileName = { fg = c.module }
hl.qfLineNr = { fg = c.fg_dim }

-- ── Treesitter ──────────────────────────────────────────────────────────────
-- keywords: declarations upright, control flow italic
for _, g in ipairs({
  "@keyword",
  "@keyword.function",
  "@keyword.import",
  "@keyword.storage",
  "@keyword.modifier",
  "@keyword.type",
  "@keyword.debug",
  "@keyword.directive.define",
  "@type.qualifier",
}) do
  hl[g] = { fg = c.keyword }
end
for _, g in ipairs({
  "@keyword.return",
  "@keyword.conditional",
  "@keyword.repeat",
  "@keyword.exception",
  "@keyword.coroutine",
}) do
  hl[g] = { fg = c.keyword, italic = true }
end
hl["@keyword.conditional.ternary"] = { fg = c.module }
hl["@keyword.directive"] = { fg = c.special }
hl["@keyword.operator"] = { fg = c.module }

for _, g in ipairs({ "@function", "@function.call", "@function.method", "@function.method.call" }) do
  hl[g] = { fg = c.focus }
end
hl["@function.builtin"] = { fg = c.module, italic = true }
hl["@constructor"] = { fg = c.type }
hl["@constructor.lua"] = { fg = c.fg_muted } -- `{}` table constructors are brackets

hl["@string"] = { fg = c.string }
hl["@string.documentation"] = { fg = c.string, italic = true }
for _, g in ipairs({
  "@string.escape",
  "@string.regexp",
  "@string.special",
  "@string.special.symbol",
  "@punctuation.special",
  "@character.special",
}) do
  hl[g] = { fg = c.special }
end
hl["@string.special.url"] = { fg = c.module, underline = true }
hl["@string.special.path"] = { fg = c.module }
hl["@character"] = { fg = c.string }

for _, g in ipairs({ "@number", "@number.float", "@boolean", "@constant", "@constant.builtin" }) do
  hl[g] = { fg = c.constant }
end

hl["@type"] = { fg = c.type }
hl["@type.definition"] = { fg = c.type }
hl["@type.builtin"] = { fg = c.type, italic = true }

hl["@module"] = { fg = c.module }
hl["@module.builtin"] = { fg = c.module }
hl["@namespace"] = link("@module")

hl["@variable"] = { fg = c.fg }
hl["@variable.parameter"] = { fg = c.fg_sub, italic = true }
hl["@variable.parameter.builtin"] = { fg = c.fg_sub, italic = true }
hl["@variable.member"] = { fg = c.fg }
hl["@property"] = { fg = c.fg }
hl["@variable.builtin"] = { fg = c.module, italic = true }

for _, g in ipairs({ "@attribute", "@attribute.builtin", "@function.macro", "@constant.macro" }) do
  hl[g] = { fg = c.special }
end
hl["@label"] = { fg = c.keyword }
hl["@operator"] = { fg = c.module }
hl["@punctuation.bracket"] = { fg = c.fg_muted }
hl["@punctuation.delimiter"] = { fg = c.fg_muted }

hl["@comment"] = { fg = c.fg_dim, italic = true }
hl["@comment.documentation"] = { fg = c.fg_dim, italic = true }
hl["@comment.todo"] = { fg = c.bg, bg = c.focus }
hl["@comment.note"] = { fg = c.bg, bg = c.module }
hl["@comment.warning"] = { fg = c.bg, bg = c.type }
hl["@comment.error"] = { fg = c.bg, bg = c.error }

hl["@tag"] = { fg = c.focus }
hl["@tag.builtin"] = { fg = c.focus, italic = true }
hl["@tag.attribute"] = { fg = c.type, italic = true }
hl["@tag.delimiter"] = { fg = c.fg_muted }

hl["@markup.heading"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.1"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.2"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.3"] = { fg = c.focus }
hl["@markup.heading.4"] = { fg = c.keyword }
hl["@markup.heading.5"] = { fg = c.module }
hl["@markup.heading.6"] = { fg = c.fg_sub }
hl["@markup.link"] = { fg = c.focus }
hl["@markup.link.label"] = { fg = c.focus }
hl["@markup.link.url"] = { fg = c.module, underline = true }
hl["@markup.raw"] = { fg = c.constant, bg = c.bg1 }
hl["@markup.raw.block"] = { fg = c.constant }
hl["@markup.list"] = { fg = c.focus }
hl["@markup.list.checked"] = { fg = c.string }
hl["@markup.list.unchecked"] = { fg = c.fg_muted }
hl["@markup.quote"] = { fg = c.fg_sub, italic = true }
hl["@markup.italic"] = { italic = true }
hl["@markup.strong"] = { bold = true }
hl["@markup.strikethrough"] = { strikethrough = true }
hl["@markup.underline"] = { underline = true }
hl["@markup.math"] = { fg = c.constant }
hl["@markup.environment"] = { fg = c.special }

hl["@diff.plus"] = { fg = c.string }
hl["@diff.minus"] = { fg = c.error }
hl["@diff.delta"] = { fg = c.type }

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
local diag = { Error = c.error, Warn = c.type, Info = c.info, Hint = c.hint, Ok = c.string }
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
hl.LspSignatureActiveParameter = { bg = c.info_bg }
hl.LspInfoBorder = link("FloatBorder")

-- ── Git and diff ────────────────────────────────────────────────────────────
hl.DiffAdd = { bg = c.added_bg }
hl.DiffDelete = { fg = c.error, bg = c.removed_bg }
hl.DiffChange = { bg = c.changed_bg }
hl.DiffText = { bg = c.added_emph }
hl.GitSignsAdd = { fg = c.string }
hl.GitSignsChange = { fg = c.type }
hl.GitSignsDelete = { fg = c.error }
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
hl.GitSignsAddInline = { bg = c.added_emph }
hl.GitSignsChangeInline = { bg = c.added_emph }
hl.GitSignsDeleteInline = { bg = c.removed_emph }
hl.GitSignsAddLnInline = link("GitSignsAddInline")
hl.GitSignsChangeLnInline = link("GitSignsChangeInline")
hl.GitSignsDeleteLnInline = link("GitSignsDeleteInline")
hl.GitSignsDeleteVirtLn = { fg = c.error, bg = c.removed_bg }
hl.GitSignsDeleteVirtLnInLine = { bg = c.removed_emph }
hl.GitSignsCurrentLineBlame = { fg = c.fg_dim, italic = true }

-- diffview.nvim (enhanced_diff_hl = true)
hl.DiffviewNormal = { fg = c.fg, bg = c.bg0 }
hl.DiffviewWinSeparator = { fg = c.bg3, bg = c.bg0 }
hl.DiffviewDiffAddAsDelete = { bg = c.removed_bg }
hl.DiffviewDiffDelete = { fg = c.bg3 }
hl.DiffviewDiffDeleteDim = { fg = c.bg3 }
hl.DiffviewFilePanelTitle = { fg = c.focus }
hl.DiffviewFilePanelCounter = { fg = c.fg_muted }
hl.DiffviewFilePanelRootPath = { fg = c.fg_muted }
hl.DiffviewFilePanelPath = { fg = c.fg_muted }
hl.DiffviewFilePanelFileName = { fg = c.fg }
hl.DiffviewFilePanelSelected = { fg = c.type }
hl.DiffviewFilePanelInsertions = { fg = c.string }
hl.DiffviewFilePanelDeletions = { fg = c.error }
hl.DiffviewFilePanelConflicts = { fg = c.error }
hl.DiffviewFolderName = { fg = c.focus }
hl.DiffviewFolderSign = { fg = c.focus }
hl.DiffviewHash = { fg = c.type }
hl.DiffviewReference = { fg = c.keyword }
hl.DiffviewStatusAdded = { fg = c.string }
hl.DiffviewStatusUntracked = { fg = c.fg_dim }
hl.DiffviewStatusModified = { fg = c.type }
hl.DiffviewStatusRenamed = { fg = c.type }
hl.DiffviewStatusCopied = { fg = c.string }
hl.DiffviewStatusTypeChange = { fg = c.type }
hl.DiffviewStatusUnmerged = { fg = c.error }
hl.DiffviewStatusDeleted = { fg = c.error }
hl.DiffviewStatusBroken = { fg = c.error }
hl.DiffviewStatusUnknown = { fg = c.fg_dim }
hl.DiffviewDim1 = { fg = c.fg_dim }
hl.DiffviewSecondary = { fg = c.fg_muted }

-- ── Plugins ─────────────────────────────────────────────────────────────────
-- Shared float surfaces
for _, g in ipairs({
  "LazyNormal",
  "MasonNormal",
  "WhichKeyNormal",
  "NoiceCmdlinePopup",
  "NoicePopup",
  "NoiceConfirm",
  "NoiceSplit",
  "NoiceMini",
  "NoicePopupmenu",
  "NoiceHover",
  "SnacksNormal",
  "SnacksNormalNC",
  "SnacksInputNormal",
  "SnacksNotifierHistory",
  "SnacksNotifierMinimal",
  "NotifyBackground",
  "TroubleNormal",
  "TroubleNormalNC",
  "GrugFarNormal",
}) do
  hl[g] = link("NormalFloat")
end
for _, g in ipairs({
  "LazyBorder",
  "MasonBorder",
  "WhichKeyBorder",
  "NoiceCmdlinePopupBorder",
  "NoicePopupBorder",
  "NoiceConfirmBorder",
  "NoiceSplitBorder",
  "NoicePopupmenuBorder",
  "NoiceHoverBorder",
  "SnacksInputBorder",
  "SnacksWinSeparator",
}) do
  hl[g] = link("FloatBorder")
end
for _, g in ipairs({ "WhichKeyTitle", "NoiceCmdlinePopupTitle", "NoiceConfirmTitle", "SnacksTitle", "SnacksInputTitle" }) do
  hl[g] = link("FloatTitle")
end
hl.SnacksFooter = link("FloatFooter")
hl.SnacksBackdrop = { bg = c.bg0 }
hl.SnacksWinBar = { fg = c.fg_muted, bg = c.bg1 }
hl.SnacksWinKey = { fg = c.focus }
hl.SnacksInputIcon = { fg = c.focus, bg = c.bg1 }
hl.SnacksInputPrompt = { fg = c.focus, bg = c.bg1 }

-- Pickers (snacks): matches blue, selected row bg2, prompt blue, borders bg3,
-- title bg on blue, paths fg_muted / filename fg.
for _, win in ipairs({ "", "List", "Input", "Preview", "Box" }) do
  hl["SnacksPicker" .. win] = { fg = c.fg, bg = c.bg1 }
  hl["SnacksPicker" .. win .. "Border"] = { fg = c.bg3, bg = c.bg1 }
  hl["SnacksPicker" .. win .. "Title"] = { fg = c.bg, bg = c.focus }
  hl["SnacksPicker" .. win .. "Footer"] = { fg = c.fg_dim, bg = c.bg1 }
end
hl.SnacksPickerCursorLine = { bg = c.bg2 }
hl.SnacksPickerListCursorLine = { bg = c.bg2 }
hl.SnacksPickerPreviewCursorLine = { bg = c.bg2 }
hl.SnacksPickerMatch = { fg = c.focus }
hl.SnacksPickerPrompt = { fg = c.focus, bg = c.bg1 }
hl.SnacksPickerSelected = { fg = c.focus }
hl.SnacksPickerUnselected = { fg = c.fg_faint }
hl.SnacksPickerSpinner = { fg = c.focus }
hl.SnacksPickerTotals = { fg = c.fg_dim }
hl.SnacksPickerToggle = { fg = c.keyword, bg = c.bg2 }
hl.SnacksPickerDir = { fg = c.fg_muted }
hl.SnacksPickerFile = { fg = c.fg }
hl.SnacksPickerDirectory = { fg = c.focus }
hl.SnacksPickerPathHidden = { fg = c.fg_dim }
hl.SnacksPickerPathIgnored = { fg = c.fg_faint }
hl.SnacksPickerLink = { fg = c.module }
hl.SnacksPickerLinkBroken = { fg = c.error }
hl.SnacksPickerTree = { fg = c.fg_faint }
hl.SnacksPickerRow = { fg = c.fg_dim }
hl.SnacksPickerCol = { fg = c.fg_faint }
hl.SnacksPickerComment = link("Comment")
hl.SnacksPickerLabel = { fg = c.special }
hl.SnacksPickerGitStatusAdded = { fg = c.string }
hl.SnacksPickerGitStatusStaged = { fg = c.string }
hl.SnacksPickerGitStatusModified = { fg = c.type }
hl.SnacksPickerGitStatusRenamed = { fg = c.type }
hl.SnacksPickerGitStatusCopied = { fg = c.string }
hl.SnacksPickerGitStatusDeleted = { fg = c.error }
hl.SnacksPickerGitStatusUnmerged = { fg = c.error }
hl.SnacksPickerGitStatusUntracked = { fg = c.fg_dim }
hl.SnacksPickerGitStatusIgnored = { fg = c.fg_faint }
hl.SnacksPickerGitBranch = { fg = c.keyword }
hl.SnacksPickerGitBranchCurrent = { fg = c.keyword }
hl.SnacksPickerGitCommit = { fg = c.type }
hl.SnacksPickerGitDate = { fg = c.fg_dim }
hl.SnacksPickerGitAuthor = { fg = c.fg_muted }
hl.SnacksPickerGitType = { fg = c.keyword }
hl.SnacksPickerGitScope = { fg = c.fg_muted }
hl.SnacksPickerGitMsg = { fg = c.fg }
hl.SnacksPickerGitIssue = { fg = c.module }
-- snacks git diff preview
hl.SnacksDiffAdd = link("DiffAdd")
hl.SnacksDiffDelete = link("DiffDelete")
hl.SnacksDiffContext = { bg = c.bg1 }
hl.SnacksDiffAddLineNr = { fg = c.string, bg = c.added_bg }
hl.SnacksDiffDeleteLineNr = { fg = c.error, bg = c.removed_bg }
hl.SnacksDiffContextLineNr = { fg = c.fg_faint, bg = c.bg1 }
hl.SnacksDiffHeader = { fg = c.focus, bg = c.bg2 }
hl.SnacksHunkHeader = { fg = c.fg_dim, italic = true }

-- snacks dashboard / indent / notifier / words
hl.SnacksDashboardHeader = { fg = c.focus }
hl.SnacksDashboardIcon = { fg = c.focus }
hl.SnacksDashboardKey = { fg = c.focus }
hl.SnacksDashboardDesc = { fg = c.fg }
hl.SnacksDashboardFooter = { fg = c.fg_dim }
hl.SnacksDashboardSpecial = { fg = c.keyword }
hl.SnacksDashboardTitle = { fg = c.fg_bright, bold = true }
hl.SnacksDashboardFile = { fg = c.fg }
hl.SnacksDashboardDir = { fg = c.fg_muted }
hl.SnacksIndent = { fg = c.bg2, nocombine = true }
hl.SnacksIndentScope = { fg = c.bg3, nocombine = true }
hl.SnacksIndentChunk = { fg = c.bg3, nocombine = true }
hl.SnacksScratchKey = { fg = c.focus }
hl.SnacksScratchDesc = { fg = c.fg_muted }
local levels = { Error = c.error, Warn = c.type, Info = c.info, Debug = c.fg_dim, Trace = c.fg_faint }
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
hl.BlinkCmpLabelMatch = { fg = c.focus }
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
hl.BlinkCmpSignatureHelpActiveParameter = { bg = c.info_bg }
hl.BlinkCmpSignatureHelpInactive = { fg = c.fg_dim }
local kinds = {
  Function = c.focus,
  Method = c.focus,
  Constructor = c.type,
  Keyword = c.keyword,
  Operator = c.module,
  Type = c.type,
  Class = c.type,
  Struct = c.type,
  Interface = c.type,
  TypeParameter = c.type,
  Variable = c.fg,
  Field = c.fg,
  Property = c.fg,
  Constant = c.constant,
  Enum = c.constant,
  EnumMember = c.constant,
  Value = c.constant,
  Unit = c.constant,
  Color = c.constant,
  Module = c.module,
  Namespace = c.module,
  Package = c.module,
  Reference = c.module,
  Snippet = c.special,
  Event = c.special,
  Text = c.fg_muted,
  File = c.fg,
  Folder = c.focus,
}
for kind, colour in pairs(kinds) do
  hl["BlinkCmpKind" .. kind] = { fg = colour }
  hl["CmpItemKind" .. kind] = { fg = colour }
end
hl.BlinkCmpKind = { fg = c.fg_muted }

-- mini.icons: map its named hues onto Groove
hl.MiniIconsAzure = { fg = c.module }
hl.MiniIconsBlue = { fg = c.focus }
hl.MiniIconsCyan = { fg = c.module }
hl.MiniIconsGreen = { fg = c.string }
hl.MiniIconsGrey = { fg = c.fg_muted }
hl.MiniIconsOrange = { fg = c.constant }
hl.MiniIconsPurple = { fg = c.keyword }
hl.MiniIconsRed = { fg = c.error }
hl.MiniIconsYellow = { fg = c.type }

-- which-key
hl.WhichKey = { fg = c.focus }
hl.WhichKeyGroup = { fg = c.keyword }
hl.WhichKeyDesc = { fg = c.fg }
hl.WhichKeySeparator = { fg = c.fg_faint }
hl.WhichKeyValue = { fg = c.fg_dim }
hl.WhichKeyIcon = { fg = c.focus }

-- noice
hl.NoiceCmdlineIcon = { fg = c.focus }
hl.NoiceCmdlineIconSearch = { fg = c.focus }
hl.NoiceCmdlinePopupBorderSearch = { fg = c.focus, bg = c.bg1 }
hl.NoiceCmdlinePrompt = { fg = c.focus }
hl.NoiceFormatProgressDone = { fg = c.bg, bg = c.focus }
hl.NoiceFormatProgressTodo = { fg = c.fg_muted, bg = c.bg2 }
hl.NoiceLspProgressTitle = { fg = c.fg_dim }
hl.NoiceLspProgressClient = { fg = c.fg_muted }
hl.NoiceLspProgressSpinner = { fg = c.focus }
hl.NoiceVirtualText = { fg = c.fg_dim, italic = true }

-- flash: labels are the only pink fill
hl.FlashLabel = { fg = c.bg, bg = c.special }
hl.FlashMatch = { fg = c.fg_bright, bg = c.info_bg }
hl.FlashCurrent = { fg = c.bg, bg = c.focus }
hl.FlashBackdrop = { fg = c.fg_dim }
hl.FlashPrompt = link("NormalFloat")
hl.FlashPromptIcon = { fg = c.focus }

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
hl.GrooveTodoDefault = { fg = c.fg_muted }

-- satellite.nvim scrollbar (foreground glyphs only; a bg would fill the cell)
hl.SatelliteBar = { bg = c.bg2 }
hl.SatelliteBackground = {}
hl.SatelliteCursor = { fg = c.fg_muted }
hl.SatelliteSearch = { fg = c.focus }
hl.SatelliteSearchCurrent = { fg = c.fg_bright }
hl.SatelliteMark = { fg = c.fg_muted }
hl.SatelliteQuickfix = { fg = c.module }
hl.SatelliteGitSignsAdd = { fg = c.string }
hl.SatelliteGitSignsChange = { fg = c.type }
hl.SatelliteGitSignsDelete = { fg = c.error }
hl.SatelliteDiagnosticError = { fg = c.error }
hl.SatelliteDiagnosticWarn = { fg = c.type }
hl.SatelliteDiagnosticInfo = { fg = c.focus }
hl.SatelliteDiagnosticHint = { fg = c.module }

-- lazy.nvim
hl.LazyH1 = { fg = c.bg, bg = c.focus, bold = true }
hl.LazyH2 = { fg = c.fg_bright, bold = true }
hl.LazyButton = { fg = c.fg_muted, bg = c.bg2 }
hl.LazyButtonActive = { fg = c.bg, bg = c.focus, bold = true }
hl.LazySpecial = { fg = c.focus }
hl.LazyProgressDone = { fg = c.focus }
hl.LazyProgressTodo = { fg = c.bg3 }
hl.LazyProp = { fg = c.fg_dim }
hl.LazyDimmed = { fg = c.fg_dim }
hl.LazyComment = { fg = c.fg_dim, italic = true }
hl.LazyCommit = { fg = c.type }
hl.LazyCommitType = { fg = c.keyword }
hl.LazyCommitScope = { fg = c.fg_muted }
hl.LazyUrl = { fg = c.module, underline = true }
hl.LazyValue = { fg = c.string }
hl.LazyReasonPlugin = { fg = c.focus }
hl.LazyReasonEvent = { fg = c.keyword }
hl.LazyReasonKeys = { fg = c.special }
hl.LazyReasonCmd = { fg = c.module }
hl.LazyReasonFt = { fg = c.type }
hl.LazyReasonStart = { fg = c.fg }
hl.LazyReasonSource = { fg = c.module }
hl.LazyReasonRuntime = { fg = c.fg_muted }
hl.LazyReasonImport = { fg = c.fg_muted }
hl.LazyReasonRequire = { fg = c.fg_muted }

-- mason
hl.MasonHeader = { fg = c.bg, bg = c.focus, bold = true }
hl.MasonHeaderSecondary = { fg = c.bg, bg = c.keyword, bold = true }
hl.MasonHighlight = { fg = c.focus }
hl.MasonHighlightBlock = { fg = c.bg, bg = c.focus }
hl.MasonHighlightBlockBold = { fg = c.bg, bg = c.focus, bold = true }
hl.MasonHighlightSecondary = { fg = c.keyword }
hl.MasonMuted = { fg = c.fg_dim }
hl.MasonMutedBlock = { fg = c.fg_muted, bg = c.bg2 }
hl.MasonMutedBlockBold = { fg = c.fg_muted, bg = c.bg2, bold = true }
hl.MasonError = { fg = c.error }
hl.MasonWarning = { fg = c.type }

-- render-markdown
for i = 1, 6 do
  hl["RenderMarkdownH" .. i] = link("@markup.heading." .. i)
  hl["RenderMarkdownH" .. i .. "Bg"] = { bg = c.bg1 }
end
hl.RenderMarkdownCode = { bg = c.bg1 }
hl.RenderMarkdownCodeBorder = { bg = c.bg2 }
hl.RenderMarkdownCodeInline = { fg = c.constant, bg = c.bg1 }
hl.RenderMarkdownBullet = { fg = c.focus }
hl.RenderMarkdownQuote = { fg = c.bg3 }
hl.RenderMarkdownDash = { fg = c.bg3 }
hl.RenderMarkdownLink = { fg = c.focus }
hl.RenderMarkdownChecked = { fg = c.string }
hl.RenderMarkdownUnchecked = { fg = c.fg_muted }
hl.RenderMarkdownTodo = { fg = c.focus }
hl.RenderMarkdownTableHead = { fg = c.fg_muted }
hl.RenderMarkdownTableRow = { fg = c.bg3 }
hl.RenderMarkdownTableFill = { fg = c.bg3 }
hl.RenderMarkdownSign = { fg = c.fg_faint }
hl.RenderMarkdownInfo = { fg = c.focus }
hl.RenderMarkdownSuccess = { fg = c.string }
hl.RenderMarkdownHint = { fg = c.module }
hl.RenderMarkdownWarn = { fg = c.type }
hl.RenderMarkdownError = { fg = c.error }

-- rdbg: compact tabs and contextual footer hints.
hl.RdbgTabActive = { fg = c.focus, bg = c.bg1, bold = true, underline = true }
hl.RdbgTabInactive = { fg = c.fg_muted, bg = c.bg0 }
hl.RdbgSource = { bg = c.bg1 }
-- Assembly uses the same group for each line and its inline -> or ^ marker.
hl.RdbgPC = { fg = c.hint, bg = c.info_bg, bold = true }
hl.RdbgSelected = { fg = c.focus, bg = c.bg2, bold = true }
hl.RdbgChanged = { fg = c.changed, bg = c.yellow_bg, bold = true }
hl.RdbgType = { fg = c.fg_muted, italic = true }
hl.RdbgBreakpointDisabled = { fg = c.fg_muted, strikethrough = true }
hl.RdbgBreakpointPending = { fg = c.warning, italic = true }
hl.RdbgBreakpointRejected = { fg = c.error, underline = true }
hl.RdbgExit = { fg = c.info, italic = true }
hl.RdbgError = { fg = c.error, bg = c.red_bg, bold = true }

-- nvim-dap / dap-view / virtual text
hl.DapStoppedLine = { bg = c.info_bg }
hl.NvimDapVirtualText = { fg = c.fg_dim, italic = true }
hl.NvimDapVirtualTextChanged = { fg = c.type, italic = true }
hl.NvimDapVirtualTextError = { fg = c.error, italic = true }
hl.NvimDapViewTab = { fg = c.fg_faint, bg = c.bg0 }
hl.NvimDapViewTabSelected = { fg = c.focus, bg = c.bg2, bold = true }
hl.NvimDapViewTabFill = { bg = c.bg0 }
hl.NvimDapViewFileName = { fg = c.path }
hl.NvimDapViewLineNumber = { fg = c.fg_dim }
hl.NvimDapViewSeparator = { fg = c.fg_faint }
hl.NvimDapViewMissingData = { fg = c.fg_faint }
hl.NvimDapViewThread = { fg = c.string }
hl.NvimDapViewThreadStopped = { fg = c.focus }
hl.NvimDapViewThreadError = { fg = c.error }
hl.NvimDapViewFrameCurrent = { fg = c.focus, bold = true }
hl.NvimDapViewWatchExpr = { fg = c.property }
hl.NvimDapViewWatchUpdated = { fg = c.type, bold = true }
hl.NvimDapViewWatchPending = { fg = c.fg_dim }
hl.NvimDapViewWatchError = { fg = c.error }
hl.NvimDapViewExceptionFilterEnabled = { fg = c.success }
hl.NvimDapViewExceptionFilterDisabled = { fg = c.fg_faint }
hl.NvimDapViewControlNC = { fg = c.fg_faint }
hl.NvimDapViewControlPlay = { fg = c.string }
hl.NvimDapViewControlPause = { fg = c.type }
hl.NvimDapViewControlRunLast = { fg = c.string }
hl.NvimDapViewControlTerminate = { fg = c.error }
hl.NvimDapViewControlDisconnect = { fg = c.error }
for _, g in ipairs({ "StepInto", "StepOver", "StepOut", "StepBack" }) do
  hl["NvimDapViewControl" .. g] = { fg = c.focus }
end

-- grug-far
hl.GrugFarResultsMatch = { fg = c.fg_bright, bg = c.info_bg }
hl.GrugFarResultsPath = { fg = c.module }
hl.GrugFarResultsLineNo = { fg = c.fg_dim }
hl.GrugFarInputLabel = { fg = c.focus }
hl.GrugFarHelpHeader = { fg = c.fg_dim }

-- lazygit (snacks.lazygit generates its theme from these; see lua/plugins/snacks.lua)
hl.LazyGitGrey = { fg = c.fg_dim }
hl.LazyGitDefaultFg = { fg = c.fg }
hl.LazyGitActiveBorder = { fg = c.focus }
hl.LazyGitInactiveBorder = { fg = c.bg3 }
hl.LazyGitSearchingBorder = { fg = c.fg_bright }
hl.LazyGitOptionsText = { fg = c.fg_dim }
hl.LazyGitSelectedLine = { bg = c.bg2 }
hl.LazyGitUnstagedChanges = { fg = c.error }
hl.LazyGitCherryPickedFg = { fg = c.bg }
hl.LazyGitCherryPickedBg = { fg = c.keyword }

-- statusline helpers used by lualine (lua/lualine/themes/groove.lua)
hl.GrooveStatusFile = { fg = c.fg_muted }
hl.GrooveStatusModified = { fg = c.fg_bright }
hl.GrooveStatusDir = { fg = c.fg_dim }

hl.Search = { fg = c.fg_bright, bg = c.search_bg }
hl.MatchParen = { fg = c.fg_bright, bg = c.bg3, bold = true }
hl.IncSearch = { fg = c.bg, bg = c.warning }
hl.Operator = { fg = c.fg_muted }
hl["@keyword.operator"] = { fg = c.keyword }
hl["@keyword.conditional.ternary"] = { fg = c.keyword, italic = true }
hl["@operator"] = { fg = c.fg_muted }
hl["@variable.parameter"] = { fg = c.fg, italic = true }
hl["@variable.parameter.builtin"] = { fg = c.fg, italic = true }
hl["@variable.member"] = { fg = c.fg_sub }
hl["@property"] = { fg = c.fg_sub }
hl["@tag.attribute"] = { fg = c.fg_sub, italic = true }
hl["@markup.list"] = { fg = c.keyword }
hl.DiagnosticHint = { fg = c.hint }
hl.MiniIconsRed = { fg = c.fg_muted }
hl.NoiceCmdlineIconSearch = { fg = c.warning }
hl.NoiceCmdlinePopupBorderSearch = { fg = c.bg3, bg = c.bg1 }
hl.NoiceFormatProgressDone = { fg = c.focus, bg = c.info_bg }
hl.NoiceLspProgressSpinner = { fg = c.warning }
hl.SatelliteSearch = { fg = c.warning }
hl.SatelliteSearchCurrent = { fg = c.warning }
hl.SatelliteDiagnosticHint = { fg = c.hint }
hl.GrooveStatusDir = { fg = c.fg_muted }
hl.LazyGitUnstagedChanges = { fg = c.changed }
hl.LazyGitCherryPickedFg = { fg = c.keyword }
hl.LazyGitCherryPickedBg = { bg = c.bg2 }
hl.BlinkCmpKindEnum = { fg = c.type }
hl.FlashMatch = { fg = c.fg_bright, bg = c.search_bg }
hl.FlashCurrent = { fg = c.bg, bg = c.warning }
hl.RenderMarkdownBullet = { fg = c.keyword }
hl["@markup.heading.1"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.2"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.3"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.4"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.5"] = { fg = c.fg_bright, bold = true }
hl["@markup.heading.6"] = { fg = c.fg_bright, bold = true }
for _, kind in ipairs({ "Field", "Property" }) do
  hl["BlinkCmpKind" .. kind] = { fg = c.fg_sub }
  hl["CmpItemKind" .. kind] = { fg = c.fg_sub }
end
hl.CmpItemKindEnum = { fg = c.type }

for _, group in ipairs({
  "@string.special.path",
  "@string.special.url",
  "@markup.link.url",
  "qfFileName",
  "LazyUrl",
  "GrugFarResultsPath",
}) do
  hl[group] = { fg = c.path, underline = group:find("url") ~= nil }
end
hl.SnacksPickerLink = { fg = c.symlink }
hl["@function.builtin"] = { fg = c.module, italic = true }
-- Separate diagnostics from syntax roles (especially Groove Clear's neutral hint).
for name, role in pairs({ Error = "error", Warn = "warning", Info = "info", Hint = "hint", Ok = "success" }) do
  for _, prefix in ipairs({ "Diagnostic", "DiagnosticSign", "DiagnosticFloating" }) do
    hl[prefix .. name] = { fg = c[role] }
  end
  for _, prefix in ipairs({ "DiagnosticVirtualText", "DiagnosticVirtualLines" }) do
    hl[prefix .. name] = { fg = c[role], italic = true }
  end
  hl["DiagnosticUnderline" .. name] = { sp = c[role], undercurl = true }
end

-- Final semantic assignments: never infer a role from its old hue.
local roles = {
  Function = "function",
  ["@function"] = "function",
  ["@function.call"] = "function",
  ["@function.method"] = "function",
  ["@function.method.call"] = "function",
  ["@variable.member"] = "property",
  ["@property"] = "property",
  ["@field"] = "property",
  Operator = "fg_sub",
  ["@operator"] = "fg_sub",
  Directory = "directory",
  Tag = "keyword",
  ["@tag"] = "keyword",
  ["@markup.list"] = "special",
  ["@markup.link"] = "function",
  ["@markup.link.label"] = "function",
  ["@comment.note"] = "hint",
  gitcommitBranch = "branch",
  DiffviewReference = "branch",
  DiffviewFolderName = "directory",
  DiffviewFolderSign = "directory",
  SnacksPickerDirectory = "directory",
  SnacksPickerGitBranch = "branch",
  SnacksPickerGitBranchCurrent = "branch",
  SnacksPickerSpinner = "warning",
  SatelliteDiagnosticInfo = "info",
  SatelliteDiagnosticHint = "hint",
  RenderMarkdownInfo = "info",
  RenderMarkdownHint = "hint",
  RenderMarkdownLink = "function",
  RenderMarkdownBullet = "special",
  MiniIconsAzure = "blue",
  MiniIconsBlue = "blue",
  MiniIconsCyan = "aqua",
  MiniIconsOrange = "orange",
  MiniIconsPurple = "purple",
  MiniIconsRed = "red",
  LazyGitSearchingBorder = "focus",
  LazyGitCherryPickedFg = "branch",
  TelescopeMatching = "focus",
  FzfLuaFzfMatch = "focus",
  NeoTreeDirectoryName = "directory",
  NeoTreeDirectoryIcon = "directory",
  NvimTreeFolderName = "directory",
  OilDir = "directory",
  NeoTreeFileName = "fg",
  NvimTreeNormal = "fg",
  OilFile = "fg",
  OilHidden = "fg_dim",
  NeoTreeSymbolicLinkTarget = "symlink",
  OilLink = "symlink",
  OilFileExecutable = "executable",
  Added = "added_fg",
  Removed = "removed_fg",
  ["@diff.plus"] = "added_fg",
  ["@diff.minus"] = "removed_fg",
  GitSignsAdd = "added_fg",
  GitSignsDelete = "removed_fg",
  DiffviewFilePanelInsertions = "added_fg",
  DiffviewFilePanelDeletions = "removed_fg",
  DiffviewStatusAdded = "added_fg",
  DiffviewStatusCopied = "added_fg",
  DiffviewStatusDeleted = "removed_fg",
  SatelliteGitSignsAdd = "added_fg",
  SatelliteGitSignsDelete = "removed_fg",
}
for group, role in pairs(roles) do
  hl[group] = { fg = c[role] }
end
hl.DiffDelete = { fg = c.removed_fg, bg = c.removed_bg }
hl.GitSignsDeleteVirtLn = { fg = c.removed_fg, bg = c.removed_bg }
hl.SnacksDiffAddLineNr = { fg = c.added_fg, bg = c.added_bg }
hl.SnacksDiffDeleteLineNr = { fg = c.removed_fg, bg = c.removed_bg }
hl.Cursor = { fg = c.bg, bg = c.cursor }
for _, group in ipairs({ "@module", "@module.builtin" }) do
  hl[group] = { fg = c.module, italic = true }
end
hl["@function.builtin"] = { fg = c["function"], italic = true }
for _, group in ipairs({ "@variable.builtin", "@variable.parameter", "@variable.parameter.builtin" }) do
  hl[group] = { fg = c.special, italic = true }
end
hl["@constructor"] = { fg = c.special }
hl["@tag.builtin"] = { fg = c.keyword, italic = true }
hl["@tag.attribute"] = { fg = c.type, italic = true }
hl["@comment.note"] = { fg = c.bg, bg = c.hint }
hl["@lsp.typemod.variable.readonly"] = { link = "@constant" }
hl["@lsp.typemod.class.defaultLibrary"] = { link = "@type.builtin" }
for _, group in ipairs({
  "@string.special.path",
  "@string.special.url",
  "@markup.link.url",
  "qfFileName",
  "LazyUrl",
  "GrugFarResultsPath",
}) do
  hl[group] = { fg = c.path, underline = group:find("url") ~= nil }
end
for _, group in ipairs({ "TelescopeSelection", "FzfLuaCursorLine" }) do
  hl[group] = { bg = c.bg2 }
end
for _, group in ipairs({ "TelescopeBorder", "FzfLuaBorder" }) do
  hl[group] = { fg = c.bg3, bg = c.bg1 }
end
for _, group in ipairs({ "TelescopePromptPrefix", "FzfLuaFzfPrompt" }) do
  hl[group] = { fg = c.focus }
end
for _, group in ipairs({ "TelescopeTitle", "FzfLuaTitle" }) do
  hl[group] = { fg = c.bg, bg = c.focus }
end
for _, kind in ipairs({ "Function", "Method" }) do
  hl["BlinkCmpKind" .. kind] = { fg = c["function"] }
  hl["CmpItemKind" .. kind] = { fg = c["function"] }
end
for _, kind in ipairs({ "Field", "Property" }) do
  hl["BlinkCmpKind" .. kind] = { fg = c.property }
  hl["CmpItemKind" .. kind] = { fg = c.property }
end
for _, kind in ipairs({ "Enum", "Class", "Struct", "Interface" }) do
  hl["BlinkCmpKind" .. kind] = { fg = c.type }
  hl["CmpItemKind" .. kind] = { fg = c.type }
end
hl.BlinkCmpKindConstructor = { fg = c.special }
hl.CmpItemKindConstructor = { fg = c.special }
for _, group in ipairs({ "BlinkCmpKindOperator", "CmpItemKindOperator" }) do
  hl[group] = { fg = c.fg_sub }
end
for _, group in ipairs({ "BlinkCmpKindFolder", "CmpItemKindFolder" }) do
  hl[group] = { fg = c.directory }
end
hl.SnacksPickerLink = { fg = c.symlink }
hl.LazyGitCherryPickedBg = { fg = c.bg2 }
for i = 1, 6 do
  hl["@markup.heading." .. i] = { fg = c.type, bold = true }
end
hl["@markup.heading"] = { fg = c.type, bold = true }
-- Neutral surfaces: full accent fills only for explicit badges/search/TODO/labels.
for _, group in ipairs({ "LazyButtonActive", "MasonHighlightBlock", "MasonHighlightBlockBold" }) do
  hl[group] = { fg = c.focus, bg = c.bg2 }
end
hl.MasonHeaderSecondary = { fg = c.keyword, bg = c.bg2, bold = true }
-- Line-length strip (lua/linestrip) and its scrollbar marks.
hl.LineStripFaint = { bg = c.strip_faint }
hl.LineStripNeutral = { bg = c.strip_neutral }
hl.LineStripNear = { bg = c.strip_near }
hl.SatelliteLineLength = { fg = c.strip_mark }
-- Inline diagnostic boxes (lua/diagbox): solid icon cell, tinted message, muted source/code.
for name, key in pairs({ Error = "error", Warn = "warn", Info = "info", Hint = "hint" }) do
  local fg = c[({ error = "error", warn = "warning", info = "info", hint = "hint" })[key]]
  hl["DiagBox" .. name] = { fg = fg, bg = c["diag_" .. key .. "_bg"] }
  hl["DiagBox" .. name .. "Icon"] = { fg = c.bg, bg = fg, bold = true }
  hl["DiagBox" .. name .. "Meta"] = { fg = c["diag_" .. key .. "_meta"], bg = c["diag_" .. key .. "_bg"], italic = true }
end
-- Clojure: keep all 7 roles distinct and balanced:
--   :keywords    = orange (c.special, matching global @string.special.symbol)
--   core macros  = red (c.keyword, matching control flow/declarations)
--   core fns     = upright aqua (c["function"])
--   namespaces   = italic blue (c.module)
--   Java classes = yellow (c.type via @lsp.type.class)
hl["@string.special.symbol.clojure"] = { fg = c.special }
hl["@function.macro.clojure"] = { fg = c.keyword }
hl["@function.builtin.clojure"] = { fg = c["function"] }
-- clojure-lsp semantic tokens:
--   keyword = :keyword name (without `:`); match @string.special.symbol.clojure
--   macro   = def/defn/let/when/if/loop/...; set fg only so Treesitter italic
--             control flow (when/if/cond/loop/for) combines through cleanly
--   type    = namespace alias (`str` in `str/trim`); Java classes use `class`
--   event   = `/` separator in qualified symbols (`str/trim`)
hl["@lsp.type.keyword.clojure"] = { fg = c.special }
hl["@lsp.type.macro.clojure"] = { fg = c.keyword }
hl["@lsp.type.type.clojure"] = { fg = c.module, italic = true }
hl["@lsp.type.event.clojure"] = { fg = c.fg_muted }
-- crates.nvim (Cargo.toml inline versions and popups)
hl.CratesNvimLoading = { fg = c.fg_dim, italic = true }
hl.CratesNvimVersion = { fg = c.string }
hl.CratesNvimPreRelease = { fg = c.type }
hl.CratesNvimYanked = { fg = c.error }
hl.CratesNvimNoMatch = { fg = c.error }
hl.CratesNvimUpgrade = { fg = c.warning }
hl.CratesNvimError = { fg = c.error }
hl.CratesNvimPopupTitle = { fg = c.focus, bold = true }
hl.CratesNvimPopupPillText = { fg = c.bg, bg = c.focus }
hl.CratesNvimPopupPillBorder = { fg = c.focus }
hl.CratesNvimPopupDescription = { fg = c.fg }
hl.CratesNvimPopupLabel = { fg = c.fg_muted }
hl.CratesNvimPopupValue = { fg = c.fg }
hl.CratesNvimPopupVersion = { fg = c.string }
hl.CratesNvimPopupPreRelease = { fg = c.type }
hl.CratesNvimPopupYanked = { fg = c.error }
hl.CratesNvimPopupVersionDate = { fg = c.fg_dim }
hl.CratesNvimPopupFeature = { fg = c.special }
hl.CratesNvimPopupEnabled = { fg = c.string }
hl.CratesNvimPopupTransitive = { fg = c.module }
hl.CratesNvimPopupNormalDependenciesTitle = { fg = c.focus }
hl.CratesNvimPopupBuildDependenciesTitle = { fg = c.focus }
hl.CratesNvimPopupDevDependenciesTitle = { fg = c.focus }
hl.CratesNvimPopupDependency = { fg = c.fg }
hl.CratesNvimPopupOptional = { fg = c.fg_dim }
hl.CratesNvimPopupDependencyVersion = { fg = c.string }
hl.CratesNvimPopupLoading = { fg = c.fg_dim, italic = true }
hl.CratesNvimPopupUrl = { fg = c.path, underline = true }
-- RustOwl (ownership/lifetime underlines; group names are the plugin's)
hl.definitely_live = { sp = c.green, underline = true }
hl.maybe_initialized = { sp = c.green, undercurl = true }
hl.imm_borrow = { sp = c.blue, underline = true }
hl.mut_borrow = { sp = c.purple, underline = true }
hl.move = { sp = c.orange, underline = true }
hl.call = { sp = c.yellow, underline = true }
hl.shared_mut = { sp = c.red, undercurl = true }
hl.outlive = { sp = c.red, undercurl = true }

for name, val in pairs(hl) do
  vim.api.nvim_set_hl(0, name, val)
end
