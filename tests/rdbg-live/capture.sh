#!/bin/sh
# Capture real interactive Neovim + Groove screens in an isolated tmux server.
#
# Usage:
#   sh tests/rdbg-live/capture.sh <preview.lua> <out_dir>
#   sh tests/rdbg-live/capture.sh --ui <out_dir>  # configured, key-driven suite
#
# Environment overrides:
#   RDBG_CAPTURE_SIZES    Space-separated WxH list (default: "200x50 120x35 80x24")
#   RDBG_CAPTURE_TIMEOUT  Per-size readiness timeout in seconds (default: 10)
#
# Readiness contract for preview scripts:
#   The harness runs `nvim --clean` with checkout runtimepath prepended,
#   `termguicolors` enabled, `colorscheme groove` loaded, and these env vars:
#     RDBG_CAPTURE_ROOT   Absolute checkout root
#     RDBG_CAPTURE_READY  File path to create once the UI is rendered
#     RDBG_CAPTURE_SIZE   Current "<cols>x<rows>" target
#     RDBG_CAPTURE_COLS   Current column count
#     RDBG_CAPTURE_ROWS   Current row count
#   Once rendered, the preview script must call `vim.cmd("redraw!")` and
#   atomically create `RDBG_CAPTURE_READY` (write temp file + `os.rename`).
#   Outputs written to <out_dir>: <cols>x<rows>.txt (plain) and <cols>x<rows>.ansi.
#   A preview that owns live processes writes "exit" into the ready file; after the capture
#   the harness creates RDBG_CAPTURE_DONE and waits for nvim to exit on its own.

set -eu

unset TMUX TMUX_PANE

die() {
  printf 'capture.sh: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'Usage: sh tests/rdbg-live/capture.sh <preview.lua|--ui> <out_dir>\n' >&2
  exit 2
}

[ $# -eq 2 ] || usage

preview_arg=$1
out_arg=$2

command -v nvim >/dev/null 2>&1 || {
  printf 'capture.sh: nvim not found in PATH\n' >&2
  exit 127
}
command -v tmux >/dev/null 2>&1 || {
  printf 'capture.sh: tmux not found in PATH\n' >&2
  exit 127
}

root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
if [ "$preview_arg" != --ui ]; then
  [ -f "$preview_arg" ] && [ -r "$preview_arg" ] || {
    printf 'capture.sh: preview script not found or unreadable: %s\n' "$preview_arg" >&2
    exit 2
  }
  preview_dir=$(CDPATH= cd -- "$(dirname "$preview_arg")" && pwd)
  preview_path="$preview_dir/$(basename "$preview_arg")"
fi

mkdir -p "$out_arg"
out_dir=$(CDPATH= cd -- "$out_arg" && pwd)

sizes=${RDBG_CAPTURE_SIZES:-"200x50 120x35 80x24"}
timeout_sec=${RDBG_CAPTURE_TIMEOUT:-10}

case "$timeout_sec" in
  '' | *[!0-9]* | 0)
    die "RDBG_CAPTURE_TIMEOUT must be a positive integer (got: $timeout_sec)"
    ;;
esac

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/rdbg-capture.XXXXXX")
sock="$tmp_dir/tmux.sock"
tmux_conf="$tmp_dir/tmux.conf"
bootstrap="$tmp_dir/bootstrap.lua"

