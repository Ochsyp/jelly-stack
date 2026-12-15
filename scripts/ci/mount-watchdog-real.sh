#!/bin/bash

# -------------------------------------------------------
# Mount watchdog on real Docker
#
# Runs host/mount-watchdog.sh against a real container whose bind went stale: the container
# starts on a scratch folder, then a tmpfs is mounted there, as when a disk mounts after Docker
# started. The watchdog must find it through the real `docker inspect` and the kernel's mount
# tables, restart that container once with an [ERROR], and stay silent on the next run.
# mount-watchdog-test.sh covers the logic against a stub; this vouches for the real interfaces.
# For CI: needs root and Docker, and pulls one image. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" bash scripts/ci/mount-watchdog-real.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/host/mount-watchdog.sh"
# The Debian 12 image the updater job already pins, so the check adds no image of its own.
IMAGE='debian:12@sha256:268fb24c39bca92d326dd83ea3abebe4a3f7751c804ffef23bb6d857dd343ff8'

FAILURES=0
CASE='setup'
CASE_OK=1
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }
begin() { CASE="$1"; CASE_OK=1; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; fi; }
finish() {
  echo
  if (( FAILURES )); then echo "$FAILURES mount watchdog check(s) on real Docker failed."; exit 1; fi
  echo 'All mount watchdog checks on real Docker passed.'
  exit 0
}

if (( EUID != 0 )); then echo 'FAIL  setup: needs root, to mount a tmpfs and read the containers'"'"' mount tables'; exit 1; fi

S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
STALE_C="wd-stale-$$"
OTHER_C="wd-other-$$"
# The tmpfs comes off before the folder goes, so the delete never reaches below it.
cleanup() {
  docker rm -f "$STALE_C" "$OTHER_C" >/dev/null 2>&1
  if mountpoint -q "$S/data"; then umount "$S/data"; fi
  if ! mountpoint -q "$S/data"; then rm -rf -- "$S"; fi
}
trap cleanup EXIT
mkdir -p "$S/data" "$S/other" "$S/log" "$S/run" "$S/state"

# =======================================================
#                       THE COPY
# =======================================================
# Log, lock, cooldown and transaction in the scratch folder, and the scratch data folder as the
# only data mount. PROC stays /proc: the kernel's real tables are the point.

sed -e "s|^LOGFILE=\"/var/log/|LOGFILE=\"$S/log/|" \
    -e "s|^RESTARTED=\"/run/|RESTARTED=\"$S/run/|" \
    -e "s|^LOCKFILE=\"/run/|LOCKFILE=\"$S/run/|" \
    -e "s|^TRANSACTION=\"/var/lib/jelly-stack/transaction\"\$|TRANSACTION=\"$S/state/transaction\"|" \
    -e "s|^MOUNTS=(.*)\$|MOUNTS=(\"$S/data\")|" \
    "$SCRIPT" > "$S/watchdog.sh"
for line in "LOGFILE=\"$S/log/mount-watchdog.log\"" "RESTARTED=\"$S/run/mount-watchdog.restarted\"" \
            "LOCKFILE=\"$S/run/mount-watchdog.lock\"" "TRANSACTION=\"$S/state/transaction\"" \
            "MOUNTS=(\"$S/data\")" 'PROC="/proc"'; do
  grep -qxF -- "$line" "$S/watchdog.sh" || fail "host/mount-watchdog.sh has no line to point at the scratch folder: ${line%%=*}"
done
LOG="$S/log/mount-watchdog.log"
# PROOF ONLY, removed before merge: WATCHDOG_BREAK=pid|device breaks the copy, so every check
# that depends on it must fail.
if [[ -n "${WATCHDOG_BREAK:-}" ]]; then
  w="$(<"$S/watchdog.sh")"
  case "$WATCHDOG_BREAK" in
    pid) b="${w//'{{$p}}'/'{{"0"}}'}" ;;
    device) b="${w//'"$(holding_dev "$PROC/1/mountinfo" "$src")"'/'"$have"'}" ;;
    *) b="$w" ;;
  esac
  [[ "$b" != "$w" ]] || { echo "BREAK $WATCHDOG_BREAK did not apply"; exit 2; }
  printf '%s\n' "$b" > "$S/watchdog.sh"
  echo "BREAK $WATCHDOG_BREAK applied"
