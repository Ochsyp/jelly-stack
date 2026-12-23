#!/bin/bash

# -------------------------------------------------------
# Mount watchdog
#
# Restarts a container that sees the empty folder under a data mount instead of the disk. Docker
# binds a host folder once, when it starts a container, so a container started before its disk
# was mounted keeps the empty mount point under it until it is restarted: Jellyfin then plays
# nothing and the *arr apps find no files. docker-waits-for-mounts.service makes Docker wait for
# the disks at boot; this covers a disk that is mounted after Docker started anyway, at boot or
# later. Each restart logs an [ERROR], so jelly-stack-cron-error pages. A disk that is not mounted
# at all is jelly-stack-mount-missing's to report: no restart would help. Runs from cron every few
# minutes and stays silent unless it acts.
# -------------------------------------------------------

# -E (errtrace) so the ERR trap is inherited by functions -- see update-containers.sh.
set -Eeuo pipefail
IFS=$'\n\t'

# Prepend the sbin directories cron's PATH omits -- see update-firewall.sh.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log file for the mount watchdog
LOGFILE="/var/log/mount-watchdog.log"

# The data mounts: the ones docker-waits-for-mounts.service waits for and jelly-stack-mount-missing
# watches. scripts/ci/mount-watchdog-test.sh holds the three lists together.
MOUNTS=(/mnt/media /mnt/downloads /mnt/jellyfin-config)

# The kernel's mount tables: $PROC/1/mountinfo is the host's, $PROC/PID/mountinfo a container's.
PROC="/proc"

# A container restarted for a stale bind is not restarted again for this long, so one that keeps
# the empty folder through a restart pages every half hour instead of every tick. One file per
# container, its mtime the restart. Lives on /run, so a reboot clears it.
COOLDOWN_MIN=30
RESTARTED="/run/mount-watchdog.restarted"

# Serialises runs: a restart can outlast the cron interval.
LOCKFILE="/run/mount-watchdog.lock"

# One line per bind of a running container: name, init PID, host source, container destination.
INSPECT='{{$n := .Name}}{{$p := .State.Pid}}{{range .Mounts}}{{if eq .Type "bind"}}{{$n}}{{"\t"}}{{$p}}{{"\t"}}{{.Source}}{{"\t"}}{{.Destination}}{{"\n"}}{{end}}{{end}}'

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
trap 'error "mount-watchdog failed during ${STEP} (line $LINENO)."' ERR

# Fold a command's stdout and stderr into the logfile through info(), which keeps
# the level tag first. Raw output would reach Alloy untagged and land at level
# "unknown".
run_logged() {
  local tag="$1"; shift
  STEP="$tag"
  "$@" 2>&1 | while IFS= read -r line; do
    if [[ -n "${line//[[:space:]]/}" ]]; then info "[$tag] $line"; fi
  done
  return "${PIPESTATUS[0]}"
}

# The device (MAJ:MIN) of the mount that holds path $2 in the mount table $1: the last mount at
# the longest mount point that is $2 or a folder above it. Nothing when the table cannot be read,
# as for a container that has stopped since it was listed. The kernel writes a space, tab, newline
# or backslash in a mount point as an octal escape.
holding_dev() {
  awk -v path="$2" '
    { mp = $5
      gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\012/, "\n", mp); gsub(/\\134/, "\\", mp)
      if (mp == "/" || path == mp || index(path, mp "/") == 1) {
        if (length(mp) >= best) { best = length(mp); dev = $3 }
      } }
    END { if (dev != "") print dev }' "$1" 2>/dev/null || true
}

# The device of the last mount exactly at mount point $2 in the mount table $1, or nothing.
mount_dev() {
  awk -v want="$2" '
    { mp = $5
      gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\012/, "\n", mp); gsub(/\\134/, "\\", mp)
      if (mp == want) dev = $3 }
    END { if (dev != "") print dev }' "$1" 2>/dev/null || true
}

