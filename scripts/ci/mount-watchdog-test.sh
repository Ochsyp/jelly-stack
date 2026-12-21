#!/bin/bash

# -------------------------------------------------------
# Mount watchdog harness
#
# Runs host/mount-watchdog.sh from a copy whose fixed paths point into a scratch folder, against
# a stub docker and made-up mount tables for the host and three containers. A container whose
# bind of a data mount shows another filesystem than the host's is restarted once, with an
# [ERROR]; everything else stays silent. Also checks that docker-waits-for-mounts.service makes
# Docker wait for the same three mounts without needing them, and that cron runs the watchdog
# under the update lock. Needs no root and no Docker. Exits 1 on a failed check.
#
#   bash scripts/ci/mount-watchdog-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT

FAILURES=0
CASE='setup'
CASE_OK=1
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }
begin() { CASE="$1"; CASE_OK=1; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; fi; }

SCRIPT="$ROOT/host/mount-watchdog.sh"
UNIT="$ROOT/host/docker-waits-for-mounts.service"
CRON="$ROOT/host/cron.d/jelly-stack"

# The copy: log, lock, cooldown, transaction and the kernel's mount tables in the scratch folder.
# Each fixed line is matched whole, so a changed one fails here instead of reaching the host.
mkdir -p "$S/bin" "$S/log" "$S/run" "$S/state"
if [[ -f "$SCRIPT" ]]; then
  sed -e "s|^LOGFILE=\"/var/log/|LOGFILE=\"$S/log/|" \
      -e "s|^RESTARTED=\"/run/|RESTARTED=\"$S/run/|" \
      -e "s|^LOCKFILE=\"/run/|LOCKFILE=\"$S/run/|" \
      -e "s|^TRANSACTION=\"/var/lib/jelly-stack/transaction\"\$|TRANSACTION=\"$S/state/transaction\"|" \
      -e "s|^PROC=\"/proc\"\$|PROC=\"$S/proc\"|" \
      -e "s|^PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\\\$PATH\$|PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH|" \
      "$SCRIPT" > "$S/watchdog.sh"
  # The stubs come first also where /usr/sbin is /usr/bin, as on systems with merged sbin.
  for line in "LOGFILE=\"$S/log/mount-watchdog.log\"" "RESTARTED=\"$S/run/mount-watchdog.restarted\"" \
              "LOCKFILE=\"$S/run/mount-watchdog.lock\"" "TRANSACTION=\"$S/state/transaction\"" \
              "PROC=\"$S/proc\"" "PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH"; do
    grep -qxF -- "$line" "$S/watchdog.sh" || fail "host/mount-watchdog.sh has no line to point at the scratch folder: ${line%%=*}"
  done
else
  fail 'host/mount-watchdog.sh does not exist'
fi
LOG="$S/log/mount-watchdog.log"

# docker: logs every call. info fails while $S/docker-down exists; ps -q lists $S/ps; inspect
# prints each container's "/name<TAB>pid<TAB>source<TAB>destination" lines from $S/inspect/ID,
# as the watchdog's template does. restart NAME puts the container's mount table from
# $S/fresh/NAME in place, when there is one, and fails while $S/restart-fails exists.
cat > "$S/bin/docker" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$S/docker.log"
case "\$1" in
  info) [[ ! -e "$S/docker-down" ]] ;;
  ps) cat "$S/ps" ;;
  inspect)
    shift
    while [[ "\${1:-}" == -* ]]; do shift 2; done
    for id in "\$@"; do cat "$S/inspect/\$id"; echo; done ;;
  restart)
    [[ ! -e "$S/restart-fails" ]] || { echo "Error response from daemon: cannot restart \$2" >&2; exit 1; }
    pid="\$(grep -h "^/\$2	" "$S"/inspect/* | head -n 1 | cut -f 2)"
    if [[ -f "$S/fresh/\$2" ]]; then cp "$S/fresh/\$2" "$S/proc/\$pid/mountinfo"; fi
    echo "\$2" ;;
  *) exit 1 ;;
esac
EOF
# flock: logs every call, so a case can tell the stub ran and not the real one.
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 0\n' "$S/flock.log" > "$S/bin/flock"
chmod +x "$S/bin/docker" "$S/bin/flock"

# The host: the system disk at /, the USB disk and the two loop images on their mount points.
HOST_ROOT='22 1 259:2 / / rw,noatime shared:1 - ext4 /dev/nvme0n1p2 rw'
HOST_MEDIA='30 22 8:1 / /mnt/media rw,noatime shared:20 - ext4 /dev/sda1 rw'
HOST_DOWNLOADS='31 22 7:0 / /mnt/downloads rw,relatime shared:21 - ext4 /dev/loop0 rw'
HOST_CONFIG='32 22 7:1 / /mnt/jellyfin-config rw,relatime shared:22 - ext4 /dev/loop1 rw'

