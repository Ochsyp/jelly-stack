#!/bin/bash

# -------------------------------------------------------
# Squid watchdog
#
# Restarts Squid when it has stopped, gone unhealthy, or the container addresses its ACLs and the
# firewall rules name have moved under it, then rewrites those rules. Compose's restart policy
# covers none of these, so without this one stale address takes every container's egress down
# until a person notices. Runs from cron every few minutes.
# -------------------------------------------------------

# -E (errtrace) so the ERR trap is inherited by functions -- see update-containers.sh.
set -Eeuo pipefail
IFS=$'\n\t'

# Prepend the sbin directories cron's PATH omits -- see update-firewall.sh.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log file for the Squid watchdog
LOGFILE="/var/log/squid-watchdog.log"

# Compose project directory, the same one update-containers.sh cds into.
STACKDIR="/srv/jelly-stack"
FIREWALL="${STACKDIR}/host/update-firewall.sh"
# The lock update-firewall.sh holds while writing rules -- see FIREWALL_LOCK there.
FIREWALL_LOCK="/run/jelly-stack-firewall.lock"

# Consecutive unhealthy readings tolerated before restarting. The healthcheck is
# 30s/3-retries, so one unhealthy reading already means ~2 minutes of failure;
# requiring two keeps a reload or a slow start from triggering a restart. Counter
# lives on /run, so a reboot clears it.
UNHEALTHY_LIMIT=2
STATEFILE="/run/squid-watchdog.unhealthy"

# The drift the last repair was attempted for, removed once the rules are back in sync; its
# mtime spaces repairs out, so a container that keeps changing address cannot make this bounce
# Squid on every tick. Lives on /run for the same reason as STATEFILE.
DRIFTFILE="/run/squid-watchdog.drift"
REPAIR_COOLDOWN_MIN=15

# Serialises runs: a restart plus the firewall rewrite outlasts the cron interval,
# and two copies rewriting DOCKER-USER at once would interleave rules.
LOCKFILE="/run/squid-watchdog.lock"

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
trap 'error "squid-watchdog failed during ${STEP} (line $LINENO)."' ERR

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

# Echo Squid's container status, or "absent" when no such container exists.
# Never fails: a missing container is a state this script exists to handle, not an
# error, so docker inspect's non-zero exit must not reach the ERR trap.
squid_status() {
  docker inspect -f '{{.State.Status}}' squid 2>/dev/null || echo 'absent'
}

# Echo Squid's healthcheck state, or "none" when absent or not yet reporting.
squid_health() {
  docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' squid 2>/dev/null || echo 'none'
}

# Read the consecutive-unhealthy counter, treating a missing or junk file as 0.
read_strikes() {
  local n
  n="$(cat "$STATEFILE" 2>/dev/null || echo 0)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  echo "$n"
}

# Bring Squid back and repair what its new address invalidates, or err out trying.
# Restarting is not enough on its own: the DOCKER-USER rules name container
# addresses literally, so egress stays dropped until update-firewall.sh reruns.
# `how` is "up" (the default) for a stopped or missing Squid, "restart" for a running one.
recover() {
  local reason="$1" how="${2:-up}"
  warn "Squid needs recovery: ${reason}. Restarting."

  if [[ "$how" == 'restart' ]]; then
    # Squid resolves its `src <container>` ACLs only at start -- see update-containers.sh --
    # and `compose up` leaves a running container alone, so moved addresses need a restart.
    run_logged SQUID-RESTART docker restart squid
  else
    # Set here as well as inside run_logged: the subshell below cannot write STEP
    # back to this shell, so without this the ERR trap would name the previous step.
    STEP='COMPOSE-UP'
    # `compose up -d`, not `docker start`: this also covers a container that was
    # removed rather than stopped. cd in a subshell so the caller's cwd is untouched.
    ( cd "$STACKDIR" && run_logged COMPOSE-UP docker compose up -d squid )
  fi

  STEP='WAIT-HEALTHY'
  local waited=0
  until [[ "$(squid_health)" == "healthy" ]]; do
    (( waited >= 120 )) && {
      error "Squid did not become healthy within ${waited}s of restart (status=$(squid_status), health=$(squid_health))."
      return 1
    }
    sleep 5
    waited=$(( waited + 5 ))
  done

  STEP='FIREWALL'
  # Not wrapped in a logger: update-firewall.sh writes its own log, and its stdout
  # carries raw colour escapes.
  info "Squid healthy after ${waited}s; rewriting firewall rules for its address."
  bash "$FIREWALL" >/dev/null

  rm -f "$STATEFILE"
  success "Squid recovered and firewall rules rewritten."
}

