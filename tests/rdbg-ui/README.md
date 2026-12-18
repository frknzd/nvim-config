# Configured terminal walkthrough

From the checkout root, choose a fresh private capture directory:

```sh
sh tests/rdbg-live/capture.sh --ui /tmp/rdbg-ui-review
```

This is an opt-in integration test, not part of `tests/run.sh`. It targets the shipped LazyVim
config on macOS/Apple Silicon with its plugins already installed, `nvim`, tmux, Python 3 (stdlib
only), Rust (`rustc`/Cargo) and Mason CodeLLDB. Tested versions and known defects:
[manual.md](../rdbg-live/manual.md). Override the executable with `RDBG_CODELLDB=/absolute/path`
and per-assertion timeout with `RDBG_CAPTURE_TIMEOUT=20`. The selected keys, Snacks pickers,
Groove truecolor, fixture line numbers, compiled instruction mappings and CodeLLDB's SIGSTOP on
pause are **intentional assertions**, not portable goldens for other adapters/toolchains.

- `capture.sh` creates a private tmux server/socket with no user tmux config. `run.py` runs ordinary
  interactive `nvim` in a detached `rdbg-ui-<pid>` session, initially 200×50. A temporary
  `XDG_CONFIG_HOME/nvim` symlink points at this checkout, including from a worktree. State, watches,
  cache and the project are temporary; the installed plugin/data directory is reused. No playground
  checkout required. The temporary copy of `tests/rdbg-live/fixture.rs` adds a blocking stdin read
  after `report(40)` so the test can pause and resume it without racing a timer.
- `setup.lua` checks the configured rdbg instance and supplies a single-file CodeLLDB launch target.
  F9 and F5 do the actual setup and launch. The driver sends keys, SGR mouse events and resizes
  through tmux, **not** `:dispatch`, `feedkeys` or a mock adapter. A private Neovim RPC socket
  supplements screen checks for focus, mode, unchanged rows, request sequence and window identity,
  and disconnects/quits on cleanup. The shell trap removes the private server and temporary tree.
- `screen.py` polls `capture-pane -p`, saves `-p -e` frames and text, and checks foreground/background
  RGB at named text cells (including SGR state carried across rows). Inspect `200x50.ansi`,
  `from-source.ansi`, `from-assembly.ansi`, `data.txt`, `exception-narrow.txt`, `exit.txt`, etc.
  Replay ANSI files in a wide truecolor terminal. A failure prints a traceback and saves `failure.*`;
  the command exits nonzero. Captures can contain **stack memory, local paths and notifications**;
  do not commit them. Use a fresh directory each time to avoid stale captures.

The older `capture.sh <preview.lua> <out_dir>` path still runs the isolated `--clean` static/live
previews. This suite tests what arrives **inside tmux**, not physical fn-key routing through
macOS/kitty, font rasterization, desktop screenshots or the user's tmux bindings.
