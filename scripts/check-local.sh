#!/bin/bash

# -------------------------------------------------------
# Local config checks
#
# Runs every config check that needs no CI runner: shell syntax, JSON, cross-file
# consistency, the firewall, updater, preflight, install, guards, container update, image pin,
# mount watchdog, alert path watchdog, image and dashboard download, media search, media check,
# subtitle check and check-local skip harnesses, plus the Tdarr flow's tests that need only Node,
# ShellCheck, yamllint, Compose, promtool, Loki and actionlint when they are on PATH. With podman
# or Docker, the host scripts' harnesses also run in ci/test's pinned Debian 12 image with mawk,
# the Pi's awk; under GitHub Actions ci/test runs them instead. CI's ci/lint runs it twice, in the
# runner's locale and under en_US.UTF-8; ci/test and ci/system run the checks this machine cannot
# run (nginx, Squid, Alloy, blackbox, LogQL, systemd, Grafana, and on real Docker the
# preflight, the mount watchdog and the container update, those three also under en_US.UTF-8,
# youtube-manager, cAdvisor and Alloy from their pinned images, Jellyfin's user, and Prowlarr with
# indexer-definitions/).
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

# The helpers live in check-local-lib.sh; scripts/ci/check-local-skip-test.sh tests them. Without
# them every check would fail uncounted and the run would pass.
# shellcheck source=scripts/check-local-lib.sh
. scripts/check-local-lib.sh || { echo "FAIL  scripts/check-local-lib.sh cannot be loaded"; exit 1; }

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
# update-firewall.sh against stub iptables and docker: no root, Docker or network.
check "firewall harness" bash scripts/ci/firewall-test.sh
# update-release.sh against a throwaway release repository and a stub ssh: no network, no root.
check "updater harness" bash scripts/ci/update-release-test.sh
# The updater's preflight against a stub Docker; preflight-real.sh runs it on real Docker in CI.
check "preflight harness" bash scripts/ci/preflight-test.sh
# The install, the health gate and the rollback against the same stubs.
check "install harness" bash scripts/ci/apply-test.sh
# The other jobs stand still while an install of a release is unfinished.
check "guards harness" bash scripts/ci/guards-test.sh
# The nightly container update against a stub Docker: which old pinned images it removes.
check "container update harness" bash scripts/ci/update-containers-test.sh
# The check of youtube-manager's pin against a made-up release, registry and signing key.
check "image pin harness" bash scripts/ci/check-image-pin-test.sh
# The mount watchdog against a stub Docker and made-up mount tables, and the unit that makes
# Docker wait for the data mounts.
check "mount watchdog harness" bash scripts/ci/mount-watchdog-test.sh
# The dead-man against stub Docker, curl and clock: when it posts to Discord, and never the webhook.
check "alert path watchdog harness" bash scripts/ci/alert-path-watchdog-test.sh
# How CI gets its images: the mirror, the tries, and the one line when an image cannot be had.
check "image download harness" bash scripts/ci/pull-images-test.sh
# The same for the community dashboards, which the host downloads too.
check "dashboard download harness" bash scripts/ci/fetch-dashboards-test.sh
# The media search against stand-ins for Prowlarr, Sonarr and Radarr that refuse as the real ones do.
check "media search harness" python3 scripts/ci/media-search-test.py
check "media check harness" python3 scripts/ci/media-check-test.py
# The picture check on a made-up library, with stand-ins for the same apps and their databases.
check "picture check harness" python3 scripts/ci/picture-check-test.py
# The download guard against a stand-in for qBittorrent, with made-up free space.
check "download guard harness" python3 scripts/ci/download-guard-test.py
# The subtitle check on a made-up library, with a stand-in for Docker that plays its sound.
check "subtitle check harness" python3 scripts/ci/subtitle-check-test.py
# The comparison of the apps with docs/apps/: on made-up apps with private values, none of which may
# show up. Then its list against the pages.
check "app settings harness" python3 scripts/ci/app-settings-test.py
check "app settings pages" python3 host/app-settings.py --pages
# The Tdarr flow: its settings, choices and plans, and whether blocks/ is what src/ makes.
optional node "Tdarr flow" node tdarr-flow/test/0-rules.cjs
# How this script records the tools it could not find.
check "check-local skip harness" bash scripts/ci/check-local-skip-test.sh
# The harnesses above once more in Debian 12, with mawk, the Pi's awk, in podman or Docker.
mawk_harnesses

optional shellcheck "ShellCheck" shellcheck -x -S warning "${SCRIPTS[@]}"
optional yamllint "yamllint" yamllint -f parsable "${YAMLS[@]}"
# The standard's workflows run on ubuntu-26.04, which actionlint 1.7.12 does not know yet; its own
# CI ignores that one message the same way.
optional actionlint "actionlint" actionlint -ignore 'label "ubuntu-26\.04" is unknown'

# .env.example stands in for the host's .env, so no live secret is ever read here.
optional docker-compose "compose config" docker-compose --env-file .env.example config -q
# The mask over image-backup's folder, checked on the model Compose builds, as in CI.
optional docker-compose "image-backup mask" bash -c 'set -o pipefail; docker-compose --env-file .env.example --profile "*" config --format json | python3 scripts/ci/check-image-mask.py'

optional promtool "promtool check config" promtool check config prometheus/prometheus.yml
promql_rules

optional loki "loki -verify-config" loki -config.file=loki/loki-config.yml -verify-config

echo
if (( ${#SKIPPED[@]} )); then
  echo "Skipped, not installed here: ${SKIPPED[*]}"
fi
echo "CI only: nginx -t, squid -k parse, alloy validate, blackbox --config.check, LogQL format_query, systemd-analyze verify, Grafana smoke test, preflight, mount watchdog and container update on real Docker (also under en_US.UTF-8), youtube-manager, cAdvisor and Alloy from their pinned images, Jellyfin's user, Prowlarr's definitions."
if (( FAILURES )); then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All local checks passed."
