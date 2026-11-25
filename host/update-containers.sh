#!/bin/bash

# -------------------------------------------------------
# Container stack update
#
# Pulls images, rebuilds and restarts the stack, then repairs the two things that a recreated
# container breaks: the firewall rules that name container addresses, and Squid's ACLs, which
# resolve container names only at config-parse time. Runs from cron inside the muted nightly
# window. The closing "Jelly Stack update complete." line is what the staleness alert watches.
# -------------------------------------------------------

# -E (errtrace) is required, not optional: without it the ERR trap below is not
# inherited by shell functions, so a failure inside run_logged exits without the
# [ERROR] line the jelly-stack-cron-error alert counts.
set -Eeuo pipefail
IFS=$'\n\t'

# Prepend the sbin directories cron's PATH omits -- see update-firewall.sh.
# Needed here too: update-firewall.sh is itself reached through this PATH.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log file for the container update script
LOGFILE="/var/log/update-containers.log"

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

# Emit a greppable ERROR line on any failure, so Promtail/Loki can alert without
# parsing exit codes. $LINENO resolves to run_logged's internals for wrapped
# steps, so STEP is what names the step that actually failed.
STEP='init'
trap 'error "update-containers failed during ${STEP} (line $LINENO)."' ERR

# Fold stdout and stderr into the logfile, or the command's error text goes to
# cron's discarded stdout and the ERR trap reports a bare line number. Docker
# writes progress to stderr, so everything lands at INFO; info() keeps the level
# tag first, which is what Loki derives detected_level from.
run_logged() {
  local tag="$1"; shift
  STEP="$tag"
  "$@" 2>&1 | while IFS= read -r line; do
    # Compose pads its output with blank lines between phases; they would be
    # stored and indexed by Loki like any other entry.
    if [[ -z "${line//[[:space:]]/}" ]]; then
      continue
    fi
    info "[$tag] $line"
  done
}

# Retry a network-dependent step: registry and DNS failures are usually
# transient, but set -e turns one into a run that leaves the stack un-updated
# until tomorrow. The checks use `if` rather than `&&` so that a false test is
# not itself a set -e failure.
retry() {
  local attempts="$1" tag="$2"; shift 2
  local n=1
  while true; do
    if run_logged "$tag" "$@"; then
      return 0
    fi
    if [[ "$n" -ge "$attempts" ]]; then
      return 1
    fi
    warn "$tag attempt $n/$attempts failed; retrying in 30s..."
    n=$(( n + 1 ))
    sleep 30
  done
}

# An install of a release that a power cut or a kill stopped owns the stack until
# update-release.sh --recover has finished or undone it; recreating containers now would mix two
# releases.
TRANSACTION="/var/lib/jelly-stack/transaction"
STEP='GUARD'
if [[ -e "$TRANSACTION" ]]; then
  error "update-containers did not run: an install of a release did not finish; run update-release.sh --recover"
  exit 1
fi

# Change to the Jelly Stack directory
cd /srv/jelly-stack

# Update the stack: pull images, rebuild and restart containers, then prune unused images. The
# stack is not trusted until the firewall rules are rewritten for any recreated containers.
# --ignore-buildable skips the two youtube services: they carry an explicit `image:` so both
# share one build, but that tag exists only locally, and pull would fail trying to fetch it
# from a registry.
info 'Pulling latest Docker images...'
retry 3 PULL docker compose pull --ignore-buildable

info 'Starting updated services...'
run_logged UP docker compose up -d --build

info 'Removing unused Docker images...'
run_logged PRUNE docker image prune -f

# Jellyfin loads a plugin install or update only at startup, and nothing else restarts it unless
# its image changed. Restarted only when /System/Info reports HasPendingRestart, so a quiet night
# never drops a stream; queried from inside the container, where JELLYFIN_URL names itself. An
# unanswered query is a warning, not a failure, so a slow start cannot fail the update.
STEP='JELLYFIN'
JELLYFIN_URL=$(sed -n 's/^JELLYFIN_URL=//p' .env)
JELLYFIN_TOKEN=$(sed -n 's/^JELLYFIN_TOKEN=//p' .env)
SYSINFO=''
for _ in {1..12}; do
  if SYSINFO=$(docker exec jellyfin curl -fsSk -H "Authorization: MediaBrowser Token=\"$JELLYFIN_TOKEN\"" "$JELLYFIN_URL/System/Info" 2>/dev/null); then
    break
  fi
  SYSINFO=''
  sleep 10
done
if [[ -z "$SYSINFO" ]]; then
  warn 'Could not read Jellyfin /System/Info; skipping the pending-restart check.'
elif [[ "$SYSINFO" == *'"HasPendingRestart":true'* ]]; then
  info 'Jellyfin has a pending restart (plugin install or update); restarting it.'
  run_logged JELLYFIN-RESTART docker restart jellyfin
fi

# Recreating a container gives it a new address, which the DOCKER-USER rules name literally, so
# the rules have to be rewritten before the stack is trusted again. squid-watchdog.sh would catch
# the drift too, but only after this run releases the update lock. Not wrapped: update-firewall.sh
# writes its own log, and its stdout carries raw colour escapes. STEP is set by hand because
# run_logged is not doing it.
STEP='FIREWALL'
info 'Updating firewall rules for new container IPs...'
bash ./host/update-firewall.sh

# Squid resolves its `src <container>` ACLs once, when it parses the config, so
# anything recreated above has an address Squid no longer recognises and its
# egress is denied until Squid restarts. A restart, not `-k reconfigure`, which
# does not reliably rebuild ACL state. Safe here: this runs inside the muted
# nightly window, so the dropped connections do not page.
STEP='SQUID'
run_logged SQUID-RESTART docker restart squid

success 'Jelly Stack update complete.'
