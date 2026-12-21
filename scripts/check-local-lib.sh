#!/bin/bash

# -------------------------------------------------------
# Local checks: helpers
#
# Sourced by check-local.sh. The functions use its FAILURES, SKIPPED, REQUIRE_TOOLS and
# TMPDIR_LOCAL, and run from the repo root.
# -------------------------------------------------------

# Run one named check, printing PASS, or FAIL followed by the command's output.
check() {
  local name="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then
    echo "PASS  $name"
  else
    echo "FAIL  $name"
    printf '%s\n' "$out" | sed 's/^/      /'
    FAILURES=$(( FAILURES + 1 ))
  fi
}

# Run a check only when its tool is on PATH. A missing tool is skipped, or fails
# the run when REQUIRE_TOOLS names it.
optional() {
  local tool="$1"; shift
  if command -v "$tool" >/dev/null 2>&1; then
    check "$@"
  elif [[ " $REQUIRE_TOOLS " == *" $tool "* ]]; then
    echo "FAIL  $1: $tool is required but not on PATH"
    FAILURES=$(( FAILURES + 1 ))
  else
    note_skip "$tool"
  fi
}

# Add a missing tool to SKIPPED, once however many checks need it.
note_skip() {
  local have
  for have in "${SKIPPED[@]}"; do
    [[ "$have" == "$1" ]] && return
  done
  SKIPPED+=("$1")
}

# Print the first Python on PATH that can import yaml, or nothing.
python_with_yaml() {
  local py
  for py in python3 python; do
    if command -v "$py" >/dev/null 2>&1 && "$py" -c 'import yaml' >/dev/null 2>&1; then
      echo "$py"
      return
    fi
  done
}

# promtool on the PromQL inside Grafana's alert rules, which a Python with PyYAML extracts first.
# A missing promtool is named alone; PyYAML only when promtool is there.
promql_rules() {
  local py
  if ! command -v promtool >/dev/null 2>&1; then
    note_skip promtool
    return
  fi
  py="$(python_with_yaml)"
  if [[ -z "$py" ]]; then
    note_skip PyYAML
    return
  fi
  check "promtool check rules (Grafana PromQL)" bash -c \
    '"$1" scripts/ci/extract-queries.py grafana/provisioning/alerting/rules.yaml prometheus > "$2" && promtool check rules "$2"' \
    _ "$py" "$TMPDIR_LOCAL/promql-rules.yml"
}

# The host scripts' harnesses inside ci/test's pinned debian:12 image, as root, with mawk, the awk
# the Pi runs; on this machine they ran with its own awk. podman is taken before Docker, and the
# image is pulled once. A missing tool or image, or apt failing inside the container (75, as
# offline), is named, never passed. Under GitHub Actions nothing runs: ci/test runs the same step
# there. In a git worktree .git is a file that names a folder in the main clone, so that clone's
# git folder is mounted too, read-only and at the same path.
mawk_harnesses() {
  local runtime line image="" out rc=0 label="host script harnesses on Debian 12, with mawk"
  local -a opts=()
  local git_dir
  [[ "${GITHUB_ACTIONS:-}" == true ]] && return
  if command -v podman >/dev/null 2>&1; then
    # SELinux would refuse the bind mount; disabling the label for this one container leaves
    # the tree's own labels alone, where :z would rewrite them.
    runtime=podman opts=(--security-opt label=disable)
  elif command -v docker >/dev/null 2>&1; then
    runtime=docker
  else
    note_skip "podman or Docker"
    return
  fi
  while IFS= read -r line; do
    if [[ "$line" =~ debian:12@sha256:[0-9a-f]{64} ]]; then
      image="docker.io/library/${BASH_REMATCH[0]}"
      break
    fi
  done < ci/test
  if [[ -z "$image" ]]; then
    echo "FAIL  $label: ci/test pins no debian:12 image"
    FAILURES=$(( FAILURES + 1 ))
    return
  fi
  if ! "$runtime" image inspect "$image" >/dev/null 2>&1 &&
     ! "$runtime" pull -q "$image" >/dev/null 2>&1; then
    note_skip "the debian:12 image"
    return
  fi
  if [[ -f .git ]]; then
    if ! git_dir="$(git rev-parse --path-format=absolute --git-common-dir)"; then
      echo "FAIL  $label: git cannot find the git folder that .git names"
      FAILURES=$(( FAILURES + 1 ))
      return
    fi
    opts+=(-v "$git_dir:$git_dir:ro")
  fi
  out="$("$runtime" run --rm "${opts[@]}" -v "$PWD:/repo:ro" -w /repo "$image" \
    bash scripts/ci/debian-harnesses.sh 2>&1)" || rc=$?
  if (( rc == 0 )); then
    echo "PASS  $label"
  elif (( rc == 75 )); then
    note_skip "network for apt in the debian:12 image"
  else
    echo "FAIL  $label"
    printf '%s\n' "$out" | sed 's/^/      /'
    FAILURES=$(( FAILURES + 1 ))
  fi
}
