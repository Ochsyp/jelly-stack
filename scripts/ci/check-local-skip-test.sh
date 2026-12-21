#!/bin/bash

# -------------------------------------------------------
# check-local skip harness
#
# Loads scripts/check-local-lib.sh and checks how check-local.sh records the tools it could not
# find: each one once, in the order first met, and PyYAML only when promtool is there. It also
# checks the step that runs the host scripts' harnesses in Debian 12 with mawk: which container
# tool it takes, that a missing tool or image is named and never passes, that a failing harness
# fails, and what it mounts from a plain clone and from a git worktree. Runs against stub tools on
# a PATH of its own. Needs no root, no Docker and no network, so check-local.sh runs it. Exits 1
# on a failed check.
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/scripts/check-local-lib.sh"
BASH_BIN="$(command -v bash)"

SCRATCH="$(mktemp -d)" && [[ "$SCRATCH" == /?*/?* && -d "$SCRATCH" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
NONE="$SCRATCH/none" NOYAML="$SCRATCH/noyaml" ALL="$SCRATCH/all"
PODMAN="$SCRATCH/podman" DOCKER="$SCRATCH/docker" BOTH="$SCRATCH/both"
trap 'rm -rf -- "$SCRATCH"' EXIT
mkdir "$NONE" "$NOYAML" "$ALL" "$PODMAN" "$DOCKER" "$BOTH" "$SCRATCH/tmp"

# bash in every folder, because check runs some commands through it.
for d in "$NONE" "$NOYAML" "$ALL" "$PODMAN" "$DOCKER" "$BOTH"; do ln -s "$BASH_BIN" "$d/bash"; done
printf '#!/bin/sh\nexit 0\n' > "$NOYAML/promtool"
printf '#!/bin/sh\nexit 1\n' > "$NOYAML/python3"
printf '#!/bin/sh\nexit 0\n' > "$ALL/promtool"
printf '#!/bin/sh\nexit 0\n' > "$ALL/python3"
chmod +x "$NOYAML/promtool" "$NOYAML/python3" "$ALL/promtool" "$ALL/python3"

# A container tool stub: it logs its name and arguments to $STUB_CALLS and exits with
# STUB_INSPECT, STUB_PULL or STUB_RUN for `image inspect`, `pull` and `run`.
cat > "$SCRATCH/tmp/container-stub" <<'EOF'
#!/bin/sh
echo "${0##*/} $*" >> "$STUB_CALLS"
case "$1" in
  image) exit "${STUB_INSPECT:-0}" ;;
  pull) exit "${STUB_PULL:-0}" ;;
  run) exit "${STUB_RUN:-0}" ;;
esac
exit 2
EOF
# check prints a failure's output through sed.
ln -s "$(command -v sed)" "$PODMAN/sed"
ln -s "$(command -v git)" "$PODMAN/git"
for tool in "$PODMAN/podman" "$DOCKER/docker" "$BOTH/podman" "$BOTH/docker"; do
  cp "$SCRATCH/tmp/container-stub" "$tool" && chmod +x "$tool"
done
rm -f "$SCRATCH/tmp/container-stub"
export STUB_CALLS="$SCRATCH/tmp/calls"
# The image ci/test pins for its Debian 12 step, as the step must name it.
PIN="docker.io/library/$(grep -oE 'debian:12@sha256:[0-9a-f]{64}' "$ROOT/ci/test" | sort -u)"
cd "$ROOT" || exit 1

# Two made-up trees with ci/test, so the cases do not depend on what this one is: a clone, where
# .git is a folder, and a worktree of it, where .git is a file naming a folder in the clone.
CLONE="$(cd "$SCRATCH" && pwd -P)/clone"
WORKTREE="$(cd "$SCRATCH" && pwd -P)/worktree"
# Inside a git hook these name the real repository, which the made-up commit must never reach.
mapfile -t HOOK_VARS < <(git rev-parse --local-env-vars)
unset "${HOOK_VARS[@]}"
made_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$CLONE" \
    -c user.name=test -c user.email=test@example.org "$@" > /dev/null 2>&1
}
mkdir "$CLONE" && made_git init && made_git commit --allow-empty -m made-up &&
  made_git worktree add "$WORKTREE" && [[ -d "$CLONE/.git" && -f "$WORKTREE/.git" ]] ||
  { echo 'FAIL  setup: git made no clone with a worktree'; exit 1; }
mkdir "$CLONE/ci" "$WORKTREE/ci" && cp ci/test "$CLONE/ci/" && cp ci/test "$WORKTREE/ci/" || exit 1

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

