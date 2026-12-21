#!/bin/bash

# -------------------------------------------------------
# Alert path watchdog (the dead-man)
#
# Grafana sends every alert, Prometheus and Loki feed it, so when one of them stops answering no
# alert can say so. This script checks them from the host, from cron every 5 minutes, and posts
# straight to the Discord webhook in .env, not through Grafana or Squid:
#   - when Grafana, Prometheus or Loki has not answered for 20 minutes (Docker not answering
#     counts as all three), with @here, again every 6 hours while it lasts, and one all-clear
#     without a mention when all three answer again;
#   - when Grafana's count of alert sends that failed has risen since the last run, with @here.
# It also logs one [ERROR] a day, which pages through jelly-stack-cron-error, while .env is not
# root:root with mode 600 or 400; it never changes the mode itself.
# It only reads: it changes nothing in Docker, and runs on during an unfinished install of a
# release, which must still be heard while Grafana is down. Silent while all answer.
# scripts/ci/alert-path-watchdog-test.sh tests it.
#
#   sudo /srv/jelly-stack/host/alert-path-watchdog.sh              # what cron runs
#   sudo /srv/jelly-stack/host/alert-path-watchdog.sh --test-post  # one TEST line to Discord
#
# --test-post proves by hand that the host reaches Discord: one line without a mention, which
# says it is a test. It takes no lock, probes nothing and keeps no state.
# -------------------------------------------------------

# -E (errtrace) so the ERR trap is inherited by functions -- see update-containers.sh.
set -Eeuo pipefail
IFS=$'\n\t'

# Prepend the sbin directories cron's PATH omits -- see update-firewall.sh.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log file for the alert path watchdog
LOGFILE="/var/log/alert-path-watchdog.log"

# The stack's .env, for the webhook and the mode check. Parsed rather than sourced, as in
# update-firewall.sh: it holds tokens and passwords this script has no use for.
ENV_FILE="/srv/jelly-stack/.env"

# State that must outlive a reboot: the parts of the open alarm, the failed-send count last seen
# and the day of the last .env error. On /run a reboot would lose the all-clear.
STATEDIR="/var/lib/jelly-stack/alert-path-watchdog"

# State that must not: since when each part is down and when the alarm was last posted, in
# seconds of uptime. A boot starts both again, so a part still starting is not counted as down
# since before the boot, and a wall clock that jumps when NTP first syncs counts for nothing.
RUNDIR="/run/alert-path-watchdog"
UPTIME="/proc/uptime"

# Its own lock, not the update lock: the updates hold that for up to 30 minutes, and this script
# changes nothing they could trip over.
LOCKFILE="/run/alert-path-watchdog.lock"

# The parts are probed by address on this network: Docker's DNS answers only inside it, and the
# network is internal, so the host resolves no container names.
NETWORK="jelly-stack_monitoring"

# Name, container, port and the path that answers 200 when the part is ready.
PARTS=(
  "Grafana grafana 3000 /api/health"
  "Prometheus prometheus 9090 /-/ready"
  "Loki loki 3100 /ready"
)

# Grafana's count of alert sends that failed, the one the home dashboard reads. Grafana writes no
# series until the first failure; scripts/ci/grafana-smoke.sh pins the name.
FAILED_COUNTER="grafana_alerting_notifications_failed_total"

# Seconds. Down that long before a post: the 06:00 apt upgrade may restart Docker and every
# container, and Prometheus replays its WAL on start. Then a reminder every 6 hours.
DOWN_AFTER=1200
REPEAT_AFTER=21600
PROBE_TIMEOUT=10
POST_TIMEOUT=20
# A Docker that hangs must count as down, not hold this run and its lock for good.
DOCKER_TIMEOUT=20

# Color codes for log levels
RED="\e[31m"; GREEN="\e[32m"; YELLOW="\e[33m"; BLUE="\e[34m"; END="\e[0m"