fi
INSPECT="$(sed -n "s/^INSPECT='\(.*\)'\$/\1/p" "$S/watchdog.sh")"
[[ -n "$INSPECT" ]] || fail 'host/mount-watchdog.sh has no INSPECT line'
(( FAILURES == 0 )) || finish

# =======================================================
#                       THE SCENE
# =======================================================
# --init, so a restart stops `sleep` at once instead of after Docker's 10 s grace.

for c in "$STALE_C:$S/data:/data" "$OTHER_C:$S/other:/other"; do
  IFS=: read -r name src dst <<< "$c"
  docker run -d --init --name "$name" -v "$src:$dst" "$IMAGE" sleep infinity >/dev/null \
    || { fail "docker run $name"; finish; }
done
mount -t tmpfs -o size=1m jelly-ci "$S/data" || { fail 'mount the tmpfs'; finish; }
echo disk > "$S/data/probe"

started() { docker inspect -f '{{.State.StartedAt}}' "$1"; }
pid_of() { docker inspect -f '{{.State.Pid}}' "$1"; }
# The device of the mount exactly at $2 in mount table $1.
dev_at() { awk -v m="$2" '$5 == m { d = $3 } END { print d }' "$1"; }

# =======================================================
#                       THE CHECKS
# =======================================================

begin "the query prints the line the watchdog parses"
pid="$(pid_of "$STALE_C")"
got="$(docker inspect -f "$INSPECT" "$STALE_C")"
want="$(printf '/%s\t%s\t%s\t%s' "$STALE_C" "$pid" "$S/data" /data)"
[[ "$got" == "$want" ]] || fail "got '${got//$'\t'/<TAB>}', want '${want//$'\t'/<TAB>}'"
end

begin "before: the container sees another device than the host's tmpfs"
inside="$(dev_at "/proc/$pid/mountinfo" /data)"
host="$(dev_at /proc/1/mountinfo "$S/data")"
[[ -n "$inside" && -n "$host" && "$inside" != "$host" ]] || fail "container $inside, host $host"
end

stale_before="$(started "$STALE_C")"
other_before="$(started "$OTHER_C")"

begin "first run: one [ERROR], and only the stale container restarted"
bash "$S/watchdog.sh" >/dev/null 2>&1; rc=$?
(( rc == 0 )) || fail "exit $rc"
errors="$(grep -c '^\[ERROR\]' "$LOG" 2>/dev/null)"
[[ "$errors" == 1 ]] || fail "$errors [ERROR] lines"
grep -qF "$STALE_C sees the empty folder under $S/data at /data instead of the disk; restarting it." "$LOG" \
  || fail 'no [ERROR] naming the container and its bind'
grep -qF "$STALE_C restarted; it sees the disk again." "$LOG" || fail 'no line that the restart healed it'
[[ "$(started "$STALE_C")" != "$stale_before" ]] || fail "$STALE_C was not restarted"
[[ "$(started "$OTHER_C")" == "$other_before" ]] || fail "$OTHER_C was restarted"
end

begin "after: the container sees the tmpfs"
[[ "$(docker exec "$STALE_C" cat /data/probe 2>/dev/null)" == disk ]] || fail '/data does not show the host'"'"'s file'
end

begin "second run: silent"
lines="$(wc -l < "$LOG")"
bash "$S/watchdog.sh" >/dev/null 2>&1; rc=$?
(( rc == 0 )) || fail "exit $rc"
[[ "$(wc -l < "$LOG")" == "$lines" ]] || fail "it logged: $(tail -n +$(( lines + 1 )) "$LOG")"
end

finish
