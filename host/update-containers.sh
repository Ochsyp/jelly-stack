#!/bin/bash

# -------------------------------------------------------
# Container stack update
#
# Pulls images, recreates the containers whose image changed and removes old images, then repairs
# the two things that a recreated container breaks: the firewall rules that name container
# addresses, and Squid's ACLs, which resolve container names only at config-parse time. It also
# rotates Squid's logs. Runs from cron inside the muted nightly window. The closing "Jelly Stack
# update complete." line is what the staleness alert watches.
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

# An image pinned by digest has no tag here, and where Docker keeps its images in containerd,
# `docker image prune` never removes one. So remove every untagged digest of a repository that the
# Compose file pins, except the ones it pins now. Never by force: Docker refuses an image that a
# container uses. A failure is a [WARN] and returns 0, because the firewall and Squid steps below
# must still run.
remove_old_pins() {
  local images image repo tag digest out
  local -A pinned=() repos=()
  STEP='OLD-PINS'
  if ! images="$(docker compose --profile '*' config --images 2>/dev/null)"; then
    warn '[OLD-PINS] Compose cannot list the images, so old pinned images stay tonight.'
    return 0
  fi
  while IFS= read -r image; do
    [[ "$image" =~ ^([^@]+)@(sha256:[0-9a-f]{64})$ ]] || continue
    repo="${BASH_REMATCH[1]}"
    pinned["${BASH_REMATCH[2]}"]=1
    # The tag follows the last slash; a colon before that is a registry's port.
    if [[ "${repo##*/}" == *:* ]]; then repo="${repo%:*}"; fi
    repos["$repo"]=1
  done <<< "$images"
  for repo in "${!repos[@]}"; do
    if ! images="$(docker image ls --digests --no-trunc --format '{{.Tag}} {{.Digest}}' "$repo" 2>&1)"; then
      warn "[OLD-PINS] Docker cannot list the images of $repo: ${images%%$'\n'*}"
      continue
    fi
    while IFS=' ' read -r tag digest; do
      [[ "$tag" == '<none>' && "$digest" == sha256:* && -z "${pinned[$digest]:-}" ]] || continue
      if out="$(docker image rm "$repo@$digest" 2>&1)"; then
        info "[OLD-PINS] Removed $repo@$digest"
      else
        warn "[OLD-PINS] $repo@$digest stays: ${out%%$'\n'*}"
      fi
    done <<< "$images"
  done
}

# Squid's logs grow without a limit. Squid renames them itself and keeps as many old ones as
# logfile_rotate in squid.conf says, so the host needs no logrotate file. The command only sends a
# signal and Squid ignores a rename that fails, so the inode of access.log says whether it worked.
# A failure is a [WARN] and returns 0, because Squid's restart must still run.
rotate_squid_logs() {
  local before now out
  STEP='SQUID-LOGS'
  if ! before="$(timeout 60 docker exec squid stat -c %i /var/log/squid/access.log 2>&1)"; then
    warn "[SQUID-LOGS] Squid's access.log cannot be read: ${before##*$'\n'}"
    return 0
  fi
  if ! out="$(timeout 60 docker exec squid squid -k rotate 2>&1)"; then
    warn "[SQUID-LOGS] Squid did not rotate its logs: ${out##*$'\n'}"
    return 0
  fi
  for _ in {1..10}; do
    now="$(timeout 60 docker exec squid stat -c %i /var/log/squid/access.log 2>/dev/null)" || now=''
    if [[ -n "$now" && "$now" != "$before" ]]; then
      info "[SQUID-LOGS] Rotated Squid's logs."
      return 0
    fi
    sleep 1
  done
  warn "[SQUID-LOGS] Squid did not rotate its logs: access.log is still the old file."
}

# Update the stack: pull images, recreate containers, then remove unused images. The stack is not
# trusted until the firewall rules are rewritten for any recreated containers.
info 'Pulling latest Docker images...'
retry 3 PULL docker compose pull

info 'Starting updated services...'
run_logged UP docker compose up -d

info 'Removing unused Docker images...'
run_logged PRUNE docker image prune -f
remove_old_pins

# Jellyfin loads a plugin install or update only at startup, and nothing else restarts it unless
# its image changed. Restarted only when /System/Info reports HasPendingRestart, so a quiet night
# never drops a stream; queried from inside the container, where JELLYFIN_URL names itself. curl
# reads the API key on stdin, so it is on no command line, where every user of the host could see
# it. An unanswered query is a warning, not a failure, so a slow start cannot fail the update.
STEP='JELLYFIN'
JELLYFIN_URL=$(sed -n 's/^JELLYFIN_URL=//p' .env)
JELLYFIN_TOKEN=$(sed -n 's/^JELLYFIN_TOKEN=//p' .env)
SYSINFO=''
for _ in {1..12}; do
  if SYSINFO=$(printf 'url = "%s/System/Info"\nheader = "Authorization: MediaBrowser Token=\\"%s\\""\n' \
                 "$JELLYFIN_URL" "$JELLYFIN_TOKEN" | docker exec -i jellyfin curl -fsSk -K - 2>/dev/null); then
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

rotate_squid_logs

# Squid resolves its `src <container>` ACLs once, when it parses the config, so
# anything recreated above has an address Squid no longer recognises and its
# egress is denied until Squid restarts. A restart, not `-k reconfigure`, which
# does not reliably rebuild ACL state. Safe here: this runs inside the muted
# nightly window, so the dropped connections do not page.
STEP='SQUID'
run_logged SQUID-RESTART docker restart squid

success 'Jelly Stack update complete.'