# Log a message with a given level and color, both to stdout and the log file
log() {
  local level="$1"; shift
  local color="$1"; shift
  local msg="$*"
  local tag ts
  tag="$(printf '%-7s' "[$level]")"
  ts="$(date +'%Y-%m-%d %H:%M:%S')"
  echo -e "${color}${tag}${END} [$ts] $msg"
  printf '%s [%s] %s\n' "$tag" "$ts" "$msg" >> "$LOGFILE"
}

# Define functions for different log levels
info()    { log "INFO"  "$BLUE"   "$*"; }
success() { log "INFO"  "$GREEN"  "$*"; }
warn()    { log "WARN"  "$YELLOW" "$*"; }
error()   { log "ERROR" "$RED"    "$*"; }

# Emit a greppable ERROR line on any failure, so the cron-error alert fires without
# parsing exit codes. STEP names the step, as $LINENO points into helpers.
STEP='init'
trap 'error "alert-path-watchdog failed during ${STEP} (line $LINENO)."' ERR

# Read a number from a state file, treating a missing or junk file as 0.
read_number() {
  local n
  n="$(cat "$1" 2>/dev/null || echo 0)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  echo "$n"
}

# Join the arguments as "A", "A and B" or "A, B and C".
join_names() {
  local out="" i
  for (( i = 1; i <= $#; i++ )); do
    if (( i == 1 )); then out="${!i}"
    elif (( i == $# )); then out+=" and ${!i}"
    else out+=", ${!i}"; fi
  done
  echo "$out"
}

# The webhook from .env, without the quotes Compose allows around a value; empty when unset.
webhook() {
  local url
  url="$(sed -n 's/^DISCORD_WEBHOOK_URL=//p' "$ENV_FILE" 2>/dev/null | tail -n 1)" || true
  url="${url%\"}"; url="${url#\"}"; url="${url%\'}"; url="${url#\'}"
  echo "$url"
}

# Send one line to Discord, straight from the host; on a failure set SEND_RC to curl's exit
# status, or 0 when there is no webhook to send to, and return 1. Logs nothing. The webhook goes
# to curl on stdin, as a config line, so it is never on a command line, and curl's own messages,
# which may name it, are dropped. TEXT holds no quotes or backslashes.
SEND_RC=0
send() {
  local text="$1" url
  SEND_RC=0
  url="$(webhook)"
  [[ "$url" =~ ^https://[^[:space:]\"\\]+$ ]] || return 1
  printf 'url = "%s"\n' "$url" | curl -fsS -m "$POST_TIMEOUT" --noproxy '*' -K - \
    -H 'Content-Type: application/json' --data-binary "{\"content\":\"$text\"}" \
    >/dev/null 2>&1 || SEND_RC=$?
  (( SEND_RC == 0 ))
}

# Post one line and log the outcome; a failure logs only curl's exit status. The log quotes it
# without its @here: jelly-stack-cron-error passes an [ERROR] line on to Discord as a warning,
# and a warning must not ring.
post() {
  local shown="${1#@here }"
  if send "$1"; then
    success "Posted to Discord: $shown"
  elif (( SEND_RC )); then
    error "Could not post to Discord (curl exit $SEND_RC). Not sent: $shown"
    return 1
  else
    error "Cannot post to Discord: DISCORD_WEBHOOK_URL in .env is empty or no https address. Not sent: $shown"
    return 1
  fi
}

# True when Docker answers.
docker_up() { timeout "$DOCKER_TIMEOUT" docker info >/dev/null 2>&1; }

# Echo a container's address on the monitoring network, or nothing.
address_of() {
  timeout "$DOCKER_TIMEOUT" docker inspect -f "{{with index .NetworkSettings.Networks \"$NETWORK\"}}{{.IPAddress}}{{end}}" \
    "$1" 2>/dev/null || true
}

# Whole seconds since boot.
uptime_seconds() {
  local up
  IFS=' ' read -r up _ < "$UPTIME"
  echo "${up%%.*}"
}

# The sum of Grafana's failed-send series in a /metrics page on stdin; 0 with none.
failed_sends() {
  awk -v name="$FAILED_COUNTER" '
    index($1, name) == 1 && (length($1) == length(name) || substr($1, length(name) + 1, 1) == "{") { s += $NF }
    END { printf "%.0f\n", s }'
}

# --test-post: one TEST line, before the lock and the state, so a held lock does not stop it and
# it changes nothing the cron run keeps. Its lines in the terminal are plain. A failure logs a
# [WARN], never an [ERROR]: a test by hand must not page through jelly-stack-cron-error. Without
# root the log cannot be written, which must not hide the line that says why.
log_only() {
  { printf '%-7s [%s] %s\n' "[$1]" "$(date +'%Y-%m-%d %H:%M:%S')" "$2" >> "$LOGFILE"; } 2>/dev/null || true
}
test_failed() {
  echo "Test post failed: $1" >&2
  log_only WARN "Test post failed: $1"
  exit 1
}
STEP='ARGS'
if (( $# )); then
  if [[ $# != 1 || "$1" != --test-post ]]; then
    echo 'Usage: alert-path-watchdog.sh [--test-post]' >&2
    echo '  With no argument, check the alert path, as cron does. With --test-post, send one TEST line to Discord.' >&2
    exit 64
  fi
  STEP='TEST-POST'
  [[ -r "$ENV_FILE" ]] || test_failed "cannot read $ENV_FILE; run it with sudo."
  if send "TEST from the host's alert path check, sent by hand with --test-post. No alarm: nothing is down."; then
    echo 'Test post sent to Discord.'
    log_only INFO 'Test post sent to Discord.'
    exit 0
  elif (( SEND_RC )); then
    test_failed "curl exit $SEND_RC (a deleted or rotated webhook answers 404 or 401)."
  else
    test_failed 'DISCORD_WEBHOOK_URL in .env is empty or no https address.'
  fi
fi

# Checked rather than assumed: `flock -n || exit 0` cannot tell a held lock from a missing binary.
STEP='LOCK'
command -v flock >/dev/null || { error "flock not found; refusing to run unserialised."; exit 1; }
command -v curl  >/dev/null || { error "curl not found; cannot probe the alert path."; exit 1; }

# A run still waiting on a slow probe or post: this tick has nothing to add.
exec 9>"$LOCKFILE"
flock -n 9 || exit 0

STEP='STATE'
# Times and counts only, nothing secret.
mkdir -p "$STATEDIR" "$RUNDIR"
now="$(uptime_seconds)"
today="$(date -u +%F)"
status=0

# .env: root:root, 600 or 400. One [ERROR] a day while it is not; it is never changed here.
STEP='ENV'
if [[ -e "$ENV_FILE" ]]; then
  env_mode="$(stat -c '%U:%G %a' "$ENV_FILE")"
else
  env_mode='missing'
fi
case "$env_mode" in
  'root:root 600'|'root:root 400') rm -f "$STATEDIR/env-error-day" ;;
  *)
    if [[ "$(cat "$STATEDIR/env-error-day" 2>/dev/null)" != "$today" ]]; then
      error "$ENV_FILE is $env_mode; it must be root:root with mode 600 or 400. This script never changes it."
      echo "$today" > "$STATEDIR/env-error-day"
    fi ;;
esac

# Probe each part; record since when it is down, and which have been down for DOWN_AFTER.
STEP='PROBE'
docker_ok=1
docker_up || docker_ok=0
down=() long=() grafana_ip="" grafana_up=0
for part in "${PARTS[@]}"; do
  IFS=' ' read -r name container port path <<< "$part"
  ip=""
  (( docker_ok )) && ip="$(address_of "$container")"
  [[ "$name" != Grafana ]] || grafana_ip="$ip"
  if [[ -n "$ip" ]] && curl -fsS -m "$PROBE_TIMEOUT" -o /dev/null "http://${ip}:${port}${path}" 2>/dev/null; then
    if [[ -f "$RUNDIR/down-$name" ]]; then
      rm -f "$RUNDIR/down-$name"
      info "$name answers again."
    fi
    [[ "$name" != Grafana ]] || grafana_up=1
    continue
  fi
  down+=("$name")
  if [[ ! -f "$RUNDIR/down-$name" ]]; then
    echo "$now" > "$RUNDIR/down-$name"
    if (( docker_ok )); then
      warn "$name does not answer from the host; posting to Discord if it still does not in $(( DOWN_AFTER / 60 )) minutes."
    else
      warn "Docker does not answer, so $name cannot be reached; posting to Discord if that lasts $(( DOWN_AFTER / 60 )) minutes."
    fi
  fi
  since="$(read_number "$RUNDIR/down-$name")"
  (( now - since < DOWN_AFTER )) || long+=("$name")
done

# Post on a new or grown alarm and every REPEAT_AFTER while it lasts; the all-clear once all
# three answer. An alarm is open while alarm-parts exists, also across a boot; after one, its
# reminder comes when a part has again been down DOWN_AFTER. A failed post is tried again.
STEP='ALARM'
if (( ${#long[@]} )); then
  what="$(join_names "${long[@]}")"
  if (( docker_ok )); then reason="$what not answering"; else reason="Docker not answering, so $what cannot be reached"; fi
  # One name a line: this script's IFS has no space.
  posted="$(tr '\n' ' ' < "$STATEDIR/alarm-parts" 2>/dev/null || true)"
  last="$(read_number "$RUNDIR/alarm-at")"
  grown=0
  for name in "${long[@]}"; do [[ " $posted " == *" $name "* ]] || grown=1; done
  if [[ ! -f "$STATEDIR/alarm-parts" ]] || (( grown )); then
    text="@here Alert path down: $reason for $(( DOWN_AFTER / 60 )) minutes or more, checked from the host. Alerts may not reach you until it answers again."
  elif [[ ! -f "$RUNDIR/alarm-at" ]] || (( now - last >= REPEAT_AFTER )); then
    text="@here Alert path still down: $reason, checked from the host. Alerts may not reach you until it answers again."
  else
    text=""
  fi
  if [[ -n "$text" ]]; then
    if post "$text"; then
      echo "$now" > "$RUNDIR/alarm-at"
      printf '%s\n' "${long[@]}" > "$STATEDIR/alarm-parts"
    else
      status=1
    fi
  fi
elif (( ${#down[@]} == 0 )) && [[ -f "$STATEDIR/alarm-parts" ]]; then
  was=()
  mapfile -t was < "$STATEDIR/alarm-parts" 2>/dev/null || true
  if (( ${#was[@]} == 1 )); then back="${was[0]} answers"; else back="Grafana, Prometheus and Loki answer"; fi
  if post "Alert path back: $back again, checked from the host."; then
    rm -f "$RUNDIR/alarm-at" "$STATEDIR/alarm-parts"
  else
    status=1
  fi
fi

# Grafana's failed sends since the last run. A missing series counts as 0, so a series that
# appears counts whole; a count below the last one is a restart of Grafana, and all of it counts.
# The last count moves on only once the post went through, or when there is nothing to post.
STEP='FAILED-SENDS'
if (( grafana_up )) &&
   metrics="$(curl -fsS -m "$PROBE_TIMEOUT" "http://${grafana_ip}:3000/metrics" 2>/dev/null)"; then
  count="$(failed_sends <<< "$metrics")"
  last="$(read_number "$STATEDIR/failed-sends")"
  if (( count > last )); then rise=$(( count - last )); elif (( count < last )); then rise=$count; else rise=0; fi
  if (( rise == 0 )); then
    echo "$count" > "$STATEDIR/failed-sends"
  elif post "@here Grafana failed to send $rise alert message(s) to Discord since the host last looked. Some alerts may not have reached you; Grafana's contact points and its log say why."; then
    echo "$count" > "$STATEDIR/failed-sends"
  else
    status=1
  fi
fi

exit "$status"
