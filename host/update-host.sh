#!/bin/bash

# -------------------------------------------------------
# Host package update
#
# Runs the apt upgrade cycle unattended from cron. Every step is logged in the shape Promtail
# parses, and the closing "Host update complete." line is what jelly-stack-host-update-stale
# watches for -- if this script dies partway, that line is absent and the alert fires.
# -------------------------------------------------------

# -E (errtrace) is required, not optional: without it the ERR trap below is not
# inherited by shell functions, so a failure inside run_logged exits without the
# [ERROR] line the jelly-stack-cron-error alert counts.
set -Eeuo pipefail
IFS=$'\n\t'

# No controlling terminal under cron, so anything that asks a question hangs forever rather than
# failing. This makes apt answer its own prompts, and force-confold keeps a locally edited config
# file when a package ships a new one -- the alternative silently replaces it.
export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef)

# Prepend the sbin directories cron's PATH omits -- see update-firewall.sh. apt
# is in /usr/bin, but maintainer scripts call sbin tools with this environment.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log file for the host update script
LOGFILE="/var/log/update-host.log"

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
trap 'error "update-host failed during ${STEP} (line $LINENO)."' ERR

# Fold stdout and stderr into the logfile, or apt's error text goes to cron's
# discarded stdout and the ERR trap reports a bare line number. apt writes
# progress to stderr, so everything lands at INFO; info() keeps the level tag
# first, which is what Promtail reads to derive the level.
run_logged() {
  local tag="$1"; shift
  STEP="$tag"
  "$@" 2>&1 | while IFS= read -r line; do
    # apt pads its output with blank lines between phases; they would be stored
    # and indexed by Loki like any other entry.
    if [[ -z "${line//[[:space:]]/}" ]]; then
      continue
    fi
    info "[$tag] $line"
  done
}

info 'Starting host update.'

# apt-get, not apt: apt warns that it has no stable CLI interface and is meant for interactive
# use, and it changes its output between releases -- which is what run_logged is parsing.
info 'Updating package lists...'
run_logged APT-UPDATE apt-get update

info 'Upgrading installed packages...'
run_logged APT-UPGRADE apt-get upgrade "${APT_OPTS[@]}"

# full-upgrade additionally removes packages where that is the only way to resolve a dependency,
# which plain upgrade refuses to do.
info 'Performing full distribution upgrade...'
run_logged APT-FULL-UPGRADE apt-get full-upgrade "${APT_OPTS[@]}"

info 'Removing unused packages...'
run_logged APT-AUTOREMOVE apt-get autoremove -y

info 'Cleaning package cache...'
run_logged APT-CLEAN apt-get clean

# The kernel and libc drop this file when a running system is still on the old version. Reported
# rather than acted on: rebooting the Pi is the user's call, not a cron job's.
if [[ -f /var/run/reboot-required ]]; then
  warn 'Host requires a reboot to finish applying updates.'
fi

success 'Host update complete.'
