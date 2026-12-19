#!/bin/bash

# -------------------------------------------------------
# check-local skip harness
#
# Loads scripts/check-local-lib.sh and checks how check-local.sh records the tools it could not
# find: each one once, in the order first met, and PyYAML only when promtool is there. Runs
# against stub tools on a PATH of its own. Needs no root, no Docker and no network, so
# check-local.sh runs it. Exits 1 on a failed check.
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/scripts/check-local-lib.sh"
BASH_BIN="$(command -v bash)"

SCRATCH="$(mktemp -d)"
# Three stub folders, each without subfolders, so cleanup needs no recursive delete.
NONE="$SCRATCH/none" NOYAML="$SCRATCH/noyaml" ALL="$SCRATCH/all"
cleanup() {
  local d
  for d in "$NONE" "$NOYAML" "$ALL" "$SCRATCH/tmp"; do
    rm -f -- "${d:?}"/*
    rmdir -- "$d" 2>/dev/null
  done
  rmdir -- "$SCRATCH"
}
trap cleanup EXIT
mkdir "$NONE" "$NOYAML" "$ALL" "$SCRATCH/tmp"

# bash in every folder, because check runs some commands through it.
for d in "$NONE" "$NOYAML" "$ALL"; do ln -s "$BASH_BIN" "$d/bash"; done
printf '#!/bin/sh\nexit 0\n' > "$NOYAML/promtool"
printf '#!/bin/sh\nexit 1\n' > "$NOYAML/python3"
printf '#!/bin/sh\nexit 0\n' > "$ALL/promtool"
printf '#!/bin/sh\nexit 0\n' > "$ALL/python3"
chmod +x "$NOYAML/promtool" "$NOYAML/python3" "$ALL/promtool" "$ALL/python3"

FAILURES=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }

expect() {
  local name="$1" got="$2" want="$3"
  if [[ "$got" == "$want" ]]; then
    pass "$name"
  else
    fail "$name"
    printf '      want: %s\n      got:  %s\n' "$want" "$got"
  fi
}

# Run the given commands with the library loaded and only the stub folder on PATH, then print
# the skip list, the failure count and the PASS lines, separated by |.
run() {
  local path="$1" cmds="$2"
  (
    # shellcheck source=scripts/check-local-lib.sh
    . "$LIB" || exit 1
    FAILURES=0 SKIPPED=() REQUIRE_TOOLS="" TMPDIR_LOCAL="$SCRATCH/tmp"
    PATH="$path"
    # Into a file, not $(...): a subshell would lose what the commands add to SKIPPED.
    eval "$cmds" > "$SCRATCH/tmp/out"
    out="$(< "$SCRATCH/tmp/out")"
    printf '%s|%s|%s' "${SKIPPED[*]}" "$FAILURES" "${out//$'\n'/;}"
  )
}

if [[ -r "$LIB" ]]; then pass "scripts/check-local-lib.sh is there"; else fail "scripts/check-local-lib.sh is there"; fi

expect "the same tool twice is named once" \
  "$(run "$NONE" 'optional loki "a" loki; optional loki "b" loki')" "loki|0|"
expect "the order of first appearance is kept" \
  "$(run "$NONE" 'note_skip b; note_skip a; note_skip b; note_skip c; note_skip a')" "b a c|0|"
expect "a required tool fails instead of being named" \
  "$(run "$NONE" 'REQUIRE_TOOLS="loki"; optional loki "a" loki')" "|1|FAIL  a: loki is required but not on PATH"
expect "promtool missing names only promtool" \
  "$(run "$NONE" 'optional promtool "config" promtool; promql_rules')" "promtool|0|"
expect "promql_rules alone names promtool" \
  "$(run "$NONE" 'promql_rules')" "promtool|0|"
expect "promtool present without PyYAML names PyYAML" \
  "$(run "$NOYAML" 'promql_rules')" "PyYAML|0|"
expect "promtool and PyYAML present run the check" \
  "$(run "$ALL" 'promql_rules')" "|0|PASS  promtool check rules (Grafana PromQL)"

# check-local.sh itself records through the helpers, so its line cannot name a tool twice again.
expect "check-local.sh never adds to SKIPPED by hand" \
  "$(grep -c 'SKIPPED+=' "$ROOT/scripts/check-local.sh")" 0
expect "check-local.sh runs promql_rules" \
  "$(grep -cx 'promql_rules' "$ROOT/scripts/check-local.sh")" 1

echo
if (( FAILURES )); then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All check-local skip checks passed."
