#!/bin/bash

# -------------------------------------------------------
# Grafana provisioning smoke test
#
# Starts the Grafana version the Pi runs with grafana/provisioning mounted, then
# fails if provisioning logged an error, loaded a different number of alert rules
# than rules.yaml defines, or lost the contact point or the mute timing. CI only:
# needs Docker, port 3000 free, and a python3 that can import yaml.
# -------------------------------------------------------

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${GRAFANA_IMAGE:-grafana/grafana:13.2.4}"
NAME="grafana-smoke"
URL="http://127.0.0.1:3000"
# A throwaway admin login for a container that lives for this one CI step.
AUTH="admin:ci-smoke-only"

trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT

# GET a provisioning API path as admin and print the JSON body; fails on HTTP errors.
api() {
  curl -fsS -u "$AUTH" "$URL$1"
}

# Print the container's log and fail with a message.
die() {
  docker logs "$NAME" 2>&1 | tail -n 60
  echo "FAIL: $*"
  exit 1
}

# Fail at once when the container has exited, rather than waiting out a timeout.
require_running() {
  [[ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" == true ]] \
    || die "Grafana exited during startup"
}

# The contact point reads the webhook from this variable at provisioning time.
docker run -d --name "$NAME" -p 127.0.0.1:3000:3000 \
  -e GF_SECURITY_ADMIN_PASSWORD="${AUTH#admin:}" \
  -e DISCORD_WEBHOOK_URL=https://discord.invalid/api/webhooks/0/ci \
  -v "$ROOT/grafana/provisioning:/etc/grafana/provisioning:ro" \
  "$IMAGE" >/dev/null

for _ in $(seq 90); do
  curl -fsS "$URL/api/health" >/dev/null 2>&1 && break
  require_running
  sleep 2
done
curl -fsS "$URL/api/health" >/dev/null 2>&1 || die "Grafana did not become healthy within 180s"

EXPECTED="$(python3 -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
print(sum(len(g["rules"]) for g in d["groups"]))' "$ROOT/grafana/provisioning/alerting/rules.yaml")"

# Alert provisioning finishes after the HTTP server is up, so the count is polled.
ACTUAL=0
for _ in $(seq 30); do
  require_running
  ACTUAL="$(api /api/v1/provisioning/alert-rules | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))')" \
    || ACTUAL="request failed"
  [[ "$ACTUAL" == "$EXPECTED" ]] && break
  sleep 2
done
[[ "$ACTUAL" == "$EXPECTED" ]] || die "Grafana provisioned $ACTUAL alert rules, rules.yaml defines $EXPECTED"

# True once Grafana has logged that dashboard provisioning, which runs after alerting, is done.
# The log is captured first: grep -q on a live pipe can SIGPIPE the writer under pipefail.
dashboards_done() {
  [[ "$(docker logs "$NAME" 2>&1)" == *'finished to provision dashboards'* ]]
}

for _ in $(seq 30); do
  dashboards_done && break
  sleep 2
done
dashboards_done || die "dashboard provisioning did not finish within 60s"

# Bodies captured first for the same SIGPIPE reason.
CONTACT_POINTS="$(api /api/v1/provisioning/contact-points)" || die "contact-points request failed"
[[ "$CONTACT_POINTS" == *'"name":"discord"'* ]] || die "contact point 'discord' missing"
MUTE_TIMINGS="$(api /api/v1/provisioning/mute-timings)" || die "mute-timings request failed"
[[ "$MUTE_TIMINGS" == *'"name":"nightly-maintenance"'* ]] || die "mute timing 'nightly-maintenance' missing"

# Only the provisioning loggers: rule evaluation fails here by design, since no Loki
# or Prometheus answers behind the provisioned datasources in CI.
ERRORS="$(docker logs "$NAME" 2>&1 | grep -E 'logger=provisioning' | grep -E 'level=(error|crit)' || true)"
[[ -z "$ERRORS" ]] || die "provisioning logged errors:"$'\n'"$ERRORS"

echo "Grafana smoke test: $ACTUAL alert rules, dashboards, contact point and mute timing provisioned, no provisioning errors."