# The host scripts' harnesses in Debian 12, with mawk. Each case starts with an empty call log.
# CI sets GITHUB_ACTIONS for the whole job, so each case clears it first. TREE is the tree the
# step runs from.
TREE="$CLONE"
mawk_case() {
  : > "$STUB_CALLS"
  run "$1" "cd '$TREE' || exit 1; unset GITHUB_ACTIONS; $2"
}
calls() { tr '\n' ';' < "$STUB_CALLS"; }
LABEL="host script harnesses on Debian 12, with mawk"
expect "no podman and no Docker: named, not passed" \
  "$(mawk_case "$NONE" 'mawk_harnesses')" "podman or Docker|0|"
expect "under GitHub Actions, where ci/test runs them: nothing runs" \
  "$(mawk_case "$BOTH" 'GITHUB_ACTIONS=true mawk_harnesses')$(calls)" "|0|"
expect "the image present: the harnesses run in podman, and they pass" \
  "$(mawk_case "$PODMAN" 'mawk_harnesses')" "|0|PASS  $LABEL"
expect "podman runs ci/test's pinned image, read-only, without relabelling the tree" \
  "$(calls)" "podman image inspect $PIN;podman run --rm --security-opt label=disable -v $CLONE:/repo:ro -w /repo $PIN bash scripts/ci/debian-harnesses.sh;"
expect "both installed: podman is taken" \
  "$(mawk_case "$BOTH" 'mawk_harnesses' >/dev/null; calls)" \
  "podman image inspect $PIN;podman run --rm --security-opt label=disable -v $CLONE:/repo:ro -w /repo $PIN bash scripts/ci/debian-harnesses.sh;"
expect "Docker alone is taken" \
  "$(mawk_case "$DOCKER" 'mawk_harnesses' >/dev/null; calls)" \
  "docker image inspect $PIN;docker run --rm -v $CLONE:/repo:ro -w /repo $PIN bash scripts/ci/debian-harnesses.sh;"
expect "the image missing: it is pulled once, then the harnesses run" \
  "$(mawk_case "$PODMAN" 'STUB_INSPECT=1 mawk_harnesses')$(calls)" \
  "|0|PASS  $LABEL""podman image inspect $PIN;podman pull -q $PIN;podman run --rm --security-opt label=disable -v $CLONE:/repo:ro -w /repo $PIN bash scripts/ci/debian-harnesses.sh;"
expect "the image missing and the pull failing: named, not passed, nothing runs" \
  "$(mawk_case "$PODMAN" 'STUB_INSPECT=1 STUB_PULL=1 mawk_harnesses')$(calls)" \
  "the debian:12 image|0|podman image inspect $PIN;podman pull -q $PIN;"
expect "a failing harness fails the run" \
  "$(mawk_case "$PODMAN" 'STUB_RUN=1 mawk_harnesses' | cut -d';' -f1)" "|1|FAIL  $LABEL"
expect "apt cannot install in the container (exit 75, no network): named, not failed" \
  "$(mawk_case "$PODMAN" 'STUB_RUN=75 mawk_harnesses')" "network for apt in the debian:12 image|0|"

# In a worktree git needs the clone's .git folder, at the path the .git file names.
TREE="$WORKTREE"
expect "from a git worktree: the clone's git folder is mounted too, read-only, at its own path" \
  "$(mawk_case "$PODMAN" 'mawk_harnesses')$(calls)" \
  "|0|PASS  $LABEL""podman image inspect $PIN;podman run --rm --security-opt label=disable -v $CLONE/.git:$CLONE/.git:ro -v $WORKTREE:/repo:ro -w /repo $PIN bash scripts/ci/debian-harnesses.sh;"

# A .git file that names no folder, as when the clone was moved: named as a failure, nothing runs.
TREE="$SCRATCH/tmp/broken"
mkdir -p "$TREE/ci" && cp ci/test "$TREE/ci/" && echo "gitdir: $SCRATCH/gone" > "$TREE/.git"
expect "from a worktree whose clone is gone: it fails and starts no container" \
  "$(mawk_case "$PODMAN" 'mawk_harnesses 2>/dev/null')$(calls)" \
  "|1|FAIL  $LABEL: git cannot find the git folder that .git names""podman image inspect $PIN;"

# check-local.sh itself records through the helpers, so its line cannot name a tool twice again.
expect "check-local.sh never adds to SKIPPED by hand" \
  "$(grep -c 'SKIPPED+=' "$ROOT/scripts/check-local.sh")" 0
expect "check-local.sh runs promql_rules" \
  "$(grep -cx 'promql_rules' "$ROOT/scripts/check-local.sh")" 1
expect "check-local.sh runs mawk_harnesses" \
  "$(grep -cx 'mawk_harnesses' "$ROOT/scripts/check-local.sh")" 1

echo
if (( FAILURES )); then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All check-local skip checks passed."