# Print "NAME<TAB>MOUNT<TAB>DESTINATION" for each bind of a running container whose source lies
# on a data mount the host has mounted, while the container sees another device at its
# destination: the system disk under the empty mount point.
stale_binds() {
  local -a ids
  local name pid src dst m have
  STEP='INSPECT'
  mapfile -t ids < <(docker ps -q)
  if (( ${#ids[@]} == 0 )); then return 0; fi
  while IFS=$'\t' read -r name pid src dst; do
    if [[ -z "$name" || ! "$pid" =~ ^[1-9][0-9]*$ ]]; then continue; fi
    for m in "${MOUNTS[@]}"; do
      if [[ "$src" != "$m" && "$src" != "$m"/* ]]; then continue; fi
      if [[ -z "$(mount_dev "$PROC/1/mountinfo" "$m")" ]]; then continue; fi
      have="$(mount_dev "$PROC/$pid/mountinfo" "$dst")"
      if [[ -n "$have" && "$have" != "$(holding_dev "$PROC/1/mountinfo" "$src")" ]]; then
        printf '%s\t%s\t%s\n' "${name#/}" "$m" "$dst"
      fi
    done
  # A container that stops between the list and this call fails inspect for itself alone; the
  # others' lines still come, and the next tick looks again.
  done < <(docker inspect -f "$INSPECT" "${ids[@]}" 2>/dev/null || true)
}

# What the stale binds $2 and on (as stale_binds prints them) say about container $1: "MOUNT at
# DESTINATION", comma-separated. Nothing when none is the container's.
binds_of() {
  local want="$1" line name m dst out=''
  shift
  for line in "$@"; do
    IFS=$'\t' read -r name m dst <<< "$line"
    if [[ "$name" == "$want" ]]; then out+="${out:+, }$m at $dst"; fi
  done
  printf '%s' "$out"
}

# An unfinished install of a release owns the stack until update-release.sh --recover has run;
# a repair now would work on a half-installed release. Silent: the updater pages for it.
TRANSACTION="/var/lib/jelly-stack/transaction"
[[ ! -e "$TRANSACTION" ]] || exit 0

# Checked rather than assumed: `flock -n || exit 0` cannot tell a held lock from a
# missing binary, and the latter would silently disable the watchdog for good.
STEP='LOCK'
command -v flock >/dev/null || { error "flock not found; refusing to run unserialised."; exit 1; }

# Take the lock or exit quietly -- an overlapping run is still restarting containers.
exec 9>"$LOCKFILE"
flock -n 9 || exit 0

# Docker not answering yet, as while it starts at boot: nothing to look at. An engine that stays
# down is the service and container alerts' to report.
STEP='DOCKER'
docker info >/dev/null 2>&1 || exit 0

mapfile -t STALE < <(stale_binds)
(( ${#STALE[@]} )) || exit 0

STEP='RESTART'
mkdir -p "$RESTARTED"
FAILED=0
RESTARTED_NOW=()
mapfile -t NAMES < <(printf '%s\n' "${STALE[@]}" | cut -f 1 | sort -u)
for name in "${NAMES[@]}"; do
  # Restarted within the cooldown: its [ERROR] has paged already.
  if [[ -n "$(find "$RESTARTED/$name" -mmin "-$COOLDOWN_MIN" 2>/dev/null || true)" ]]; then continue; fi
  error "$name sees the empty folder under $(binds_of "$name" "${STALE[@]}") instead of the disk; restarting it."
  touch "$RESTARTED/$name"
  if run_logged RESTART docker restart "$name"; then
    RESTARTED_NOW+=("$name")
  else
    error "$name could not be restarted (see the [RESTART] lines); it still sees the empty folder."
    FAILED=1
  fi
done

# A restart binds the folders anew. When it moved a container that squid.conf names, the
# Squid watchdog's drift check restarts Squid, as after any container restart.
if (( ${#RESTARTED_NOW[@]} )); then
  mapfile -t STALE < <(stale_binds)
  for name in "${RESTARTED_NOW[@]}"; do
    left="$(binds_of "$name" "${STALE[@]}")"
    if [[ -n "$left" ]]; then
      error "$name still sees the empty folder under $left after a restart; it is tried again in ${COOLDOWN_MIN} minutes."
      FAILED=1
    else
      success "$name restarted; it sees the disk again."
    fi
  done
fi
exit "$FAILED"
