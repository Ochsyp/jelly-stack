#!/bin/bash

# -------------------------------------------------------
# Grafana provisioning smoke test
#
# Starts the Grafana version the Pi runs with grafana/provisioning mounted, beside a
# throwaway Loki for its alert state history, then fails if provisioning logged an error,
# loaded a different number of alert rules than rules.yaml defines, or lost a contact point
# or the mute timing. It also checks what the home dashboard's alert-path panels read: a
# send that fails raises the counter the failed-sends panel names, and the state history
# holds the line the daily-check panel looks for. The Logs dashboard holds the updater's two
# warning panels. Made-up lines of the media check reach its two alerts and the home page. CI only: needs Docker, ports 3000 and 3100 free, and a python3 that can
# import yaml.
# -------------------------------------------------------

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${GRAFANA_IMAGE:-grafana/grafana:13.4.0@sha256:0dcf4655bb133fe9f477dadc16c89b28d3da234b4598221ea693c391ac0d68b2}"
# The Loki that ci/test's other checks run.
LOKI_IMAGE="${LOKI_IMAGE:-grafana/loki:3.7.9@sha256:0db216b630ae1f348a1584c67f3cead8b4c1fc839169a39501db664744158e28}"
NAME="grafana-smoke"
LOKI="grafana-smoke-loki"
NET="grafana-smoke"
URL="http://127.0.0.1:3000"
LOKI_URL="http://127.0.0.1:3100"
# A throwaway admin login for a container that lives for this one CI step.
AUTH="admin:ci-smoke-only"
WEBHOOK="https://discord.invalid/api/webhooks/0/ci"
DASHBOARD="$ROOT/grafana/provisioning/dashboards/jelly-stack/jelly-stack-home.json"
HEARTBEAT_UID="jelly-stack-alerts-heartbeat"
# The rule this test adds through the API to force a send; never in rules.yaml.
FORCED_UID="ci-forced-send"

