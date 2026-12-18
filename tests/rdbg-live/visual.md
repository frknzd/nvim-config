# rdbg visual review (nvim-s3r.19)

Automated part, run together with the live checks:

```sh
sh tests/rdbg-live/run.sh /tmp/rdbg-review
cat /tmp/rdbg-review/screens/200x50.ansi   # also 120x35, 80x24
```

`tests/rdbg-live/preview.lua` launches the Rust fixture under real CodeLLDB inside an isolated tmux
server (`tests/rdbg-live/capture.sh`, Groove, `nvim --clean` plus this checkout). It stops at the
breakpoint, steps twice so values change, adds a watch, expands a struct and focuses Source. The
screens show fixture data only.

Look for, at each size:

- every view reachable (tabs or the palette in compact mode), no clipped tab rows;
- executing line and inspected frame distinguishable without colour (`->`, `^`);
- changed values marked (`*`), types muted, readable Groove contrast;
- one status line in the Source winbar and one contextual footer;
- source buffer real and unchanged; no stray windows.

For the real LazyVim config, terminal keys (including modified F-keys), SGR mouse events,
resize and ANSI assertions, run `sh tests/rdbg-live/capture.sh --ui /tmp/rdbg-ui-review`.
See [manual.md](manual.md) for observed results and remaining hardware/desktop checks.
