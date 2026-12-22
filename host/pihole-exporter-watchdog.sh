#!/bin/bash

# -------------------------------------------------------
# Pi-hole exporter watchdog
#
# Restarts pihole-exporter when it stops serving /metrics. Its image is built FROM scratch and so
# carries no shell for a Compose healthcheck to run, and a wedged scrape handler leaves the
# container "running" with its process healthy -- Docker sees nothing to act on while Pi-hole
# metrics quietly stop arriving. Probes the exporter from the host as Prometheus does, from cron.
# -------------------------------------------------------

# -E (errtrace) so the ERR trap is inherited by functions -- see update-containers.sh.
set -Eeuo pipefail
IFS=$'\n\t'

# Prepend the sbin directories cron's PATH omits -- see update-firewall.sh.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log file for the Pi-hole exporter watchdog
LOGFILE="/var/log/pihole-exporter-watchdog.log"

# Compose project directory, the same one update-containers.sh cds into.
STACKDIR="/srv/jelly-stack"

CONTAINER="pihole-exporter"
PORT=9617

# Matches Prometheus's scrape_timeout. A slower response fails the scrape regardless, so a shorter
# probe would restart a container Prometheus is still reading and a longer one would call a hung
# handler healthy.
PROBE_TIMEOUT=10

# Consecutive failed probes tolerated before restarting. Two keeps a nightly image update or a
# slow start from triggering one. Counter lives on /run, so a reboot clears it.
FAIL_LIMIT=2
STATEFILE="/run/pihole-exporter-watchdog.failures"

# Minimum interval between restarts. A restart that does not bring the exporter back means the
# fault lies upstream of it, and hammering the container every tick would bury that in restarts.
COOLDOWN=3600
COOLDOWNFILE="/run/pihole-exporter-watchdog.last-restart"

# Serialises runs: a restart plus the wait for the exporter to answer can outlast the cron interval.
LOCKFILE="/run/pihole-exporter-watchdog.lock"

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
trap 'error "pihole-exporter-watchdog failed during ${STEP} (line $LINENO)."' ERR

# Fold a command's stdout and stderr into the logfile through info(), which keeps
# the level tag first. Raw output would reach Promtail untagged and land at level
# "unknown"; Compose writes its progress to stderr, so everything goes to INFO.
run_logged() {
  local tag="$1"; shift
  STEP="$tag"
  "$@" 2>&1 | while IFS= read -r line; do
    if [[ -n "${line//[[:space:]]/}" ]]; then info "[$tag] $line"; fi
  done
  return "${PIPESTATUS[0]}"
}

# Echo the exporter's container status, or "absent" when no such container exists.
# Never fails: a missing container is a state this script exists to handle, not an
# error, so docker inspect's non-zero exit must not reach the ERR trap.
exporter_status() {
  docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo 'absent'
}

# Echo the exporter's bridge address, or nothing when it has none yet.
# The container joins `monitoring` alone, so the range yields exactly one address; a second
# network would concatenate them into a host string no probe could use.
exporter_ip() {
  docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$CONTAINER" \
    2>/dev/null || true
}

# True when the exporter answers /metrics within PROBE_TIMEOUT, false for every other outcome
# including holding no address yet. Call only from a conditional: it returns non-zero by design,
# which errexit would otherwise treat as a fault.
exporter_serving() {
  local ip
  ip="$(exporter_ip)"
  [[ -n "$ip" ]] || return 1
  # Addressed by IP rather than by name: Docker's DNS answers only inside the network, and
  # `monitoring` is internal, so the host resolves nothing there.
  curl -fsS -m "$PROBE_TIMEOUT" -o /dev/null "http://${ip}:${PORT}/metrics"
}

# Read a counter file, treating a missing or junk file as 0.
read_counter() {
  local n
  n="$(cat "$1" 2>/dev/null || echo 0)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  echo "$n"
}

# Bring the exporter back and wait for it to serve again, or err out trying. Returns without
# acting while the cooldown since the last restart still holds.
# `docker restart` rather than `compose up -d` for a running container: Compose leaves one alone
# when its image and config are unchanged, which is exactly what a wedged handler presents.
recover() {
  local reason="$1" status="$2"
  local now last
  now="$(date +%s)"
  last="$(read_counter "$COOLDOWNFILE")"
  if (( now - last < COOLDOWN )); then
    warn "pihole-exporter still failing (${reason}), but it was restarted $(( (now - last) / 60 ))m ago; leaving it for the alert."
    return 0
  fi

  warn "pihole-exporter needs recovery: ${reason}. Restarting."
  echo "$now" > "$COOLDOWNFILE"

  if [[ "$status" == "running" ]]; then
    STEP='RESTART'
    run_logged RESTART docker restart "$CONTAINER"
  else
    # Set here as well as inside run_logged: the subshell below cannot write STEP
    # back to this shell, so without this the ERR trap would name the previous step.
    STEP='COMPOSE-UP'
    # Covers a container that was removed rather than stopped. cd in a subshell so the caller's
    # cwd is untouched.
    ( cd "$STACKDIR" && run_logged COMPOSE-UP docker compose up -d "$CONTAINER" )
  fi

  STEP='WAIT-METRICS'
  local waited=0
  until exporter_serving; do
    (( waited >= 120 )) && {
      error "pihole-exporter served no /metrics within ${waited}s of restart (status=$(exporter_status))."
      return 1
    }
    sleep 5
    waited=$(( waited + 5 ))
  done

  rm -f "$STATEFILE"
  success "pihole-exporter recovered after ${waited}s."
}

# An unfinished install of a release owns the stack until update-release.sh --recover has run;
# a repair now would work on a half-installed release. Silent: the updater pages for it.
TRANSACTION="/var/lib/jelly-stack/transaction"
[[ ! -e "$TRANSACTION" ]] || exit 0

# Checked rather than assumed: `flock -n || exit 0` cannot tell a held lock from a
# missing binary, and the latter would silently disable the watchdog for good.
STEP='LOCK'
command -v flock >/dev/null || { error "flock not found; refusing to run unserialised."; exit 1; }
command -v curl  >/dev/null || { error "curl not found; cannot probe the exporter."; exit 1; }

# Take the lock or exit quietly -- an overlapping run means the previous one is
# still recovering, which is not a fault worth logging on every cron tick.
exec 9>"$LOCKFILE"
flock -n 9 || exit 0

STEP='INSPECT'
status="$(exporter_status)"

if [[ "$status" != "running" ]]; then
  recover "container status is '${status}'" "$status"
elif exporter_serving; then
  # Serving: clear any failures and stay silent, so this log holds only real events.
  rm -f "$STATEFILE"
else
  failures=$(( $(read_counter "$STATEFILE") + 1 ))
  echo "$failures" > "$STATEFILE"
  if (( failures >= FAIL_LIMIT )); then
    recover "no /metrics response for ${failures} consecutive checks" "$status"
  else
    warn "pihole-exporter did not answer /metrics (${failures}/${FAIL_LIMIT}); waiting one more check before restarting."
  fi
fi