cleanup() {
  docker rm -f "$NAME" "$LOKI" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT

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

# Print the first query of the home dashboard panel titled $1.
panel_expr() {
  python3 -c 'import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
found = [p["targets"][0]["expr"] for p in d["panels"] if p.get("title") == sys.argv[2]]
if len(found) != 1:
    sys.exit(f"{len(found)} panels titled {sys.argv[2]!r}")
print(found[0])' "$DASHBOARD" "$1"
}

FAILED_EXPR="$(panel_expr 'Alert sends failed, 24 h')" || die "no failed-sends panel"
DAILY_EXPR="$(panel_expr 'Last daily check sent')" || die "no daily-check panel"
# The one counter the failed-sends panel reads; 3b's dead-man reads the same name.
FAILED_COUNTER="$(grep -oE 'grafana_alerting_[a-z_]+' <<< "$FAILED_EXPR" | sort -u)"
[[ -n "$FAILED_COUNTER" && "$FAILED_COUNTER" != *$'\n'* ]] \
  || die "the failed-sends panel must name exactly one grafana_alerting_ counter, not '$FAILED_COUNTER'"

docker network create "$NET" >/dev/null
docker run -d --name "$LOKI" --network "$NET" --network-alias loki \
  -p 127.0.0.1:3100:3100 "$LOKI_IMAGE" >/dev/null
for _ in $(seq 60); do
  curl -fsS "$LOKI_URL/ready" >/dev/null 2>&1 && break
  sleep 2
done
curl -fsS "$LOKI_URL/ready" >/dev/null 2>&1 || die "Loki did not become ready within 120s"

# The contact points read the webhook from this variable at provisioning time. The state
# history settings are docker-compose.yml's.
docker run -d --name "$NAME" --network "$NET" -p 127.0.0.1:3000:3000 \
  -e GF_SECURITY_ADMIN_PASSWORD="${AUTH#admin:}" \
  -e DISCORD_WEBHOOK_URL="$WEBHOOK" \
  -e GF_UNIFIED_ALERTING_STATE_HISTORY_ENABLED=true \
  -e GF_UNIFIED_ALERTING_STATE_HISTORY_BACKEND=loki \
  -e GF_UNIFIED_ALERTING_STATE_HISTORY_LOKI_REMOTE_URL=http://loki:3100 \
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

# The Logs dashboard as Grafana loaded it holds the updater's two warning panels, once each.
LOGS_PANELS="$(api /api/dashboards/uid/jelly-stack-logs | python3 -c 'import json, sys
panels = json.load(sys.stdin)["dashboard"]["panels"]
for title, kind in (("Updater warnings (7 d)", "stat"), ("Updater warnings", "logs")):
    found = [p["type"] for p in panels if p.get("title") == title]
    if found != [kind]:
        print(f"{title!r}: {found}, expected one {kind} panel")')" || die "Logs dashboard request failed"
[[ -z "$LOGS_PANELS" ]] || die "Logs dashboard:"$'\n'"$LOGS_PANELS"

MUTE_TIMINGS="$(api /api/v1/provisioning/mute-timings)" || die "mute-timings request failed"
[[ "$MUTE_TIMINGS" == *'"name":"nightly-maintenance"'* ]] || die "mute timing 'nightly-maintenance' missing"

# The export with decrypt=true shows the webhook as provisioned, which the plain list redacts.
# Both contact points must hold the variable's value. Only the daily check's sends no resolve
# message. Only critical alerts mention @here, and only while one fires, in the plain at sign
# U+0040 (bytes 40 68 65 72 65): the full-width U+FF20 looks alike and notifies nobody.
CONTACT_POINTS="$(api '/api/v1/provisioning/contact-points/export?decrypt=true&format=json')" \
  || die "contact-points export failed"
PROBLEMS="$(python3 -c 'import json, sys
webhook = sys.argv[1]
points = {p["name"]: p["receivers"] for p in json.loads(sys.stdin.read())["contactPoints"]}
problems = []
for name, resolve in (("discord", False), ("discord-heartbeat", True)):
    if len(points.get(name, [])) != 1:
        problems.append(f"contact point {name!r}: {len(points.get(name, []))} receivers, expected 1")
        continue
    receiver = points[name][0]
    if receiver["settings"].get("url") != webhook:
        problems.append(f"contact point {name!r} does not read DISCORD_WEBHOOK_URL")
    if bool(receiver.get("disableResolveMessage")) != resolve:
        problems.append(f"contact point {name!r}: disableResolveMessage is not {resolve}")
if not problems:
    message = points["discord"][0]["settings"].get("message", "").encode("utf-8")
    critical = (b"{{ if and (eq .CommonLabels.severity \"critical\") (gt (len .Alerts.Firing) 0) }}"
                b"\x40\x68\x65\x72\x65 {{ end }}")
    if not message.startswith(critical) or message.count(b"\x40\x68\x65\x72\x65") != 1:
        problems.append("the discord message does not start with @here (U+0040) for firing critical alerts only")
    if "\uff20".encode("utf-8") in message:
        problems.append("the discord message holds the full-width at sign U+FF20")
    if b"\x40" in points["discord-heartbeat"][0]["settings"].get("message", "").encode("utf-8"):
        problems.append("the daily check message mentions someone")
print("\n".join(problems))' "$WEBHOOK" <<< "$CONTACT_POINTS")" || die "contact-points export unreadable"
[[ -z "$PROBLEMS" ]] || die "$PROBLEMS"

# A test send from the contact point page calls the notifier directly and never counts in
# Grafana's metrics, so a rule that fires at once sends through the real path instead. Its
# send to discord.invalid fails, which must raise the counter the panel names.
FOLDER_UID="$(api /api/folders | python3 -c 'import json, sys
print(next(f["uid"] for f in json.load(sys.stdin) if f["title"] == "Jelly Stack"))')" \
  || die "folder 'Jelly Stack' not found"
python3 -c 'import json, sys
print(json.dumps({
    "uid": sys.argv[2], "title": "CI forced send", "orgID": 1,
    "folderUID": sys.argv[1], "ruleGroup": sys.argv[2], "condition": "A",
    "data": [{"refId": "A", "relativeTimeRange": {"from": 0, "to": 0}, "datasourceUid": "__expr__",
              "model": {"refId": "A", "type": "math", "expression": "1"}}],
    "noDataState": "OK", "execErrState": "KeepLast", "for": "0s",
    "labels": {"severity": "warning"}, "annotations": {"summary": "CI forced send"},
    "notification_settings": {"receiver": "discord"}}))' "$FOLDER_UID" "$FORCED_UID" |
  curl -fsS -u "$AUTH" -H 'Content-Type: application/json' -X POST --data @- \
    "$URL/api/v1/provisioning/alert-rules" >/dev/null \
  || die "the forced-send rule was refused"

# Print the counter's lines that hold 1 or more.
failed_lines() {
  local metrics
  metrics="$(curl -fsS "$URL/metrics")" || return 0
  awk -v name="$FAILED_COUNTER" 'index($0, name "{") == 1 && $NF + 0 >= 1' <<< "$metrics"
}

COUNTED=""
for _ in $(seq 60); do
  require_running
  COUNTED="$(failed_lines)"
  [[ -n "$COUNTED" ]] && break
  sleep 4
done
if [[ -z "$COUNTED" ]]; then
  echo "grafana_alerting_ lines with 'fail' in /metrics:"
  curl -fsS "$URL/metrics" | grep -E '^grafana_alerting_[a-z_]*fail' || true
  die "no failed send counted under $FAILED_COUNTER within 240s"
fi
echo "Failed send counted:"
echo "$COUNTED"

# The daily-check panel's query, aimed at the forced rule: its move to Alerting must be in
# Grafana's state history in Loki. $__auto is Grafana's step; Loki itself needs a duration.
QUERY="${DAILY_EXPR//$HEARTBEAT_UID/$FORCED_UID}"
QUERY="${QUERY//\$__auto/5m}"
[[ "$QUERY" != "$DAILY_EXPR" ]] || die "the daily-check panel does not name $HEARTBEAT_UID"
HISTORY=0
for _ in $(seq 30); do
  HISTORY="$(curl -fsS --get --data-urlencode "query=$QUERY" --data-urlencode since=15m \
    "$LOKI_URL/loki/api/v1/query_range" | python3 -c 'import json, sys
print(len(json.load(sys.stdin)["data"]["result"]))')" || HISTORY=0
  (( HISTORY > 0 )) && break
  sleep 2
done
(( HISTORY > 0 )) || die "the daily-check panel's query found no Alerting line in the state history: $QUERY"

# The media check's lines, made up, must reach the two rules and the home page's panels: what
# needs a hand as one alert with its newest count, the daily line word for word. The download
# guard's lines are one alert too, whatever the free space in them.
python3 -c 'import json, sys, time
now = time.time_ns()
def stream(script, *lines):
    return {"stream": {"job": "jelly-stack-cron", "script": script},
            "values": [[str(now - (len(lines) - i) * 10**9), "[INFO]  [2030-01-07 08:00:00] " + x] for i, x in enumerate(lines)]}
print(json.dumps({"streams": [
    stream("media-check", "State: hands=0 release=v1.2.3", "Needs a hand: Sonarr cannot import a download | count=1", "Source: Alpha | paused_hours=0",
           "Source: Beta two | paused_hours=30", "Needs a hand: Sonarr cannot import a download | count=2",
           "Daily: Missing: 22 episodes, 1 film. Tdarr: 3 done, 5 waiting.",
           "State: free_gb=250 hands=1 imports=2 missing_episodes=22 missing_films=1 new_episodes=3 new_films=0 "
           "sources=2 sources_paused=1 tdarr_done=3 tdarr_failed=1 tdarr_waiting=5 release=v1.2.4"),
    stream("media-search", "Run finished: made up."),
    stream("download-guard", "Paused 2 downloads.", "Downloads are paused: the system disk had less than 60 GB free | free_gb=59",
           "Downloads are paused: the system disk had less than 60 GB free | free_gb=61"),
    stream("image-backup", "Backup finished successfully"),
    stream("update-containers", "Jelly Stack update complete.")]}))' |
  curl -fsS -H 'Content-Type: application/json' --data @- "$LOKI_URL/loki/api/v1/push" >/dev/null \
  || die "Loki refused the media check's lines"

# Print "rule: summary" of each alert that fires for a rule of the media apps.
media_alerts() {
  api /api/prometheus/grafana/api/v1/rules | python3 -c 'import json, sys
for g in json.load(sys.stdin)["data"]["groups"]:
    for r in g["rules"]:
        if r["name"].startswith(("Something needs", "Media", "Downloads")):
            for a in r.get("alerts") or []:
                if a["state"].startswith("Alerting"):
                    print(r["name"] + ": " + a["annotations"]["summary"])' | LC_ALL=C sort
}
WANT="Downloads are paused: The downloads wait, because the system disk had less than 60 GB free. They go on by themselves from 100 GB on -- if that does not come, delete finished downloads in qBittorrent
Media: daily line: Missing: 22 episodes, 1 film. Tdarr: 3 done, 5 waiting.
Something needs a hand: Sonarr cannot import a download (count: 2)"
SEEN=""
for _ in $(seq 50); do
  require_running
  SEEN="$(media_alerts)" || SEEN=""
  [[ "$SEEN" == "$WANT" ]] && break
  sleep 3
done
[[ "$SEEN" == "$WANT" ]] || die "the media check's alerts are:"$'\n'"$SEEN"$'\n'"expected:"$'\n'"$WANT"

# Each Loki query of the home page's open rows, as "title: value label", with the made-up numbers.
PANELS="$(python3 -c 'import json, sys, urllib.parse, urllib.request
for p in json.load(open(sys.argv[1], encoding="utf-8"))["panels"]:
    for t in p.get("targets", []):
        if p["datasource"]["type"] != "loki" or "$" in t["expr"]:
            continue
        url = sys.argv[2] + "/loki/api/v1/query?" + urllib.parse.urlencode({"query": t["expr"]})
        found = json.load(urllib.request.urlopen(url))["data"]["result"]
        labels = [" ".join(v for k, v in r["metric"].items() if k in ("source", "release", "what")) for r in found]
        values = ["" if "release" in r["metric"] else r["value"][1] for r in found]
        print(p["title"] + ": " + ", ".join(" ".join(x).strip() for x in zip(values, labels)))' "$DASHBOARD" "$LOKI_URL")" \
  || die "a query of the home page failed"
[[ "$PANELS" == "Media apps: 2 Sonarr cannot import a download
Missing: 22
Missing: 1
New since yesterday: 3
New since yesterday: 0
Paused torrent sources: 30 Beta two
Tdarr: 5
Tdarr: 3
Tdarr: 1
Release: v1.2.4" ]] || die "the home page's panels show:"$'\n'"$PANELS"

# A failing query must send nothing from the daily check, also when it already fired. A rule with
# the daily check's own state settings and threshold fires on a Loki query; then Loki stops,
# the query fails, and the rule must leave firing: with execErrState OK Grafana reports it
# inactive, its health "ok", so Grafana's log proves the evaluation failed. KeepLast would keep it
# firing. Grafana clears a rule's state when the rule changes, so the failure comes from the
# data source, not from an edit. Loki stops last.
ERR_TITLE="CI error state"
python3 -c 'import json, sys, yaml
rules = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
beat = next(r for g in rules["groups"] for r in g["rules"] if r["uid"] == sys.argv[2])
print(json.dumps({
    "uid": "ci-error-state", "title": sys.argv[4], "orgID": 1,
    "folderUID": sys.argv[3], "ruleGroup": "ci-error-state", "condition": beat["condition"],
    "data": [{"refId": "A", "relativeTimeRange": {"from": 3600, "to": 0}, "datasourceUid": "loki",
              "model": {"refId": "A", "queryType": "instant",
                        "expr": "sum(count_over_time({from=\"state-history\"} [1h]))"}}]
            + [q for q in beat["data"] if q["refId"] != "A"],
    "noDataState": beat["noDataState"], "execErrState": beat["execErrState"], "for": "0s",
    "labels": {"severity": "info"}, "annotations": {"summary": sys.argv[4]},
    "notification_settings": {"receiver": beat["notification_settings"]["receiver"]}}))' \
  "$ROOT/grafana/provisioning/alerting/rules.yaml" "$HEARTBEAT_UID" "$FOLDER_UID" "$ERR_TITLE" |
  curl -fsS -u "$AUTH" -H 'Content-Type: application/json' -X POST --data @- \
    "$URL/api/v1/provisioning/alert-rules" >/dev/null \
  || die "the error-state rule was refused"

# Print "state health" of the rule titled $ERR_TITLE, as Grafana's rules API reports it.
err_rule_state() {
  api /api/prometheus/grafana/api/v1/rules | python3 -c 'import json, sys
for g in json.load(sys.stdin)["data"]["groups"]:
    for r in g["rules"]:
        if r.get("name") == sys.argv[1]:
            print(r.get("state"), r.get("health"))' "$ERR_TITLE"
}

STATE=""
for _ in $(seq 50); do
  STATE="$(err_rule_state)" || STATE=""
  [[ "$STATE" == firing* ]] && break
  sleep 3
done
[[ "$STATE" == firing* ]] || die "the error-state rule never fired on Loki's answer (state: $STATE)"
docker stop "$LOKI" >/dev/null
for _ in $(seq 50); do
  STATE="$(err_rule_state)" || STATE=""
  [[ "$STATE" == inactive* ]] && break
  sleep 3
done
[[ "$STATE" == inactive* ]] \
  || die "with the daily check's settings a failing query keeps the rule at '$STATE', not inactive"
# The log is captured first, for the SIGPIPE reason above.
GRAFANA_LOG="$(docker logs "$NAME" 2>&1)"
ERR_RULE_LOG="$(grep -F 'rule_uid=ci-error-state' <<< "$GRAFANA_LOG" || true)"
[[ "$ERR_RULE_LOG" == *'msg="Failed to evaluate rule"'* ]] \
  || die "the error-state rule left firing, but Grafana logged no failed evaluation of it"

# Only the provisioning loggers: rule evaluation fails here by design, since no Prometheus
# answers behind the provisioned data source in CI.
ERRORS="$(docker logs "$NAME" 2>&1 | grep -E 'logger=provisioning' | grep -E 'level=(error|crit)' || true)"
[[ -z "$ERRORS" ]] || die "provisioning logged errors:"$'\n'"$ERRORS"

echo "Grafana smoke test: $ACTUAL alert rules, dashboards, both contact points and the mute timing provisioned, no provisioning errors; a failed send counted under $FAILED_COUNTER; the state history holds the daily-check panel's line; the Logs dashboard holds both updater-warning panels; the media check's lines reach its alerts and the home page; with the daily check's settings a failed evaluation leaves firing."