# Three containers, as in the stack: jellyfin binds the config image and the whole media disk,
# sonarr the downloads image and the media disk below it, youtube a folder on the media disk.
# Each also binds a file from the system disk, and jellyfin a file whose device differs from the
# host's, which is no data mount and must be left alone.
inspect_lines() {
  case "$1" in
    jellyfin) printf '/jellyfin\t101\t/mnt/jellyfin-config\t/config\n/jellyfin\t101\t/mnt/media\t/media\n'
              printf '/jellyfin\t101\t/srv/jelly-stack/jellyfin/network.xml\t/config/network.xml\n'
              printf '/jellyfin\t101\t/etc/localtime\t/etc/localtime\n' ;;
    sonarr)   printf '/sonarr\t102\t/mnt/downloads\t/data\n/sonarr\t102\t/mnt/media\t/data/media\n'
              printf '/sonarr\t102\t/srv/jelly-stack/sonarr\t/config\n' ;;
    youtube)  printf '/youtube\t103\t/mnt/media/Videos\t/media\n/youtube\t103\t/srv/jelly-stack/youtube\t/config\n' ;;
  esac
}

# The container's mount table: each data bind on the disk, or on the system disk under the empty
# mount point when its name is in STALE.
mountinfo_of() {
  local name="$1" stale=" ${2:-} "
  dev() { if [[ "$stale" == *" $1 "* ]]; then echo '259:2'; else echo "$2"; fi; }
  root() { if [[ "$stale" == *" $1 "* ]]; then echo "$3"; else echo "$2"; fi; }
  echo '600 599 0:50 / / rw,relatime - overlay overlay rw'
  case "$name" in
    jellyfin)
      echo "610 600 $(dev config 7:1) $(root config / /mnt/jellyfin-config) /config rw,relatime - ext4 /dev/x rw"
      echo '611 610 259:2 /srv/jelly-stack/jellyfin/network.xml /config/network.xml rw - ext4 /dev/nvme0n1p2 rw'
      echo "612 600 $(dev media 8:1) $(root media / /mnt/media) /media rw,noatime - ext4 /dev/x rw"
      echo '613 612 0:61 / /media/.image-backup ro,relatime - tmpfs tmpfs ro'
      echo '614 600 0:99 /etc/localtime /etc/localtime ro - ext4 /dev/other rw' ;;
    sonarr)
      echo "620 600 $(dev downloads 7:0) $(root downloads / /mnt/downloads) /data rw,relatime - ext4 /dev/x rw"
      echo "621 620 $(dev media 8:1) $(root media / /mnt/media) /data/media rw,noatime - ext4 /dev/x rw"
      echo '622 621 0:62 / /data/media/.image-backup ro,relatime - tmpfs tmpfs ro'
      echo '623 600 259:2 /srv/jelly-stack/sonarr /config rw - ext4 /dev/nvme0n1p2 rw' ;;
    youtube)
      echo "630 600 $(dev media 8:1) $(root media /Videos /mnt/media/Videos) /media rw,noatime - ext4 /dev/x rw"
      echo '631 600 259:2 /srv/jelly-stack/youtube /config rw - ext4 /dev/nvme0n1p2 rw' ;;
  esac
}

