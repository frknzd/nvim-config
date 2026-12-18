# rdbg manual gate (nvim-s3r.17)

**Status: OPEN. No interactive terminal was available to the author, so every item in the
"Manual checklist" is UNOBSERVED.** Do not treat the automated results as sign-off.

## Automated (observed, 2026-12-18, nvim v0.13.0, macOS, `TERM=xterm-kitty`, tmux 3.8a installed, run from a git worktree)

| Command | Result |
| --- | --- |
| `sh tests/run.sh` | exit 0; config, groove, linestrip, diagbox, clojure-completion, structural-editing, neon and 18 `tests/rdbg/*` ok |
| `sh tests/rdbg-live/run.sh --configured` (plain) | exit 1: `configured` FAIL, `rdbg not from checkout: ~/.config/nvim/lua/rdbg/init.lua`. Expected in a worktree: the configured nvim loads the live config, not this checkout. All other checks ok |
| `d=$(mktemp -d); ln -s "$PWD" $d/nvim; XDG_CONFIG_HOME=$d sh tests/rdbg-live/run.sh --configured` | exit 0: offline, configured, live smoke/workspace/cpp/python/node/e2e, screens all ok. e2e: auto_show, watch, latency (render after last reply median 0.5 ms, step round trip median 11 ms), output, asm mnemonic, source<->asm sync, stack switch, expand, set_variable, instruction step/breakpoint, exit_snapshot |

Automated screen captures (isolated tmux server, `tests/rdbg-live/capture.sh`; fixture.rs, not `mix()`) were *read as text*
only: 200x50 showed Source | Assembly | Stack on top, Locals and Output below; 80x24 showed Source above a
tabbed dock (Locals Watch Registers Stack Threads Breakpoints Output REPL) with footer
`<F5> continue · <F10> Step over · ...`. Groove colours, readability and real-terminal behaviour were NOT judged.
Observation: at 200x50 Output got a narrow column (~50 cols) while Locals was wide; confirm proportions by eye.

Not covered by any automation: key delivery from a real terminal, mouse, tmux navigation, original-layout restoration by eye.

## Manual checklist (all UNOBSERVED; record terminal, `$TERM`, tmux version, result per line)

Environment to record: terminal emulator + version, `$TERM`, inside tmux? (`tmux -V`, `extended-keys`), macOS fn-key setting, nvim version.

Setup: `cd ~/Workspace/dbg-playground && nvim src/main.rs` (do not edit that repo). Before launching, note the tab list and
window layout (`:tabs`, `:ls`) to compare at the end.

### Walkthrough of `mix()` (wide, then compact)

1. [ ] Put the cursor on `let m = mix(4, 5);` in `main`; `<F9>`: breakpoint sign appears. Also `<F9>` inside `mix` (line `let s = a + b;`).
2. [ ] `<F5>` (or `<leader>dc`) and pick the debug target. Workspace opens once in a new tab; Source focused at the stop; winbar shows phase/reason, function, file:line.
3. [ ] Wide (>=160x38): Source | Assembly | Stack on top, inspector under Source+Assembly, Output under Stack.
4. [ ] `<F11>` into `mix`: Locals show `a=4 b=5`; step with `<F10>`: `s=9`, `p=27` are marked `*` as they change; branch `p > 20` taken -> returns `27 - 4 = 23` (matches test `mix_branches`).
5. [ ] Assembly: rows coloured per source line, `L<line>` labels, function header, `->` at PC. Move cursor in Source: Assembly highlights the matching rows; move in Assembly: Source line highlights.
6. [ ] Focus Assembly; `<F10>`/`<F11>` step by instruction (winbar `[instruction]` badge); focus Source; they step by line.
7. [ ] `<leader>dm`: palette lists actions with keys; try Zoom, Move view (e.g. Watch to Call Stack pane), Reset layout; Esc/`q` cancel restores focus.
8. [ ] Watch: `i`, add `a + b`; value updates on step. Add `s * 3`. Select the root row, `d`: removed. Check `~/.local/state/nvim/rdbg/<sha256>.json` updated, persists across a new session.
9. [ ] Call Stack: `<CR>` on caller frame inspects it (marker `^`), execution unchanged; `<leader>d.` returns to PC; `<leader>dj/dk` move frames.
10. [ ] `<F6>` pauses a running program (e.g. while continuing in a long loop); `<F5>` resumes.
11. [ ] `<S-F11>` steps out to `main`; `<C-F10>` on a later line runs to cursor.
12. [ ] Resize to 80x24 (or `tmux resize`): compact layout, Source above a tabbed dock; every view reachable via `<Tab>`/palette, footer fits one line, no clipped tab row. Step focus stays in Source/dock as before. Enlarge again: layout returns to wide, native resizes kept.
13. [ ] Very short (<16 lines): Source only; palette still works.

