# rdbg terminal gate (nvim-s3r.17 / nvim-9rl)

**Partially observed, 2026-12-18.** Run from the checkout root:

```sh
sh tests/rdbg-live/capture.sh --ui /tmp/rdbg-ui-review
```

[Harness, prerequisites and limits](../rdbg-ui/README.md). OBSERVED below means the configured
Neovim TUI in a private tmux PTY, *not* a human pressing hardware keys. macOS arm64, nvim 0.13.0,
tmux 3.8a (private config, default extended-keys, `TERM=tmux-256color`, `COLORTERM=truecolor`;
outer environment `xterm-kitty`), rustc 1.100.1, CodeLLDB 1.12.3. Kitty remote control was not
reachable; no desktop screenshots. Each named frame has `.txt` and `.ansi` files in the output
directory. A successful run checks the assertions, **not** absence of the defects below.

## Observed walkthrough — temporary `fixture.rs`, not the playground

| Area | OBSERVED in the command above | Limit / follow-up |
| --- | --- | --- |
| Launch | `editor` → `breakpoint` → `200x50`: F9 sign at line 19, F5 launches, one debug tab, Source focused, `paused: breakpoint`, function/file:line and real `total=40`, `delta=2`. | The test supplies the target; it selects `rdbg-ui` if Cargo discovery also offers targets. |
| Resize | `200x50`: Source / Assembly / Stack above Locals and Output. `120x32`: Source/Assembly share a pane. `80x24`: Source above one dock; Tab reaches all nine tools, including Memory. `80x14`: Source only, palette still usable. `wide-again`: splits return. | **Broken:** Source cursor moved 19→11→7, PC offscreen in compact (nvim-t1h). A short Output line became `rdbg` instead of `rdbg start` (nvim-amp). |
| Assembly | Function header `fixture::calculate:`, `; fixture.rs:…`, `->` and `L19`. ANSI checks distinguish L17/L18 label backgrounds and instruction foregrounds. Moving Source to 18 and browsing Assembly at L17 moves the shared highlight both ways (`from-source`, `from-assembly`). `[a` and `]a` grow the model while retaining the browsed instruction and PC (`earlier`, `later`). | Fixed backwards CodeLLDB request and stray `>` tab marks. Relative gutters still compete with source labels (nvim-8eu); navigating by source run is missing (nvim-t91). |
| Step and run | `instruction-F10` and `instruction-F11` advance PC within line 19. F10 from Memory steps by line; F11 in Source and Space-dO/di step by line. Ctrl-F10 and Space-dC run to 29 and 32. Shift-F11 and Space-do return to `report` at 41. Shift-F5 and Space-dt disconnect. Space-dc starts again; Space-db toggles a sign and Space-dD clears. | The `[instruction]` badge also shows with Source focused (nvim-nje). |
| Stack / mouse | No Stack gutter (`│  ➜ fixture::calculate`); SGR clicks switch tabs, expand `record`, select `report`; Enter inspects caller (`caller`), Space-dk/dj inspect main/report, Space-d. returns to PC. | **Broken in a separate probe:** rapid double click on disclosure entered Visual, not inspect (nvim-7m9). |
| Controls | `g?` → `help`, q closes help. Space-dm filters commands, Esc cancels, move Watch to navigation, reset, zoom/restore (`moved`, `zoom`); q in Watch hides, Space-du restores mid-stop. Tab and Shift-Tab cycle; Ctrl-j/k and Ctrl-l/h navigate from Source/tools. REPL insert Ctrl-h and terminal Ctrl-h move left; Ctrl-l returns. | Fixed blink completion taking palette Enter. Contextual hints briefly appeared then gave way to lualine, even at 80 columns (nvim-wb0). Selected labels alone don't distinguish focus. |
| Watches / changes | `i` adds an invalid expression; `Enter to retry` returns after Enter and a new DAP request (`retry`); `d` deletes. `total` evaluates to 40, isolated state JSON checked and value visible after relaunch (`restart`). `changed` shows `* 42`. | Same nvim process; not a cross-process persistence test. |
| Breakpoint editor | `e` in Breakpoints offers all three fields (`edit`); set `total == 40`, inspect through Source palette, cancel; retained condition and hit on next run. Source palette created a logpoint at 33 and hit count 1 at 35; REPL printed `rdbg-trace` without a stop at 33, stopped at 35 (`log-and-hit`, `hit-stop`). | Fixed unnecessary Breakpoints gutter. Did not test a false condition or N>1. |
| Data breakpoints | `B` on Watch and Locals offered read/write/readWrite; cancelled Watch prompt, picked write in Locals. Listed (`data`), stopped at `paused: data breakpoint` with `* 45` (`write-stop`), then deleted. | Fixed (nvim-3n4): rows lead with `[state] write total`, kept at 120x32 (`data-120x32`); Enter shows the full description (`data-detail`). |
| Memory | `m` on Locals total: base address, `+0x00  28 00 00 00` through `+0x60` (32 bytes/row), `+0x7C` at 40 columns (4 bytes/row). `]m` advances exactly 128 bytes, `[m` returns; after F10 `Stale snapshot` (`memory*`). | Resize keeps the last byte selected. |
| Pause / exception | F6 at blocking stdin stops in `read`: `paused: exception Signal: signal SIGSTOP`, Assembly still populated, `No readable source for this frame`. At 34×22 only `paused: exception` remains; enlarging restores the message and F5 clears it (`exception*`). Palette/help show F6 disabled while paused. | A real signal exception, not a Rust panic or a nested exception details payload. |
| Terminal / exit | Output `i`, send `hello`, Ctrl-\\ Ctrl-n; `received: hello`, `exited (0)` and stale snapshot remain until q. `restored` has original window IDs/layout, one tab, unsaved `KEEP THIS` split and working leader keys. | `exit` (pause/resume) and `exit-failure` (no stop) distinguish program exits 0 and 7 from the terminal helper below. Layout restoration does not imply cursor restoration. |