# Set the scene: HOST is "all" or the mount points the host lacks ("no-media"); each further
# argument is NAME:STALE-MOUNTS, for example jellyfin:media,config. A container whose fresh table
# is kept in $S/fresh comes back healthy from a restart; FRESH=no keeps the stale one.
scene() {
  local host="$1" spec name stale pid
  shift
  rm -rf -- "${S:?}/proc" "$S/inspect" "$S/fresh" "${S:?}/run"/* "${S:?}/log"/* "$S/docker.log" "$S/ps" \
            "$S/docker-down" "$S/restart-fails" "$S/state/transaction"
  mkdir -p "$S/proc/1" "$S/inspect" "$S/fresh"
  { echo "$HOST_ROOT"
    [[ "$host" == *no-media* ]] || echo "$HOST_MEDIA"
    echo "$HOST_DOWNLOADS"
    echo "$HOST_CONFIG"; } > "$S/proc/1/mountinfo"
  : > "$S/ps"
  for spec in "$@"; do
    name="${spec%%:*}"
    stale="${spec#*:}"; [[ "$spec" == *:* ]] || stale=''
    case "$name" in jellyfin) pid=101 ;; sonarr) pid=102 ;; youtube) pid=103 ;; esac
    mkdir -p "$S/proc/$pid"
    mountinfo_of "$name" "${stale//,/ }" > "$S/proc/$pid/mountinfo"
    if [[ "${FRESH:-yes}" == yes ]]; then mountinfo_of "$name" > "$S/fresh/$name"; fi
    inspect_lines "$name" > "$S/inspect/id-$name"
    echo "id-$name" >> "$S/ps"
  done
}

# Run the copy once; RC gets its exit status.
run() {
  PATH="$S/bin:$PATH" timeout 60 bash "$S/watchdog.sh" > "$S/out" 2>&1
  RC=$?
}

restarts() { grep -c '^restart ' "$S/docker.log" 2>/dev/null || true; }
restarted() { grep -qx "restart $1" "$S/docker.log" 2>/dev/null; }
errors() { grep -c '^\[ERROR\]' "$LOG" 2>/dev/null || true; }
expect_rc() { [[ "$RC" == "$1" ]] || fail "exit status $RC, expected $1; output: $(tr '\n' '|' < "$S/out")"; }
expect_silent() { [[ ! -s "$LOG" ]] || fail "it logged: $(head -n 1 "$LOG")"; }

begin 'every bind sees its disk: no restart, nothing logged'
scene all jellyfin sonarr youtube
run
expect_rc 0
[[ "$(restarts)" == 0 ]] || fail "it restarted $(restarts) container(s)"
[[ -s "$S/flock.log" ]] || fail 'the flock stub never ran, so the real one did'
expect_silent
end

begin 'a container started before the media disk is restarted, with an [ERROR]'
scene all jellyfin:media sonarr youtube
run
expect_rc 0
restarted jellyfin || fail 'jellyfin was not restarted'
[[ "$(restarts)" == 1 ]] || fail "$(restarts) restarts, expected 1"
grep -qE '^\[ERROR\] +\[[^]]+\] jellyfin .*/mnt/media.*/media' "$LOG" 2>/dev/null || fail 'no [ERROR] naming jellyfin, /mnt/media and /media'
grep -qE '^\[INFO\] +\[[^]]+\] jellyfin .*sees the disk' "$LOG" 2>/dev/null || fail 'no line that jellyfin sees the disk again'
[[ "$(errors)" == 1 ]] || fail "$(errors) [ERROR] lines, expected 1"
end

begin 'a bind of a folder on the disk is checked too'
scene all jellyfin sonarr youtube:media
run
expect_rc 0
restarted youtube || fail 'youtube was not restarted'
[[ "$(restarts)" == 1 ]] || fail "$(restarts) restarts, expected 1"
end

begin 'a loop image mounted late: the container is restarted'
scene all jellyfin sonarr:downloads youtube
run
expect_rc 0
restarted sonarr || fail 'sonarr was not restarted'
grep -qE '^\[ERROR\] .* sonarr .*/mnt/downloads' "$LOG" 2>/dev/null || fail 'no [ERROR] naming sonarr and /mnt/downloads'
[[ "$(restarts)" == 1 ]] || fail "$(restarts) restarts, expected 1"
end

begin 'several stale binds: one restart and one [ERROR] per container'
scene all jellyfin:media,config sonarr:downloads,media youtube
run
expect_rc 0
restarted jellyfin || fail 'jellyfin was not restarted'
restarted sonarr || fail 'sonarr was not restarted'
[[ "$(restarts)" == 2 ]] || fail "$(restarts) restarts, expected 2"
[[ "$(errors)" == 2 ]] || fail "$(errors) [ERROR] lines, expected 2"
grep -qE '^\[ERROR\] .* jellyfin .*/mnt/jellyfin-config.*/mnt/media|^\[ERROR\] .* jellyfin .*/mnt/media.*/mnt/jellyfin-config' "$LOG" 2>/dev/null \
  || fail 'the [ERROR] for jellyfin does not name both mounts'
end

begin 'a disk that is not mounted: nothing to restart for, nothing logged'
scene no-media jellyfin:media sonarr youtube:media
run
expect_rc 0
[[ "$(restarts)" == 0 ]] || fail "it restarted $(restarts) container(s)"
expect_silent
end

begin 'a bind outside the data mounts is left alone'
scene all jellyfin sonarr youtube
sed -i 's|^611 610 259:2 |611 610 0:98 |' "$S/proc/101/mountinfo"
run
expect_rc 0
[[ "$(restarts)" == 0 ]] || fail "it restarted $(restarts) container(s)"
expect_silent
end

begin 'a restart that does not help is an [ERROR], and is not repeated within the cooldown'
FRESH=no scene all jellyfin:media sonarr youtube
run
expect_rc 1
[[ "$(restarts)" == 1 ]] || fail "$(restarts) restarts, expected 1"
grep -qE '^\[ERROR\] .* jellyfin .*still' "$LOG" 2>/dev/null || fail 'no [ERROR] that jellyfin still sees the empty folder'
rm -f -- "$S/docker.log" "$LOG"
run
expect_rc 0
[[ "$(restarts)" == 0 ]] || fail 'it restarted jellyfin again within the cooldown'
expect_silent
end

begin 'after the cooldown the container is restarted again'
FRESH=no scene all jellyfin:media
run
rm -f -- "$S/docker.log" "$LOG"
touch -d '31 minutes ago' "$S/run/mount-watchdog.restarted/jellyfin" 2>/dev/null || fail 'no cooldown file for jellyfin'
run
restarted jellyfin || fail 'jellyfin was not restarted after the cooldown'
end

begin 'a failed restart is an [ERROR] and exit 1'
scene all jellyfin:media
touch "$S/restart-fails"
run
expect_rc 1
grep -qE '^\[ERROR\] .* jellyfin .*could not' "$LOG" 2>/dev/null || fail 'no [ERROR] that jellyfin could not be restarted'
end

begin 'Docker does not answer: silent, no container looked at'
scene all jellyfin:media
touch "$S/docker-down"
run
expect_rc 0
! grep -q '^ps' "$S/docker.log" 2>/dev/null || fail 'it listed containers anyway'
expect_silent
end

begin 'an unfinished install of a release: silent, Docker never called'
scene all jellyfin:media
printf 'version=1.1.0\nwas=1.0.0\n' > "$S/state/transaction"
run
expect_rc 0
[[ ! -s "$S/docker.log" ]] || fail "it called Docker: $(head -n 1 "$S/docker.log")"
expect_silent
end

begin 'no containers running: silent'
scene all
run
expect_rc 0
expect_silent
end

# The unit: Docker waits for each data mount the watchdog knows, and starts without one.
begin 'docker-waits-for-mounts.service orders Docker after the three data mounts'
if [[ -f "$UNIT" ]]; then
  mapfile -t MOUNTS < <(sed -n 's/^MOUNTS=(\(.*\))$/\1/p' "$SCRIPT" 2>/dev/null | tr ' ' '\n')
  (( ${#MOUNTS[@]} == 3 )) || fail "host/mount-watchdog.sh names ${#MOUNTS[@]} data mounts, expected 3"
  # systemd-escape --path --suffix=mount, for these names: / becomes -, - becomes \x2d.
  want="$(for m in "${MOUNTS[@]}"; do m="${m#/}"; m="${m//-/\\x2d}"; printf '%s.mount\n' "${m//\//-}"; done | sort)"
  for key in Wants After; do
    have="$(sed -n "s/^$key=//p" "$UNIT" | tr ' ' '\n' | grep -v '^$' | sort)"
    [[ "$have" == "$want" ]] || fail "$key= names $(echo $have), expected $(echo $want)"
  done
  grep -qx 'Before=docker.service' "$UNIT" || fail 'no Before=docker.service'
  grep -qx 'WantedBy=docker.service' "$UNIT" || fail 'no WantedBy=docker.service'
  ! grep -qE '^(Requires|Requisite|BindsTo|RequiresMountsFor|PartOf)=' "$UNIT" \
    || fail 'it makes a mount a hard need, so Docker would not start without a disk'
  grep -qx 'Type=oneshot' "$UNIT" && grep -qx 'RemainAfterExit=yes' "$UNIT" \
    || fail 'not a oneshot that stays active, so a Docker restart would wait again or stop it'
else
  fail 'host/docker-waits-for-mounts.service does not exist'
fi
end

begin 'cron runs the watchdog under the update lock, and alerts watch the same mounts'
grep -qE '^[^#].* root flock -n /var/lock/jelly-stack-docker\.lock /srv/jelly-stack/host/mount-watchdog\.sh$' "$CRON" \
  || fail 'no cron line runs /srv/jelly-stack/host/mount-watchdog.sh with flock -n on the update lock'
for m in "${MOUNTS[@]:-}"; do
  [[ -n "$m" ]] || continue
  grep -qF "mountpoint=\"$m\"" "$ROOT/grafana/provisioning/alerting/rules.yaml" \
    || fail "jelly-stack-mount-missing does not watch $m"
done
end

echo
if (( FAILURES )); then
  echo "$FAILURES mount watchdog check(s) failed."
  exit 1
fi
echo 'All mount watchdog checks passed.'
