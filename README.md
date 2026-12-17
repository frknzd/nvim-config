# Neovim config

Built on [LazyVim](https://www.lazyvim.org). Most of what you see is stock LazyVim, so its
[keymaps docs](https://www.lazyvim.org/keymaps) apply. This file only covers what's **different**.

> Tip: `<leader>?` shows every normal-mode keymap, including non-leader ones.

Requires Neovim ≥ 0.11 (tested on 0.13), git, a Nerd Font, and `ripgrep`/`fd` (used by LazyVim pickers).
Optional: `lazygit`, `tmux` (with `vim-tmux-navigator` on the tmux side), `clojure-lsp`.

## Layout

```
init.lua                  -> loads lua/config/lazy.lua
lazyvim.json              -> enabled LazyVim extras (see below)
lua/config/options.lua    -> option tweaks
lua/config/clojure_completion.lua -> clojure-lsp completion fixes (used by lsp.lua)
lua/config/conjure.lua    -> early REPL state setup, preserving LazyVim's Conjure init
lua/config/git_base.lua   -> shared "stack base" picker for diffview/gitsigns
lua/plugins/*.lua         -> one file per plugin / topic
lua/groove/, colors/, lua/lualine/themes/ -> Groove colorscheme
lua/linestrip/            -> line-length strip (+ satellite handler)
lua/neon/                 -> per-character typing afterglow (no theme changes)
lua/diagbox/              -> inline diagnostic boxes (vim.diagnostic handler)
after/queries/            -> treesitter query extensions
tests/*.lua               -> headless regression tests (see below)
```

## Neon effects

Groove stays unchanged. `lua/plugins/neon.lua` enables a mint flash on each typed
character, fading over 420 ms into its current syntax/LSP color. Toggle with
`<leader>uG` or `:NeonToggle`. Special buffers and large edits are excluded; the
animation is bounded to 96 characters and stops when the last highlight expires.
Tune `duration` and `color` in the plugin spec.

Kitty draws the soft text glow and full-width white trail. Normal mode shows white text
on black inside a white border; Insert mode keeps its vertical bar. Configure these
in `~/.config/kitty/neon.conf` and `shaders/neon.pipeline` (tracked in the
separate dotfiles repo). Reload Kitty with `Ctrl+Shift+F5`. Tune
`GLOW_STRENGTH` in the pipeline; comment `include neon.conf` in `kitty.conf` to
disable the terminal effects. Bloom applies throughout Kitty, including shells.

## LazyVim extras enabled

DAP core, test core (neotest), plus language support for **Clojure, Java, JSON, Markdown, Python, Rust, Tailwind,
TOML, TypeScript (vtsls)**. Toggle with `:LazyExtras`.

## General changes

| What | Where | Notes |
| --- | --- | --- |
| No format-on-save | `options.lua` | `vim.g.autoformat = false`. Format manually with `<leader>cf`. |
| `backupcopy=yes` | `options.lua` | Writes in place so `tail -f`/file watchers see changes. |
| Groove theme | `lua/groove/palette.lua`, `colors/groove.lua`, `lua/lualine/themes/groove.lua`, `colorschemes.lua` | Gruvbox base with semantic accents: red keywords, aqua functions, green strings, yellow types, purple constants, blue properties/modules, orange builtins/focus. Covers UI, Treesitter, LSP, diagnostics, git and installed plugins. |
| tmux navigation | `tmux.lua` | `<C-h/j/k/l>` moves across nvim splits **and** tmux panes. |
| Inline diagnostic boxes | `diagnostics.lua`, `lua/diagbox/` | Replaces native virtual text. The cursor line shows every diagnostic as a stacked rectangular box (solid icon cell + tinted message, source/code muted) to the right of the code, never covering it; falls back to below the line when it doesn't fit. Other lines show a small icon chip (with a count). Hidden in insert mode. Float is bordered with source and code; line numbers are severity-coloured. Toggle `<leader>uv`. |
| Scrollbar with markers | `satellite.lua` | IntelliJ-style bar showing git changes, diagnostics, search hits, marks, and lines over 100 chars (orange). Toggle `<leader>uM`. |
| Line-length strip | `lua/linestrip/`, `linestrip.lua` | Column 101 shades from faint grey to amber as nearby lines approach 100 chars (smoothed over ±4 lines). Lines past the limit are left untouched (they get an orange scrollbar mark instead). Purely visual. Colours: `strip_*` in `lua/groove/palette.lua`. Toggle `<leader>u\|`. |
| Diffview | `diffview.lua` | Git diff/history UI under `<leader>gv` (see below). |
| Explorer: collapse single dirs | `snacks.lua` | In the file explorer, `l` on a folder expands chains like `src/main/java/com/foo` in one go. |
| Fuzzy grep | `snacks.lua` | `<leader>sz` (root) / `<leader>sZ` (cwd): loads every non-blank line and fuzzy-filters it fzf-style, e.g. `fitpklist` → `fit_picker_list`. Like all pickers, it's smart-case: all-lowercase queries ignore case, any uppercase makes it case-sensitive. |
| Lazygit hide/toggle | `snacks.lua` | `<C-q>` hides the lazygit float instead of quitting, so reopening `<leader>gg` is instant (and refreshes git status); `q` still quits. |
| which-key everywhere | `which-key.lua` | Hints also in insert/terminal/cmdline modes. Scroll the popup with `<PageUp>/<PageDown>`. |
| Native snippets only | `snippets.lua` | No friendly-snippets; Blink uses Neovim's native snippet engine. |
| Reload changed files | `hotreload.lua` | Visible buffers reload when their file changes on disk. |
| Clear breakpoints | `dap.lua` | `<leader>dD` clears all DAP breakpoints. |
| Rust | `rust.lua`, `colors/groove.lua` | Clippy lints on save (`--no-deps`), rounded floats for `rustaceanvim` and `crates.nvim`, Groove highlights for `crates.nvim`, and extra buffer-local Rust keys (`<leader>cD` render diagnostic, `<leader>cE` explain error, `<leader>cM` expand macro, `<leader>cO` open Cargo.toml, `<leader>cP` parent module, `<leader>cT` runnables) alongside LazyVim's `<leader>cR`/`<leader>dr`. |
| Rust tests | `lazyvim.json` (`test.core` extra) | neotest with `rustaceanvim`'s adapter: `<leader>tr` nearest, `<leader>tt` file, `<leader>tT` all, `<leader>ts` summary, `<leader>to` output, `<leader>td` debug nearest. |
| RustOwl | `rust.lua`, `colors/groove.lua`, `~/.rustowl` | Rest the cursor on a variable (500 ms) to underline its lifetime (green; curly = maybe-initialized), immutable borrows (blue), mutable borrows (purple), moves (orange), calls (yellow), and lifetime errors (red curl). Analysis runs on save. Toggle `<leader>uo`. Server binary from the upstream installer in `~/.rustowl` (on `PATH` via `~/.zshenv`). |

### Diffview keys (`<leader>gv…`)

| Key | Action |
| --- | --- |
| `vv` | Toggle diffview (working tree vs index) |
| `vs` | Staged changes |
| `vm` | Current branch vs `origin/HEAD` (PR review) |
| `vp` | Current branch vs a picked stack parent (`parent...HEAD`) |
| `vl` | Stack commits one by one (`parent..HEAD` history) |
| `vh` | History of current file (or selection in visual mode) |
| `vH` | Repo history |

Inside a view: `q` closes it from any window, `<leader>b` toggles the file panel, `R` refreshes.

`vp`, `vl` and gitsigns' `<leader>ghP` share one base picker (`lua/config/git_base.lua`).
The nearest ancestor branch is listed first as "stack parent", so `<CR>` usually picks it.
`<leader>ghP` switches signs, hunk previews and `<leader>ghd` in every buffer to diff against
the point where the branch left the picked base (stack parent, `origin/HEAD`, ...); press it again
to go back to the index.

## Completion & LSP (`lsp.lua`)

- **blink.cmp** handles completion *and* signature help (Noice's signature popup is disabled
  because it disappears as soon as you type).
- `<C-Space>`: one toggle — shows signature help inside function arguments, completion elsewhere.
  `<C-e>` and `<C-k>` are unmapped (blink and LazyVim's LSP keys), so `<C-k>` enters digraphs again.
- Compact, bordered menu with docs auto-shown after 250 ms; no ghost text.
- Signature help dims inactive parameters so the current one stands out.
- Links in LSP hover docs (`file://…#L12`) open in a normal editor window at that line.
- The JSON extra already configures `jsonls`.
- `tailwindcss` only starts in projects with a `tailwind.config.*`/`postcss.config.*` or a
  `package.json` that lists `tailwindcss` (lspconfig would start it in any git repo), and runs from
  that directory so relative `content` paths resolve.

## Clojure

Most custom work lives here.

- **clojure-lsp root detection**: in a monorepo, uses the *outermost* `.lsp/config.edn` inside the
  git repo, so there's one server for the whole repo instead of one per module.
- **Completion fixes** (`config/clojure_completion.lua`): removes duplicates, hides CLJS-only
  symbols in `.clj` files, shows the namespace next to each item, and after 3+ chars suggests
  public vars from **not-yet-required namespaces** — accepting one adds the `:require` for you.
- **Conjure, two REPLs at once** (`config/conjure.lua`): `.clj`/`.cljc`/`.edn` buffers talk to the JVM nREPL
  (`.nrepl-port`), `.cljs` buffers talk to shadow-cljs (`.shadow-cljs/nrepl.port`). Switching
  buffers switches REPL automatically. Conjure will **not** auto-start a babashka REPL — start
  your own REPL first.
- **Lazy loading** (`clojure.lua`): Conjure, nvim-paredit and baleia load only for Clojure buffers
  (the extra loads them for every file).
- **Structural editing**: parinfer is **off**. Classic `paredit` handles insert mode only
  (auto-closing/balanced `()[]{}""`, protected backspace/delete). `nvim-paredit` (from the
  LazyVim Clojure extra) still provides slurp/barf etc. in normal mode.

## Tests

`tests/run.sh` runs all headless checks:

| File | Covers |
| --- | --- |
| `config.lua` | clojure-lsp/tailwind root detection, Conjure init, Clojure lazy loading, theme isolation, snippets/JSON |
| `groove.lua` | colorscheme roles and treesitter captures |
| `linestrip.lua` | line-length strip |
| `clojure-completion.lua` | completion filtering and namespace discovery |
| `structural-editing.lua` | paredit insert-mode behaviour |