# Repair rules naming addresses no container holds any more, which nothing else notices: an
# engine restart or a reboot moves addresses without recreating anything. Squid restarts before
# the firewall run, so the run records Squid's final address. One attempt per drifted state,
# REPAIR_COOLDOWN_MIN apart; update-firewall.sh logs why a failed one failed.
check_drift() {
  STEP='DRIFT'
  local core current applied stale

  # A run in progress -- the boot unit, a PartOf rerun, a manual one -- has not recorded yet.
  flock -n "$FIREWALL_LOCK" true || return 0
  # update-firewall.sh would wait five minutes for these, holding the update lock, and then fail.
  # A removed one is the container-vanished alert's business, not a firewall repair.
  for core in squid jellyfin seerr cloudflared; do
    docker inspect "$core" >/dev/null 2>&1 || return 0
  done

  current="$(bash "$FIREWALL" --fingerprint)"
  applied="$(bash "$FIREWALL" --applied)"
  # Drift is a running container whose addresses the rules were not built from. One that has
  # stopped since is not, nor one with an empty address mid-restart, so neither bounces Squid.
  stale="$(grep -vE '=( |$)' <<< "$current" | grep -vxF -f <(printf '%s\n' "$applied") || true)"
  if [[ -z "$stale" ]]; then
    # In sync: forget the last attempt so a later drift is not mistaken for it, but only once
    # the cooldown is over -- the file's mtime is the cooldown, and a container flapping between
    # states would otherwise get a repair on every other tick.
    find "$DRIFTFILE" -mmin "+${REPAIR_COOLDOWN_MIN}" -delete 2>/dev/null || true
    return 0
  fi

  # The `|| true`s keep a missing DRIFTFILE from tripping the ERR trap inherited under -E.
  [[ "$stale" == "$(cat "$DRIFTFILE" 2>/dev/null || true)" ]] && return 0
  [[ -n "$(find "$DRIFTFILE" -mmin "-${REPAIR_COOLDOWN_MIN}" 2>/dev/null || true)" ]] && return 0

  printf '%s\n' "$stale" > "$DRIFTFILE"
  recover 'container addresses differ from the ones the firewall rules were built from' restart
}

# An unfinished install of a release owns the stack until update-release.sh --recover has run;
# a repair now would work on a half-installed release. Silent: the updater pages for it.
TRANSACTION="/var/lib/jelly-stack/transaction"
[[ ! -e "$TRANSACTION" ]] || exit 0

# Checked rather than assumed: `flock -n || exit 0` cannot tell a held lock from a
# missing binary, and the latter would silently disable the watchdog for good.
STEP='LOCK'
command -v flock >/dev/null || { error "flock not found; refusing to run unserialised."; exit 1; }

# Take the lock or exit quietly -- an overlapping run means the previous one is
# still recovering, which is not a fault worth logging on every cron tick.
exec 9>"$LOCKFILE"
flock -n 9 || exit 0

STEP='INSPECT'
status="$(squid_status)"
health="$(squid_health)"

if [[ "$status" != "running" ]]; then
  recover "container status is '${status}'"
elif [[ "$health" == "unhealthy" ]]; then
  strikes=$(( $(read_strikes) + 1 ))
  echo "$strikes" > "$STATEFILE"
  if (( strikes >= UNHEALTHY_LIMIT )); then
    recover "healthcheck unhealthy for ${strikes} consecutive checks"
  else
    warn "Squid healthcheck unhealthy (${strikes}/${UNHEALTHY_LIMIT}); waiting one more check before restarting."
  fi
else
  # Healthy: clear any strikes and stay silent, so this log holds only real events.
  rm -f "$STATEFILE"
  check_drift
fi
