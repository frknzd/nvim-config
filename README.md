# Neovim config

Built on [LazyVim](https://www.lazyvim.org). Most of what you see is stock LazyVim, so its
[keymaps docs](https://www.lazyvim.org/keymaps) apply. This file only covers what's **different**.

> Tip: `<leader>?` shows every normal-mode keymap, including non-leader ones.

Requires Neovim ≥ 0.11 (tested on 0.13), git, a Nerd Font, and `ripgrep`/`fd` (used by LazyVim pickers).
Optional: `lazygit`, `tmux` (with `vim-tmux-navigator` on the tmux side), `clojure-lsp`,
`brew install llvm gcc` (newest Clang/clangd and GCC for C/C++).

## Layout

```
init.lua                  -> loads lua/config/lazy.lua
lazyvim.json              -> enabled LazyVim extras (see below)
lua/config/options.lua    -> option tweaks
lua/config/clojure_completion.lua -> clojure-lsp completion fixes (used by lsp.lua)
lua/config/clojure_definition.lua -> clojure-lsp definition fixes (used by lsp.lua)
lua/config/jar_uri.lua            -> read-only buffers for zipfile:// jar entries
lua/config/conjure.lua    -> early REPL state setup, preserving LazyVim's Conjure init
lua/config/git_base.lua   -> shared "stack base" picker for diffview/gitsigns
lua/config/cpp.lua        -> C/C++ toolchain picker, single-file build/run/debug (used by cpp.lua)
lua/plugins/*.lua         -> one file per plugin / topic
lua/groove/, colors/, lua/lualine/themes/ -> Groove colorscheme
lua/linestrip/            -> line-length strip (+ satellite handler)
lua/neon/                 -> per-character typing afterglow (no theme changes)
lua/diagbox/              -> idle diagnostic cards (vim.diagnostic handler)
lua/mcursor/              -> keymaps for native multicursor (:h mcursor)
lua/termcursors/          -> native multicursors as real kitty cursors (direct and in tmux), hidden under floats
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

DAP core, test core (neotest), plus language support for **C/C++ (clangd), Clojure, Java, JSON, Markdown, Python, Rust, Tailwind,
TOML, TypeScript (vtsls)**. Toggle with `:LazyExtras`.

## General changes

| What | Where | Notes |
| --- | --- | --- |
| No format-on-save | `options.lua` | `vim.g.autoformat = false`. Format manually with `<leader>cf`. |
| `backupcopy=yes` | `options.lua` | Writes in place so `tail -f`/file watchers see changes. |
| Groove theme | `lua/groove/palette.lua`, `colors/groove.lua`, `lua/lualine/themes/groove.lua`, `colorschemes.lua` | Gruvbox base with semantic accents: red keywords, aqua functions, green strings, yellow types, purple constants, blue properties/modules, orange builtins/focus. Covers UI, Treesitter, LSP, diagnostics, git and installed plugins. |
| tmux navigation | `tmux.lua` | `<C-h/j/k/l>` moves across nvim splits **and** tmux panes. |
| Popup frames | `lua/config/popup.lua` | Heavy square corners, matching vertical sides and half-cell background fills along the open top and bottom: aqua for completion and signature help, blue for documentation and general popups, severity colors for diagnostic cards. |
| Diagnostic cards | `diagnostics.lua`, `lua/diagbox/` | Signs and undercurls stay in place. After 300 ms in Normal mode, a neutral float previews one message without moving code. `]D` / `[D` cycle messages while a multi-message card is open; otherwise they retain last/first navigation. `<leader>cd` opens full details. `<leader>uv` toggles automatic previews. |
| Scrollbar with markers | `satellite.lua` | IntelliJ-style bar showing git changes, diagnostics, search hits, marks, and lines over 100 chars (orange). Toggle `<leader>uM`. |
| Line-length strip | `lua/linestrip/`, `linestrip.lua` | Column 101 shades from faint grey to amber as nearby lines approach 100 chars (smoothed over ±4 lines). Lines past the limit are left untouched (they get an orange scrollbar mark instead). Purely visual. Colours: `strip_*` in `lua/groove/palette.lua`. Toggle `<leader>u\|`. |
| Multicursor | `lua/mcursor/`, `lua/termcursors/`, `multicursor.lua` | Neovim's native multicursor in two visible phases. **Place** (dotted silver outlines, only the main cursor moves): `<C-q>` drops/removes a cursor (Visual: one per line), `<C-n>` keeps the main cursor's match and goes to the next match of the word/selection (like Ctrl-D in VS Code), `<C-x>` skips it. **Edit** (solid white, motions like `w`/`f,`/`0` move every cursor): starts with the first edit or Insert mode, or `<Esc>`. Edits and typing happen at every cursor live; `<Esc>` in Edit clears them. `<leader>m`: `/` cursors on every search match, `f` toggle place/edit, `]`/`[` cycle, `v` restore, `+` number them, `x`/`c` remove/clear. In kitty they are real terminal cursors (kitty's multiple cursors protocol, drawn by `termcursors` instead of Neovim's TUI, whose cursors show through the completion menu and other floats), shaped like the main cursor and drawn hollow by the outline shader (`MC_ACTIVE`/`MC_WAITING` in `~/.config/kitty/shaders/neon.pipeline` = palette `mc_active`/`mc_waiting`). With cursors, picking a completion item no longer previews it in the text (blink `auto_insert`: the preview would be mirrored to every cursor and then inserted again). Inside tmux `termcursors` works through passthrough, shifted by the pane, and clears them when the pane is hidden, resized or in copy-mode (needs `allow-passthrough all` and the SIGUSR1 hooks in `~/.tmux.conf`). Other terminals: `MCursorPlace`/`MCursorEdit` blocks. |
| Diffview | `diffview.lua` | Git diff/history UI under `<leader>gv` (see below). |
| Explorer: collapse single dirs | `snacks.lua` | In the file explorer, `l` on a folder expands chains like `src/main/java/com/foo` in one go. |
| Fuzzy grep | `snacks.lua` | `<leader>sz` (root) / `<leader>sZ` (cwd): loads every non-blank line and fuzzy-filters it fzf-style, e.g. `fitpklist` → `fit_picker_list`. Like all pickers, it's smart-case: all-lowercase queries ignore case, any uppercase makes it case-sensitive. |
| Lazygit hide/toggle | `snacks.lua` | `<C-q>` hides the lazygit float instead of quitting, so reopening `<leader>gg` is instant (and refreshes git status); `q` still quits. |
| which-key everywhere | `which-key.lua` | Hints also in insert/terminal/cmdline modes. Scroll the popup with `<PageUp>/<PageDown>`. |
| Native snippets only | `snippets.lua` | No friendly-snippets; Blink uses Neovim's native snippet engine. |
| Reload changed files | `hotreload.lua` | Visible buffers reload when their file changes on disk. |
| Clear breakpoints | `dap.lua` | `<leader>dD` clears all DAP breakpoints. |
| Rust | `rust.lua`, `colors/groove.lua` | Clippy lints on save (`--no-deps`), rounded floats for `rustaceanvim` and `crates.nvim`, Groove highlights for `crates.nvim`, and extra buffer-local Rust keys (`<leader>cD` render diagnostic, `<leader>cE` explain error, `<leader>cM` expand macro, `<leader>cO` open Cargo.toml, `<leader>cP` parent module, `<leader>cT` runnables) alongside LazyVim's `<leader>cR`/`<leader>dr`. |
| C/C++ | `cpp.lua`, `lua/config/cpp.lua` | clangd from Homebrew LLVM (falls back to `PATH`), with `--query-driver` so GCC's libstdc++ headers resolve. Pick compiler (Homebrew Clang, newest Homebrew GCC, Apple Clang) and C++/C standard with `<leader>cv` / `:CppToolchain` (default Homebrew Clang, `c++2c`, `c23`; remembered across sessions). `<leader>cx` builds and runs the current file in a right split, `<leader>cX` builds with `-g -O0` and debugs it with codelldb. Files without `compile_commands.json`/`compile_flags.txt` get the same compiler/flags in clangd, so diagnostics match the build; project files keep their own flags. `<leader>ch` switches source/header. |
| Rust tests | `lazyvim.json` (`test.core` extra) | neotest with `rustaceanvim`'s adapter: `<leader>tr` nearest, `<leader>tt` file, `<leader>tT` all, `<leader>ts` summary, `<leader>to` output, `<leader>td` debug nearest. |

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

## Debugger workspace (`rdbg`)

`lua/rdbg/` replaces the dap-view sidebar with a native Neovim tab built from ordinary windows
around the real, editable source buffer. It is a UI over nvim-dap, CodeLLDB, rustaceanvim and
LazyVim's `dap.core`; it is not a debugger engine. `lua/plugins/dap.lua` calls `require("rdbg").setup()`
and registers `require("rdbg").keys()` as lazy.nvim keys. Specs: `lua/rdbg/CONTRACT.md`.

### Prerequisites

- Neovim >= 0.11 (tested on 0.13.0), nvim-dap, `rustaceanvim`, and CodeLLDB at
  `~/.local/share/nvim/mason/bin/codelldb` (Mason). Rust targets need debug info.
- Optional: the `disassembly` treesitter parser (`dap.lua` ensures it) and asmdoc `K` for instruction docs.
- F-keys need a terminal that delivers them (see *Keys*). Mouse needs `mouse` enabled and a terminal that reports it.

### Workspace

It opens once, when a session launches, in a new tab; your editing tabs, maps and buffers are untouched.
The first stop focuses Source unless you already focused another tool.
Default tabs are Locals, Stack and Output; Watch, REPL, Registers, Assembly, Memory appear when wanted/supported.

```
wide (>=160 cols and >=38 lines)
+--------------------+--------------------+-----------+
| Source (editable)  | Assembly           | Stack     |
|  winbar: phase,    |  interleaved with  | Threads   |
|  function, file:ln |  source, L<line>   | Breakpts  |
+--------------------+--------------------+-----------+
| Locals / Watch / Registers              | Output    |
|                                         | REPL      |
+-----------------------------------------+-----------+
 right column ~24%, lower band ~30%, Source ~55% of the top-left width
```

| Size | Layout |
| --- | --- |
| wide (>=160x38) | as above |
| standard (>=100x28) | Source above inspector on the left, Stack above Output on the right; Assembly shares the Source window (swap with the Assembly/Source tab) |
| compact (else, down to 16 lines) | Source/Assembly above one tabbed tools dock (Locals, Watch, Registers, Stack, Threads, Breakpoints, Output, REPL) |
| very short (<16 lines) | Source only; reach tools through the palette |

Thresholds and proportions: `layout = { wide_columns, wide_lines, standard_columns, standard_lines, compact_lines,
min_width, min_height, rail, lower, source }` in `lua/rdbg/options.lua` (defaults 160/38/100/28/16/26/5/0.24/0.30/0.55);
pass as `require("rdbg").setup({ options = { layout = { ... } } })`. Native resizes survive refreshes,
zoom, hide and size changes.

Source winbar: phase/reason, function, `file:line`; an `[instruction]` badge on Assembly means stepping is per
instruction. Tool windows have tab labels in their winbar and exactly one contextual footer (hints shorten
before content does). Colour is always paired with a marker: `->` executing line, `^` inspected frame, `*` changed
value, `B` breakpoint.

Assembly: rows are coloured by source line (splitasm style), each instruction has an `L<line>` label,
`; file:line text` headers separate source runs, function headers mark function boundaries, and cursor/PC
highlights go both ways (Source <-> Assembly). Missing optional DAP capabilities hide the view instead of showing a blank.
In paused Assembly, `[s` / `]s` jump to the first instruction of the previous / next mapped source run, skipping
unmapped rows. Separate runs of the same source line count separately. At the edge of the loaded range, use
`[a` / `]a` to load the adjoining instruction range before/after the current model; the browsed
instruction, execution point and selected frame are kept.

Exception stops: when the adapter reports one (stopped `text`/`description`, plus `exceptionInfo` if
`supportsExceptionInfoRequest`), the Source winbar appends `type: message (details)` after `paused: <reason>`. On a
narrow winbar it degrades details, then message, then the exception, leaving the reason. Resuming, a new stop or restart clears it.

Breakpoint editor: `e` on a Breakpoints row, or the palette ("Edit breakpoint condition / hit count / log message") from Source on the cursor line, edits
condition, hit count and log message, offering only what the adapter advertises once initialized. Cancel changes nothing, an
empty input clears that field, disabled breakpoints stay disabled, and it is refused while run-to-cursor owns breakpoints.

Data breakpoints: `B` on a Locals/Watch value row asks the adapter (`dataBreakpointInfo`) and offers only the access types it
reports (needs `supportsDataBreakpoints`). They are listed in Breakpoints as `[state] access variable · rejection ·
description` (Enter shows the full target, access and rejection) and dropped when the run ends or restarts, since
data IDs never outlive their session.

Memory inspector: `m` on a Locals/Watch/Registers row with a `memoryReference` (paused, `supportsReadMemoryRequest`)
opens the read-only Memory view (inspector pane): one 128-byte page, exact returned base address, relative hex offsets,
`??` for unreadable bytes. `[m` / `]m` page by signed byte offset. References are never reused across stops.

js-debug: `lua/rdbg/jsdebug.lua` (installed by `lua/plugins/dap.lua` as an nvim-dap `on_config` listener) enriches
`pwa-node`/`node` launch and attach configs with `__workspaceFolder`, `outFiles` and `resolveSourceMapLocations`
(project root = absolute `cwd`, else nvim's cwd), so breakpoints in `.ts` files bind before launch. Keys you set are never overwritten.

### Keys

Global (normal mode; also usable from Source and every tool window):

| Key | Action | Fallbacks |
| --- | --- | --- |
| `<F5>` | start / continue | `<leader>dc` |
| `<S-F5>` | terminate | `<F17>` (xterm code), `<leader>dt` |
| `<F6>` | pause a running session | |
| `<F9>` | toggle breakpoint (source line, or instruction in Assembly) | `<leader>db` |
| `<F10>` | step over (by instruction when Assembly is focused) | `<leader>dO` |
| `<F11>` | step into (same granularity rule) | `<leader>di` |
| `<S-F11>` | step out | `<F23>`, `<leader>do` |
| `<C-F10>` | run to cursor | `<F34>`, `<leader>dC` |
| `<leader>du` | toggle (hide/restore) workspace | |
| `<leader>dm` | command palette (every action, its key, disabled reason; move/zoom/reset) | |
| `<leader>d.` | return to execution point | |
| `<leader>dj` / `<leader>dk` | inspect callee / caller frame (no execution change) | |
| `<leader>de` | evaluate (cursor expression / visual selection) | |
| `<leader>dr` | toggle REPL | |
| `<leader>dD` | clear all breakpoints | |

Tool windows, normal mode (Source is never mapped):

| Key | Where | Action |
| --- | --- | --- |
| `<Tab>` / `<S-Tab>` | any tool | next / previous view in this pane |
| `q` | any tool | hide workspace (does not stop the program) |
| `g?` | any tool | keys for this view |
| `<C-h/j/k/l>` | any tool, incl. REPL insert and terminal mode | move window (via `config.navigate`, so tmux panes too) |
| `<CR>` | Locals/Watch/Registers/Stack/Threads/Breakpoints | inspect / select frame or thread / jump |
| `l` / `h` | Locals/Watch/Registers | expand / collapse or go to parent |
| `s` | Locals/Watch/Registers | set value |
| `m` | Locals/Watch/Registers | inspect memory of the row (Memory view) |
| `[m` / `]m` | Memory | previous / next 128-byte page |
| `B` | Locals/Watch | data breakpoint (watchpoint) on the value |
| `[a` / `]a` | Assembly | load earlier / later instructions |
| `[s` / `]s` | Assembly | jump to previous / next mapped source run |
| `i` / `e` / `d` | Watch | add / edit / delete watch |
| `t` / `d` / `e` | Breakpoints | enable-disable / delete / edit condition, hit count, log message |
| `i` | Output (log buffer only) | type into the program; terminals keep native `i` |
| `K` | Assembly | instruction docs (asmdoc) |

Move, zoom and reset have no key: use the palette (`<leader>dm`), or the footer/tab clicks. Mouse equals keyboard:
click a tab label to show that view, a disclosure triangle to expand, a frame/thread/breakpoint row to select,
double-click to open; native drag/resize is not intercepted. Keyboard-only route from Source: `<leader>dm`
(palette), `<C-l>`/`<C-j>` into a tool window, `<Tab>` between its views, `<C-h>`/`<C-k>` back.
In the palette: type to filter; `<C-n>`/`<C-j>`/`<Down>` and `<C-k>`/`<Up>` move; `<CR>` runs; `<Esc>`/`<C-c>`/`q` cancel (focus is restored).

### Watches, source-less frames, exit

- Watches persist per project root as a JSON string array in `stdpath("state")/rdbg/<sha256(root)>.json`
  (directory 0700), never inside the project. To remove one: focus Watch, select the root row, `d` while paused.
  To remove all: delete that file. An unreadable/invalid file disables saving and shows its path.
- Source-less frames (no file) show `[no source]` in Call Stack and are inspectable through Assembly and registers;
  the editable Source window is left alone.
- The workspace follows the focused session. When the program ends the workspace stays with a final snapshot and
  exit status until dismissed (`q`, `<leader>du`); a hidden workspace never reopens on exit. `q`/`<leader>du`
  only hide; the session keeps running. Stop it with `<S-F5>`/`<leader>dt`. After dismissal your layout is restored.

### Capability limits

Instruction stepping/breakpoints, Assembly and Registers depend on adapter capabilities (`supportsSteppingGranularity`,
`supportsDisassembleRequest`, `supportsInstructionBreakpoints`, a registers scope); when missing, the action
is disabled with the reason in the palette (no silent fallback to source stepping). No type index, pins,
visualizers, remote debugging or custom engine. CodeLLDB without a Rust plugin ("no plugin for the language rust")
shows limited variables. JS/Python/C++ are exercised by `tests/rdbg-live/`.

### Troubleshooting

- F-key does nothing: use the `<leader>d` fallback; for S-F5/S-F11/C-F10 the xterm codes `<F17>/<F23>/<F34>`
  are also bound. macOS: F-keys may need `fn`, and F11 may be taken by the OS. tmux: `set -g xterm-keys on`, `extended-keys on`.
- `<C-h/j/k/l>` leaves the REPL/terminal: ensure tmux-navigator is configured on the tmux side.
- Nothing opens on `<leader>dc`: check `:checkhealth dap`, CodeLLDB path, and `:lua =require("rdbg").handle()`.
- Hidden by accident: `<leader>du`. Layout wrong after resize: palette -> Reset layout.

### Verification

Offline (headless, no adapters; nonzero exit on failure): `sh tests/run.sh`.
Live (real CodeLLDB, js-debug, debugpy, end-to-end latency):

```sh
sh tests/run.sh
sh tests/rdbg-live/run.sh --configured [out_dir]   # summary.md, per-check logs
```

`--configured` loads the user's configuration and asserts `rdbg` comes from this checkout, so it fails when run from a
worktree against `~/.config/nvim`. From a worktree use
`d=$(mktemp -d); ln -s "$PWD" $d/nvim; XDG_CONFIG_HOME=$d sh tests/rdbg-live/run.sh --configured`.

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
- **Go to definition into libraries** (`config/jar_uri.lua`, `config/clojure_definition.lua`):
  `zipfile://…jar::…` targets (stdlib, dependencies) open as read-only buffers that stay attached
  to the server. In a monorepo, a jar target is swapped for the version on the current module's
  classpath (from `:project-specs` `:classpath-cmd`), and Java class targets land on the class
  declaration instead of line 1.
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
| `termcursors.lua` | multicursor cells, tmux passthrough/visibility, palette ↔ kitty shader colour |
| `mcursor.lua` | multicursor phases, keymaps and live edits at every cursor (async, quits by itself) |
| `clojure-completion.lua` | completion filtering and namespace discovery |
| `clojure-definition.lua` | per-module library versions and Java class targets for go-to-definition |
| `structural-editing.lua` | paredit insert-mode behaviour |
| `rdbg/*.lua` | offline rdbg modules and the composed workspace against a fake nvim-dap |
| `rdbg-live/*.lua` | opt-in: real adapters and latency (`tests/rdbg-live/run.sh`) |
