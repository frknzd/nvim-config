#!/bin/sh
# Unattended pre-cutover review (.15 + .19): offline suite, every live adapter test, end-to-end
# latency, and real-terminal screenshots of a live CodeLLDB stop at 200x50, 120x35 and 80x24.
#
#   sh tests/rdbg-live/run.sh [--configured] [out_dir]
#
# Writes <out_dir>/summary.md, one log per check, latency.json and screens/<WxH>.{txt,ansi}
# (view a screen with: cat <out_dir>/screens/200x50.ansi). Exit status is nonzero on any failure.
# Screenshots are evidence for the human visual review, not an approval.
set -u
cd "$(dirname "$0")/../.." || exit 1
configured=no
if [ "${1:-}" = --configured ]; then
  configured=yes
  shift
fi
out=${1:-$(mktemp -d /tmp/rdbg-review.XXXXXX)}
[ -n "$out" ] && mkdir -p "$out/screens" || exit 1
out=$(cd "$out" && pwd) || exit 1

data=${XDG_DATA_HOME:-$HOME/.local/share}/nvim
RDBG_DAP=${RDBG_DAP:-$data/lazy/nvim-dap}
RDBG_CODELLDB=${RDBG_CODELLDB:-$data/mason/bin/codelldb}
export RDBG_DAP RDBG_CODELLDB
# Everything temporary (fixtures, capture servers) lives here, so leftovers are detectable.
work=$(mktemp -d /tmp/rdbg-run.XXXXXX) || exit 1
TMPDIR=$work
export TMPDIR
trap 'rm -rf "$work"' EXIT

status=0
summary="$out/summary.md"
printf '# rdbg pre-cutover review\n\n%s, nvim %s\n\n| check | result |\n|---|---|\n' \
  "$(date '+%Y-%m-%d %H:%M')" "$(nvim --version | head -1 | cut -d' ' -f2)" >"$summary"

check() {
  name=$1
  shift
  start=$(date +%s)
  if "$@" >"$out/$name.log" 2>&1; then
    result=ok
  else
    result="FAIL (see $name.log)"
    status=1
  fi
  printf '%-14s %s (%ss)\n' "$name" "$result" "$(($(date +%s) - start))"
  printf '| %s | %s |\n' "$name" "$result" >>"$summary"
}

check offline sh tests/run.sh
if [ "$configured" = yes ]; then
  check configured env XDG_STATE_HOME="$work/state" nvim --headless -i NONE \
    -c 'lua local ok,err=xpcall(dofile, debug.traceback, "tests/rdbg-live/configured.lua"); if not ok then print(err); vim.cmd("cquit 1") end' \
    -c 'qa!'
fi
for t in smoke workspace cpp python node memory; do
  check "live-$t" nvim --headless --clean -l "tests/rdbg-live/$t.lua"
done
RDBG_REPORT="$out/latency.json"
export RDBG_REPORT
check live-e2e nvim --headless --clean -l tests/rdbg-live/e2e.lua
RDBG_CAPTURE_TIMEOUT=${RDBG_CAPTURE_TIMEOUT:-90}
export RDBG_CAPTURE_TIMEOUT
check screens sh tests/rdbg-live/capture.sh tests/rdbg-live/preview.lua "$out/screens"

left=$(pgrep -f "$work" || true)
if [ -n "$left" ]; then
  printf 'leftovers      FAIL (pids %s)\n' "$left"
  printf '| leftovers | FAIL (pids %s) |\n' "$left" >>"$summary"
  status=1
fi

{
  printf '\n## End-to-end checks\n\n```\n'
  grep -E '^(ok  |FAIL|latency:)' "$out/live-e2e.log" || echo "(no results; see live-e2e.log)"
  printf '```\n\n## Adapter notes\n\n```\n'
  grep -hE '^(js|ts)( |:)|^Version|Scopes:|^main\.cpp|^fixture\.py' "$out"/live-node.log "$out"/live-python.log \
    "$out"/live-cpp.log 2>/dev/null | cut -c1-160
  printf '```\n\n## Screens\n\n'
  for f in "$out"/screens/*.txt; do
    [ -f "$f" ] && printf -- '- %s (colour: %s)\n' "$f" "${f%.txt}.ansi"
  done
  printf '\nVisual sign-off is still a human step (nvim-s3r.19).\n'
} >>"$summary"
printf '\nsummary: %s\n' "$summary"
exit $status
