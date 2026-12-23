#!/bin/bash

# -------------------------------------------------------
# Alloy after Promtail, on real Docker. For one pull request only: the next commit removes it.
#
# Sends the lines of alloy-lines.py through Promtail with its old config: Loki must hold what
# alloy-real.sh expects of Alloy. Then Alloy takes over on Promtail's positions: no line may arrive
# twice, and one written in between must arrive once.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/alloy-takeover.sh
# -------------------------------------------------------

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Everything of alloy-real.sh before Alloy starts: Loki, the made-up containers and the functions.
sed '/^start .first start.$/,$d' "$HERE/alloy-real.sh" > "$HERE/alloy-base.tmp.sh"
# shellcheck disable=SC1091 # Written by the line above.
source "$HERE/alloy-base.tmp.sh"
rm -f "$HERE/alloy-base.tmp.sh"
trap 'docker rm -f promtail > /dev/null 2>&1; cleanup' EXIT

# expect CASE LINE...: what Loki holds beside the expected entries must be exactly LINE...
# Promtail also ships the blank line of a host script, which Alloy drops on purpose.
expect() {
  local case="$1" got want
  shift
  got="$(NO_PROXY='*' lines check "$LOKI" | grep -v '^PASS\|^FAIL' | grep -vF "('unknown', '')")"
  want="$(printf '%s\n' "$@")"
  if [[ "$got" == "$want" ]]; then pass "$case"; else fail "$case"; printf 'got:\n%s\nwant:\n%s\n' "$got" "$want"; fi
}

docker run -d --name promtail --network alloy-ci_monitoring \
  -v "$HERE/promtail-old.yml:/etc/promtail/promtail-config.yml:ro" -v "$S/stack/promtail/positions:/positions" \
  -v "$S/host-logs:/host-logs:ro" -v /var/run/docker.sock:/var/run/docker.sock:ro \
  -v "$S/mnt/jellyfin-config:/app-logs/jellyfin:ro" -v "$S/stack/bazarr:/app-logs/bazarr:ro" \
  -v "$S/stack/qbittorrent:/app-logs/qbittorrent:ro" \
  grafana/promtail:3.6.11@sha256:a761cb834cfaeee29745440d4884d6748f0a08d8f68928db1d707018c1dcfbe9 \
  -config.file=/etc/promtail/promtail-config.yml > /dev/null || { fail 'Promtail starts'; finish; }
expect 'Promtail: Loki holds what alloy-real.sh expects of Alloy' ''
memory() { echo "      memory of $1: $(docker stats --no-stream --format '{{.MemUsage}}' "$1")"; }
memory promtail
docker stop -t 30 promtail > /dev/null || fail 'Promtail stops'
if grep -qF '/host-logs/update-release.log' "$S/stack/promtail/positions/positions.yaml"; then
  pass "Promtail saved its positions"
else
  fail "Promtail's positions: $(cat "$S/stack/promtail/positions/positions.yaml" 2>&1)"
fi

NEW='[WARN]  [2026-12-22 08:05:00] written between the two'
printf '%s\n' "$NEW" >> "$S/host-logs/cron-canary.log"
start 'after Promtail'
sleep 30
expect 'Alloy goes on where Promtail stopped, and sends nothing twice' "      not expected: ('warn', '$NEW')"
memory alloy
finish
