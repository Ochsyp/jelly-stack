#!/bin/bash
# Test 7: saving, cut, stopped or broken before every single file call.
: "${WORK:?a folder for the made-up films and the results}"; mkdir -p "$WORK/n7"; cd "$(dirname "$0")" || exit 1; rm -f "$WORK"/n7/*.log
export NOLINK=$1 # any word: a drive that knows no links
node single.cjs; for i in 0 1 2 3 4 5; do node kills.cjs $i > "$WORK/n7/k$i.log" 2>&1 & done
node inter.cjs; node errs.cjs; wait; cat "$WORK"/n7/k*.log
