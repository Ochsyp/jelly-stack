#!/bin/bash

# -------------------------------------------------------
# Local config checks
#
# Runs every config check that needs no container: shell syntax, JSON, cross-file
# consistency, the firewall, updater, preflight, install, guards, mount watchdog and bootstrap
# helper harnesses, plus ShellCheck, yamllint, Compose, promtool, Loki and actionlint when they
# are on PATH. CI runs it too, beside
# the checks this machine cannot run (nginx, Squid, Promtail, blackbox, LogQL, systemd, Grafana
# and the preflight and the mount watchdog on real Docker), and once more under en_US.UTF-8 in
# its locale job.
# Exits 1 on a failure.
# -------------------------------------------------------

# No -e: every check runs, and the summary counts the failures.
set -uo pipefail

# The repo root, whatever directory this is started from.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

# Space-separated tools whose absence fails the run instead of skipping their check;
# CI sets it so a runner without ShellCheck or yamllint cannot pass silently.
REQUIRE_TOOLS="${REQUIRE_TOOLS:-}"

FAILURES=0
SKIPPED=()
TMPDIR_LOCAL="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT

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
    SKIPPED+=("$tool")
  fi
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

# An empty file list would make every check below pass on nothing.
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "FAIL  git cannot list this tree"; exit 1; }

# Tracked and new files only, and never the runtime trees, which hold live
# databases and keys, even if their .gitignore rules are ever loosened.
RUNTIME=(':(exclude)downloads/' ':(exclude)jellyfin/' ':(exclude)tdarr/' ':(exclude)jackett/')
mapfile -t SCRIPTS < <(git ls-files --cached --others --exclude-standard -- '*.sh' "${RUNTIME[@]}")
mapfile -t JSONS < <(git ls-files --cached --others --exclude-standard -- '*.json' "${RUNTIME[@]}")
mapfile -t YAMLS < <(git ls-files --cached --others --exclude-standard -- '*.yml' '*.yaml' '*.yml.example' '.yamllint' "${RUNTIME[@]}")
if (( ${#SCRIPTS[@]} == 0 || ${#JSONS[@]} == 0 || ${#YAMLS[@]} == 0 )); then
  echo "FAIL  git ls-files found no scripts, JSON or YAML"
  exit 1
fi

check "bash -n" bash -c 'for f; do bash -n "$f" || exit 1; done' _ "${SCRIPTS[@]}"

if command -v node >/dev/null 2>&1; then
  check "JSON" node -e 'for (const f of process.argv.slice(1)) {
    try { JSON.parse(require("fs").readFileSync(f, "utf8")) } catch (e) { console.log(f + ": " + e.message); process.exitCode = 1 } }' "${JSONS[@]}"
else
  check "JSON" bash -c 'for f; do python3 -m json.tool "$f" >/dev/null || exit 1; done' _ "${JSONS[@]}"
fi

check "consistency" bash scripts/check-consistency.sh
# update-firewall.sh against stub iptables, ipset, docker and curl: no root, Docker or network.
check "firewall harness" bash scripts/ci/firewall-test.sh
# update-release.sh against a throwaway release repository and a stub ssh: no network, no root.
check "updater harness" bash scripts/ci/update-release-test.sh
# The updater's preflight against a stub Docker; preflight-real.sh runs it on real Docker in CI.
check "preflight harness" bash scripts/ci/preflight-test.sh
# The install, the health gate and the rollback against the same stubs.
check "install harness" bash scripts/ci/apply-test.sh
# The other jobs stand still while an install of a release is unfinished.
check "guards harness" bash scripts/ci/guards-test.sh
# The mount watchdog against a stub Docker and made-up mount tables, and the unit that makes
# Docker wait for the data mounts.
check "mount watchdog harness" bash scripts/ci/mount-watchdog-test.sh
# The bootstrap runbook's helpers on made-up files and against stubs.
check "bootstrap helpers harness" bash scripts/ci/bootstrap-helpers-test.sh
# Again under a locale that sorts unlike C (C.UTF-8 sorts as C does), so a check that needs C
# order fails here and not only on a machine with another locale.
# The list is read first: under pipefail, grep -q could end locale -a early and skip the check.
LOCALES="$(locale -a 2>/dev/null)"
if grep -qixE 'en_US\.utf-?8' <<< "$LOCALES"; then
  check "bootstrap helpers harness under en_US.UTF-8" env LC_ALL=en_US.UTF-8 bash scripts/ci/bootstrap-helpers-test.sh
else
  SKIPPED+=("locale en_US.UTF-8")
fi

optional shellcheck "ShellCheck" shellcheck -x -S warning "${SCRIPTS[@]}"
optional yamllint "yamllint" yamllint -f parsable "${YAMLS[@]}"
optional actionlint "actionlint" actionlint

# .env.example stands in for the host's .env, so no live secret is ever read here.
optional docker-compose "compose config" docker-compose --env-file .env.example config -q
# The mask over image-backup's folder, checked on the model Compose builds, as in CI.
optional docker-compose "image-backup mask" bash -c 'set -o pipefail; docker-compose --env-file .env.example --profile "*" config --format json | python3 scripts/ci/check-image-mask.py'

optional promtool "promtool check config" promtool check config prometheus/prometheus.yml
PY="$(python_with_yaml)"
if command -v promtool >/dev/null 2>&1 && [[ -n "$PY" ]]; then
  check "promtool check rules (Grafana PromQL)" bash -c \
    '"$1" scripts/ci/extract-queries.py grafana/provisioning/alerting/rules.yaml prometheus > "$2" && promtool check rules "$2"' \
    _ "$PY" "$TMPDIR_LOCAL/promql-rules.yml"
else
  SKIPPED+=("promtool+PyYAML")
fi

optional loki "loki -verify-config" loki -config.file=loki/loki-config.yml -verify-config

echo
if (( ${#SKIPPED[@]} )); then
  echo "Skipped, not installed here: ${SKIPPED[*]}"
fi
echo "CI only: nginx -t, squid -k parse, promtail -dry-run, blackbox --config.check, LogQL format_query, systemd-analyze verify, Grafana smoke test, preflight and mount watchdog on real Docker."
if (( FAILURES )); then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All local checks passed."