cleanup() {
  tmux -S "$sock" -f /dev/null kill-server >/dev/null 2>&1 || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

cat >"$tmux_conf" <<'EOF'
set -g status off
set -g remain-on-exit on
set -g escape-time 0
set -g default-terminal "tmux-256color"
set -as terminal-features ",*:RGB"
EOF

if [ "$preview_arg" = --ui ]; then
  python3 -EB "$root/tests/rdbg-ui/run.py" "$tmp_dir" "$out_dir"
  exit
fi

cat >"$bootstrap" <<'EOF'
vim.o.termguicolors = true
vim.o.swapfile = false
vim.o.shadafile = "NONE"

local root = assert(vim.env.RDBG_CAPTURE_ROOT, "RDBG_CAPTURE_ROOT not set")
vim.opt.runtimepath:prepend(root)
vim.cmd.colorscheme("groove")

local preview = assert(vim.env.RDBG_CAPTURE_PREVIEW, "RDBG_CAPTURE_PREVIEW not set")
local ok, err = xpcall(function()
  dofile(preview)
end, debug.traceback)

if not ok then
  local err_path = vim.env.RDBG_CAPTURE_ERROR
  if err_path and err_path ~= "" then
    local f = io.open(err_path, "w")
    if f then
      f:write(tostring(err), "\n")
      f:close()
    end
  end
  vim.cmd("cq!")
end
EOF

mkdir -p "$tmp_dir/state" "$tmp_dir/cache" "$tmp_dir/data" "$tmp_dir/config"

tmux_cmd() {
  tmux -S "$sock" -f "$tmux_conf" "$@"
}

capture_size() {
  size=$1
  case "$size" in
    *[!0-9x]* | '' | x* | *x | *x*x*)
      die "invalid size '$size' (expected <cols>x<rows>)"
      ;;
  esac
  cols=${size%x*}
  rows=${size#*x}
  if [ "$cols" -lt 20 ] || [ "$rows" -lt 5 ]; then
    die "size '$size' is too small (minimum 20x5)"
  fi

  session="cap_${cols}x${rows}"
  ready_file="$tmp_dir/ready-${size}"
  err_file="$tmp_dir/error-${size}"
  done_file="$tmp_dir/done-${size}"
  rm -f "$ready_file" "$err_file" "$done_file"

  tmux_cmd new-session -d -s "$session" -x "$cols" -y "$rows" -- \
    env \
      TERM=tmux-256color \
      COLORTERM=truecolor \
      XDG_STATE_HOME="$tmp_dir/state" \
      XDG_CACHE_HOME="$tmp_dir/cache" \
      XDG_DATA_HOME="$tmp_dir/data" \
      XDG_CONFIG_HOME="$tmp_dir/config" \
      RDBG_CAPTURE_ROOT="$root" \
      RDBG_CAPTURE_PREVIEW="$preview_path" \
      RDBG_CAPTURE_READY="$ready_file" \
      RDBG_CAPTURE_ERROR="$err_file" \
      RDBG_CAPTURE_DONE="$done_file" \
      RDBG_CAPTURE_SIZE="$size" \
      RDBG_CAPTURE_COLS="$cols" \
      RDBG_CAPTURE_ROWS="$rows" \
      RDBG_CAPTURE_BOOTSTRAP="$bootstrap" \
      nvim --clean -c 'lua dofile(vim.env.RDBG_CAPTURE_BOOTSTRAP)'

  actual=$(tmux_cmd display-message -p -t "$session" '#{pane_width}x#{pane_height}')
  if [ "$actual" != "$size" ]; then
    die "tmux pane size mismatch: expected $size, got $actual"
  fi

  max_ticks=$((timeout_sec * 20))
  ticks=0
  while :; do
    if [ -f "$err_file" ]; then
      printf 'capture.sh: preview script failed at %s:\n' "$size" >&2
      cat "$err_file" >&2
      exit 1
    fi
    if [ -f "$ready_file" ]; then
      break
    fi
    dead=$(tmux_cmd display-message -p -t "$session" '#{pane_dead}' 2>/dev/null || echo 1)
    if [ "$dead" = "1" ]; then
      if [ -f "$err_file" ]; then
        printf 'capture.sh: preview script failed at %s:\n' "$size" >&2
        cat "$err_file" >&2
      else
        status=$(tmux_cmd display-message -p -t "$session" '#{pane_dead_status}' 2>/dev/null || echo unknown)
        printf 'capture.sh: nvim exited before signaling readiness at %s (status=%s)\n' "$size" "$status" >&2
        tmux_cmd capture-pane -p -t "$session" -S 0 -E "$((rows - 1))" >&2 || true
      fi
      exit 1
    fi
    if [ "$ticks" -ge "$max_ticks" ]; then
      printf 'capture.sh: timed out after %ss waiting for readiness at %s\n' "$timeout_sec" "$size" >&2
      exit 124
    fi
    sleep 0.05
    ticks=$((ticks + 1))
  done

  # Wait briefly for tmux to finish draining the PTY frame after redraw!.
  last_row=$((rows - 1))
  prev="$tmp_dir/prev-${size}.txt"
  curr="$tmp_dir/curr-${size}.txt"
  tmux_cmd capture-pane -p -t "$session" -S 0 -E "$last_row" >"$prev"
  settle=0
  while [ "$settle" -lt 10 ]; do
    sleep 0.05
    tmux_cmd capture-pane -p -t "$session" -S 0 -E "$last_row" >"$curr"
    if cmp -s "$prev" "$curr"; then
      break
    fi
    mv "$curr" "$prev"
    settle=$((settle + 1))
  done

  tmux_cmd capture-pane -p -t "$session" -S 0 -E "$last_row" >"$out_dir/${size}.txt"
  tmux_cmd capture-pane -p -e -t "$session" -S 0 -E "$last_row" >"$out_dir/${size}.ansi"
  if grep -q '^exit' "$ready_file"; then
    : >"$done_file"
    ticks=0
    until [ "$(tmux_cmd display-message -p -t "$session" '#{pane_dead}' 2>/dev/null || echo 1)" = "1" ]; do
      if [ "$ticks" -ge "$max_ticks" ]; then
        printf 'capture.sh: preview did not exit after capture at %s\n' "$size" >&2
        exit 1
      fi
      sleep 0.05
      ticks=$((ticks + 1))
    done
    if [ -f "$err_file" ]; then
      printf 'capture.sh: preview cleanup failed at %s:\n' "$size" >&2
      cat "$err_file" >&2
      exit 1
    fi
  fi
  tmux_cmd kill-session -t "$session" >/dev/null 2>&1 || true
}

for size in $sizes; do
  capture_size "$size"
done
