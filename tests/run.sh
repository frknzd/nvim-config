#!/bin/sh
# Run every headless regression test: tests/run.sh
cd "$(dirname "$0")/.." || exit 1
status=0
run() {
  name=$1
  shift
  if out=$("$@" 2>&1); then
    printf 'ok    %s\n' "$name"
  else
    printf 'FAIL  %s\n%s\n' "$name" "$out"
    status=1
  fi
}
for t in config cpp groove linestrip diagbox termcursors; do
  run "$t" nvim --headless "+luafile tests/$t.lua" '+qa!'
done
run clojure-completion nvim --headless --clean -l tests/clojure-completion.lua
run clojure-definition nvim --headless --clean -l tests/clojure-definition.lua
run structural-editing nvim --headless --clean -l tests/structural-editing.lua
run neon nvim --headless --clean -l tests/neon.lua
run review nvim --headless --clean -l tests/review.lua
# Async (native multicursor cascades run from the main loop): the test quits by itself.
run mcursor nvim --headless "+luafile tests/mcursor.lua"
for t in tests/rdbg/*.lua; do
  [ -f "$t" ] || continue
  [ "$t" = tests/rdbg/helpers.lua ] && continue
  run "${t%.lua}" nvim --headless --clean -l "$t"
done
exit $status