### Newer features (all UNOBSERVED; see README "Debugger workspace")

14. [ ] Assembly paging: paused in Assembly, `[a` / `]a` load earlier/later instructions; the PC marker, browsed row and selected frame stay put; no effect while running.
15. [ ] Exception details: stop on a panic/exception (e.g. node `throw`, or a Rust panic with exception breakpoints); Source winbar shows `paused: <reason> type: message (details)`; narrow the window and it degrades to message, then reason only; `<F5>`/new stop clears it.
16. [ ] Breakpoint editor: `e` on a Breakpoints row sets a condition (`a > 4`), hit count and log message; each takes effect (stops only when true / Nth hit / logs without stopping); empty input clears a field; Esc changes nothing; a disabled breakpoint stays disabled. From Source, `<leader>dm` -> edit breakpoint on the cursor line works. Unsupported fields are not offered; refused during run-to-cursor.
17. [ ] Data breakpoints: `B` on a Locals and a Watch value row offers only the adapter's access types; picking one lists it in Breakpoints and stops on write. After the program exits/restarts it is gone. Adapters without support show a disabled reason.
18. [ ] Memory inspector: `m` on a Locals/Watch/Registers row (pointer, e.g. `&buf`) opens Memory showing 128 bytes, base address, relative hex offsets, `??` for unreadable; `[m` / `]m` page back/forward; after a step the stale page is not reused.
19. [ ] js-debug enrichment: in a TypeScript/pwa-node project, set a breakpoint in a `.ts` file *before* launch, `<F5>`; it binds (not grey/pending) and hits. A config with its own `outFiles`/`__workspaceFolder` is left unchanged.
20. [ ] `<F6>` pause: also check it is a no-op/disabled reason when nothing is running and the palette lists it.

### Keys (record pass/fail and what the terminal sent)

- [ ] `<F5> <F6> <F9> <F10> <F11>` plain.
- [ ] Modified: `<S-F5>`, `<S-F11>`, `<C-F10>`; if dead, confirm `<F17>/<F23>/<F34>` and the `<leader>dt/do/dC` fallbacks work. macOS F11 / fn behaviour.
- [ ] `<C-h/j/k/l>` from Source, Output/REPL (normal and insert) and the program terminal (terminal mode), under tmux with vim-tmux-navigator.
- [ ] `q` in each tool window hides without killing the program (`<leader>du` restores, same layout); `q` in Source is unmapped.
- [ ] `<Tab>/<S-Tab>` cycle views inside a pane; `g?` shows keys.
- [ ] Mouse: click tab labels, disclosure triangles, stack frames; double-click; drag a split border (native, not swallowed).
- [ ] Keyboard-only route from Source to a tool window and back (`<leader>dm`, `<C-l>`/`<C-j>`, `<Tab>`, `<C-h>`/`<C-k>`).

### Appearance and restoration

- [ ] Groove readability: PC/selected rows, changed `*`, muted types, assembly row colours at 200x50, 120x35, 80x24; focus colour only on the active pane.
- [ ] Terminal passthrough: type into the program in Output (`i`), program output appears; Esc/`<C-\><C-n>` still works.
- [ ] Exit: let the program finish: workspace stays with final snapshot and exit status; `q` dismisses; it does not reopen.
- [ ] Dismiss: original tab(s), windows, maps, buffers and unsaved edits intact; normal editing, `:w`, `<leader>` maps work; compare with the pre-launch `:tabs`/`:ls`.
- [ ] Source-less frame (step into std, e.g. via the stack bottom): `[no source]` in Call Stack, Assembly usable, Source untouched.

### Outstanding

Everything above. When done, replace `[ ]` with `[x]` plus environment and date, and record the outcome in `bd note nvim-s3r.17` / `nvim-s3r.19`.