### CodeLLDB integrated terminal (nvim-ai1)

`Program` is the DAP `exited.exitCode`. When the terminal job is `codelldb-launch`,
Neovim's `[Process exited …]` reports that helper, **not** the program sharing its TTY.
With CodeLLDB 1.12.3, nvim-dap's `dap.server_executable` close hook sends SIGTERM on
`terminated`, which can interrupt [Terminal::drop](https://github.com/vadimcn/codelldb/blob/v1.12.3/src/codelldb/src/terminal.rs)
before it writes the JSON reply. The helper then prints `EOF while parsing a value` and exits 1.
This reproduced without rdbg for program exits 0 and 7, both with and without pause/resume.
Delaying SIGTERM in an isolated diagnostic let the helper exit 0 in all four runs. rdbg leaves
adapter cleanup to nvim-dap rather than replacing its private hook or filtering terminal text.

## UNOBSERVED — human checks still open

Record terminal emulator/version, `$TERM`, tmux `extended-keys`, macOS fn-key setting and nvim version.
Keep nvim-s3r.17 open until manual sign-off. Don't edit the playground repository.

- [ ] `cd ~/Workspace/dbg-playground && nvim src/main.rs`: note `:tabs`, `:ls` and original view. Wide and compact, F9 on `let m = mix(4, 5);` and `let s = a + b;`, F5, pick the real project target. F11 into `mix`; check `a=4 b=5`, F10 through `s=9`, `p=27`, branch returns `23`. Try `a + b`, `s * 3` watches, deletion and persistence in another nvim process.
- [ ] Physical F5/F6/F9/F10/F11, Shift-F5/Shift-F11/Ctrl-F10 and macOS F11 capture. Test F17/F23/F34 aliases if needed. Harness sends named tmux keys (Shift-Tab = `BTab`), bypassing the OS and outer emulator.
- [ ] Personal tmux navigation and real mouse: Ctrl-h/j/k/l in all modes and across actual panes, double click, native split drag, keep manual widths across hide/resize. Try q in every tool, confirm Source q and ordinary maps unchanged. Confirm perceived Groove contrast, muted types and focus by eye.
- [ ] Other editor edge cases: disabled or unsupported breakpoint fields, empty clears, false conditions and repeated hits, refusal during run-to-cursor, data breakpoint expiration on restart, unsupported adapters, unreadable `??` bytes and memory from Watch/Registers, running Assembly paging disabled.
- [ ] A Rust panic or JS exception with nested details; source-less stack selection with `[no source]` and editable Source untouched. Pre-launch TypeScript breakpoint binding and user-specified `outFiles` / `__workspaceFolder` in the configured TUI.
- [ ] Compare original tabs, buffers, views, maps and unsaved text on dismissal, edit/write a disposable file, check hidden exit and no unwanted reopen.

## Other automation (not terminal-key evidence)

`sh tests/run.sh` runs offline regressions. `sh tests/rdbg-live/run.sh --configured` previously passed
with the checkout as `XDG_CONFIG_HOME/nvim` (2026-12-18; Rust, C++, Python, Node, e2e and clean
previews). Without that symlink a worktree may fail the checkout identity check against
`~/.config/nvim`. See [visual.md](visual.md) for the separate `--clean` preview review.
