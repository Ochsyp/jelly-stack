#!/bin/bash

# -------------------------------------------------------
# Cross-file consistency check
#
# Values that several files hard-code must agree with .env.example, the one place
# they are documented. The files cron and systemd run must be in a form they accept,
# every host log must reach Loki, and each alert rule's error state must fit its mute.
# Prints one line per mismatch and exits 1 if there is any. Runs in Git Bash on the
# workstation and in CI; reads only tracked files, apart from the samples its
# self-tests write to a scratch folder.
# -------------------------------------------------------

set -euo pipefail

# The repo root, whatever directory this is started from.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAILED=0
CHECKS=0

# Sample files for the self-tests below, which prove that a check can fail.
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
NL=$'\n'

# Report one mismatch and mark the run as failed.
fail() {
  echo "MISMATCH: $*"
  FAILED=1
}

# Compare two values under a label. An empty side is a failure in its own right,
# so a pattern that stops matching cannot pass by comparing nothing with nothing.
expect_equal() {
  local label="$1" got="$2" want="$3"
  CHECKS=$(( CHECKS + 1 ))
  if [[ -z "$got" || -z "$want" ]]; then
    fail "$label: empty value (got '$got', expected '$want')"
  elif [[ "$got" != "$want" ]]; then
    fail "$label: '$got', expected '$want'"
  fi
}

# Print KEY's value from .env.example, parsed the way the host scripts parse .env.
env_value() {
  sed -n "s/^$1=//p" .env.example | tail -n1
}

# True when IPv4 address $1 lies inside CIDR $2. False for a malformed argument,
# so an empty or broken value never matches everything.
ip_in_cidr() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && "$2" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || return 1
  local ip="$1" net="${2%/*}" bits="${2#*/}"
  local a b c d n1 n2 n3 n4
  IFS=. read -r a b c d <<< "$ip"
  IFS=. read -r n1 n2 n3 n4 <<< "$net"
  local mask=$(( bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
  (( ((a << 24 | b << 16 | c << 8 | d) & mask) == ((n1 << 24 | n2 << 16 | n3 << 8 | n4) & mask) ))
}

SUBNET_SERVICES="$(env_value SUBNET_SERVICES)"
SUBNET_LAN="$(env_value SUBNET_LAN)"

# Squid's localnet ACL names the services subnet literally.
expect_equal "squid/squid.conf localnet" \
  "$(sed -n 's/^acl localnet src //p' squid/squid.conf)" "$SUBNET_SERVICES"

# mutetimes.yaml writes the nightly window in the zone .env.example documents as TZ.
# Cron fires in the Pi's own system zone, which no file here records, so the host
# timezone has to be set to the same value.
expect_equal "mutetimes.yaml location" \
  "$(sed -n "s/^ *location: *'\(.*\)'.*/\1/p" grafana/provisioning/alerting/mutetimes.yaml)" \
  "$(env_value TZ)"

# Compose service keys sit at two spaces, a service's network keys at six, and
# ipv4_address directly under the network it pins.
SERVICE_KEY='^  [A-Za-z0-9][A-Za-z0-9_.-]*:$'

# Every static address must sit inside the fixed subnet of the network it is pinned on.
PINNED=0
while read -r service net addr; do
  PINNED=$(( PINNED + 1 ))
  CHECKS=$(( CHECKS + 1 ))
  case "$net" in
    proxy_lan) cidr="$SUBNET_LAN" ;;
    jelly_internal) cidr="$SUBNET_SERVICES" ;;
    *) fail "docker-compose.yml $service pins $addr on $net, which has no subnet in .env.example"; continue ;;
  esac
  ip_in_cidr "$addr" "$cidr" || fail "docker-compose.yml $service ipv4_address $addr is outside $net ($cidr)"
done < <(awk -v svc_re="$SERVICE_KEY" '
  $0 ~ svc_re { svc = $1; sub(":", "", svc) }
  /^      [A-Za-z0-9_.-]+:$/ { net = $1; sub(":", "", net) }
  /ipv4_address:/ { print svc, net, $2 }' docker-compose.yml)
(( PINNED )) || fail "docker-compose.yml: no ipv4_address found; the pattern no longer matches the file"

# The `dns:` entries that name a stack address must name Pi-hole's static one.
PIHOLE_ADDR="$(awk -v svc_re="$SERVICE_KEY" '
  $0 ~ svc_re { svc = $1 }
  svc == "pihole:" && /ipv4_address:/ { print $2 }' docker-compose.yml)"
DNS_SEEN=0
while read -r addr; do
  addr="${addr//[\"\']/}"
  ip_in_cidr "$addr" "$SUBNET_LAN" || ip_in_cidr "$addr" "$SUBNET_SERVICES" || continue
  DNS_SEEN=$(( DNS_SEEN + 1 ))
  expect_equal "docker-compose.yml dns entry" "$addr" "$PIHOLE_ADDR"
done < <(awk '/^    dns:/ { f = 1; next } f && /^      - / { print $2; next } { f = 0 }' docker-compose.yml)
(( DNS_SEEN )) || fail "docker-compose.yml: no dns entry names a stack address; the pattern no longer matches the file"

# Every service that mounts the whole media disk lays an empty read-only tmpfs over
# image-backup's folder -- see jellyfin in docker-compose.yml. CI's configs job checks that on
# the model `docker compose config` builds (scripts/ci/check-image-mask.py). Here: the cron job
# must write the image into exactly that folder, since anywhere else on the media disk Jellyfin,
# which runs as root, reads it and its weekly copies past their root-only mode; and that check
# must look for the same folder, or it passes on nothing. Every uncommented line in a tracked
# cron file that names image-backup counts, whatever path or wrapper runs it, so a second one
# fails too.
mapfile -t CRON_FILES < <(git ls-files -- 'host/cron.d/*')
IMAGE_DIR="$(env_value DOCKERSTORAGEDIR)/media/.image-backup"
IMAGE_PATH="$(cat "${CRON_FILES[@]}" /dev/null | awk '!/^[[:space:]]*#/ && /image-backup/ { print $NF }')" || true
expect_equal "host/cron.d image-backup folder" "${IMAGE_PATH%/*}" "$IMAGE_DIR"
expect_equal "scripts/ci/check-image-mask.py FOLDER" \
  "$(sed -n 's/^FOLDER = "\(.*\)"$/\1/p' scripts/ci/check-image-mask.py)" "$IMAGE_DIR"

# jelly-stack-backup-stale counts only image-backup's own success line. Its regex keeps to the
# syntax RE2 (Loki) and POSIX ERE (bash) share, so it is tried here on that line and on lines
# that merely contain the words.
STALE_RE="$(sed -n 's/.*script="image-backup"} |= "Backup finished successfully" |~ `\([^`]*\)` \[26h\].*/\1/p' grafana/provisioning/alerting/rules.yaml)"
CHECKS=$(( CHECKS + 1 ))
if [[ -z "$STALE_RE" ]]; then
  fail "rules.yaml jelly-stack-backup-stale: no anchored success regex; the pattern no longer matches the file"
else
  [[ '[INFO]  [2000-01-01 03:00:00] Backup finished successfully' =~ $STALE_RE ]] \
    || fail "rules.yaml jelly-stack-backup-stale: the regex misses image-backup's success line"
  for line in '[INFO]  [2000-01-01 03:00:00] [RSYNC] home/Backup finished successfully' \
              '[INFO]  [2000-01-01 03:00:00] [RSYNC] [INFO]  [2000-01-01 03:00:00] Backup finished successfully' \
              '[ERROR] [2000-01-01 03:00:00] Backup finished successfully' \
              '[INFO]  [2000-01-01 03:00:00] Backup finished successfully, or not'; do
    [[ ! "$line" =~ $STALE_RE ]] || fail "rules.yaml jelly-stack-backup-stale: the regex also matches '$line'"
  done
fi

# jelly-stack-release-check-stale counts only the updater's own completion line, the same way: its
# regex must match the line host/update-release.sh writes and no line that merely holds the words.
RELEASE_RE="$(sed -n 's/.*script="update-release"} |= "Release check complete" |~ `\([^`]*\)` \[50h\].*/\1/p' grafana/provisioning/alerting/rules.yaml)"
CHECKS=$(( CHECKS + 2 ))
grep -q '^  success "Release check complete: ' host/update-release.sh \
  || fail "host/update-release.sh no longer writes the completion line jelly-stack-release-check-stale counts"
if [[ -z "$RELEASE_RE" ]]; then
  fail "rules.yaml jelly-stack-release-check-stale: no anchored completion regex; the pattern no longer matches the file"
else
  [[ '[INFO]  [2000-01-01 04:57:00] Release check complete: jelly-stack v1.0.0 installed.' =~ $RELEASE_RE ]] \
    || fail "rules.yaml jelly-stack-release-check-stale: the regex misses the updater's completion line"
  for line in '[INFO]  [2000-01-01 04:57:00] [FETCH] Release check complete: x' \
              '[INFO]  [2000-01-01 04:57:00] [FETCH] [INFO]  [2000-01-01 04:57:00] Release check complete: x' \
              '[ERROR] [2000-01-01 04:57:00] Release check complete: jelly-stack v1.0.0 installed.' \
              '[INFO]  [2000-01-01 04:57:00] jelly-stack: Release check complete: no'; do
    [[ ! "$line" =~ $RELEASE_RE ]] || fail "rules.yaml jelly-stack-release-check-stale: the regex also matches '$line'"
  done
fi

# qBittorrent's WebUI port is hard-coded in the nginx vhost and the blackbox target list.
QBT_PORT="$(env_value QBITTORRENT_PORT)"
expect_equal "nginx/conf.d/qbittorrent.conf port" \
  "$(sed -n 's/.*proxy_pass http:\/\/$upstream_host:\([0-9]*\);.*/\1/p' nginx/conf.d/qbittorrent.conf)" "$QBT_PORT"
expect_equal "prometheus/prometheus.yml qbittorrent target port" \
  "$(sed -n 's/.*http:\/\/qbittorrent:\([0-9]*\).*/\1/p' prometheus/prometheus.yml)" "$QBT_PORT"

# -------------------------------------------------------
# What cron and systemd run, and where their logs go. Each check first runs on built-in bad
# samples and must find the fault there, so a pattern that stops matching cannot pass on nothing.
# Only tracked files count: an editor's backup copy in host/ never reaches the host.
# -------------------------------------------------------

# Count a self-test: $2 expected, $3 found.
selftest() {
  CHECKS=$(( CHECKS + 1 ))
  [[ "$3" == "$2" ]] || fail "self-test $1: got '$3', expected '$2'"
}

# Print a problem unless the file $2 (a path in this repository) is tracked with its executable
# bit: cron and systemd run it directly, so a lost bit stops the job. $1 names who runs it. A
# path git refuses, such as one that leaves the repository, counts as not tracked.
script_problem() {
  local who="$1" rel="$2" mode
  mode="$(git ls-files -s -- "$rel" 2>/dev/null | awk '{ print $1 }')" || mode=""
  if [[ -z "$mode" ]]; then
    echo "$who runs $rel, which is not tracked"
  elif [[ "$mode" != 100755 ]]; then
    echo "$who runs $rel, which is stored $mode, not 100755"
  fi
}

# Print one line per problem in the cron.d file $1. Debian's cron reads /etc/cron.d/NAME only
# when NAME holds nothing but letters, digits, - and _, and it ignores the whole file when the
# last line has no newline or a schedule is one it rejects. Each job names the user it runs as,
# and a % that no single backslash escapes turns into a newline that cuts the command there. A
# job that runs an installed copy in /usr/local/lib/jelly-stack/ needs the host/ script that
# names that path as its INSTALLED_COPY.
crond_problems() {
  local file="$1" name rel path
  name="$(basename "$file")"
  [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] \
    || echo "$name: cron skips a file whose name holds anything but letters, digits, - and _"
  [[ -s "$file" && -z "$(tail -c 1 "$file")" ]] \
    || echo "$name: empty, or no newline at the end, where cron ignores the whole file"
  awk -v name="$name" '
    # True when s is a number from lo to hi, or one of the names.
    function num(s, lo, hi, names) {
      if (s ~ /^[0-9]+$/) return s + 0 >= lo && s + 0 <= hi
      return names != "" && index(names, " " tolower(s) " ") > 0
    }
    # True when the schedule field f is a list of values, ranges and steps cron accepts for lo
    # to hi. A step needs * or a range before it, and a step of 0 is refused.
    function field_ok(f, lo, hi, names,    n, items, i, r, s, ab) {
      n = split(f, items, ",")
      for (i = 1; i <= n; i++) {
        r = items[i]; s = ""
        if (index(r, "/")) {
          s = substr(r, index(r, "/") + 1); r = substr(r, 1, index(r, "/") - 1)
          if (s !~ /^[0-9]+$/ || s + 0 == 0) return 0
        }
        if (r == "*") continue
        if (split(r, ab, "-") == 2) {
          if (!num(ab[1], lo, hi, names) || !num(ab[2], lo, hi, names)) return 0
          continue
        }
        if (s != "" || !num(r, lo, hi, names)) return 0
      }
      return n > 0
    }
    /^[[:space:]]*(#|$)/ { next }
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ { next }
    {
      head = ($1 ~ /^@/) ? 1 : 5
      if (NF < head + 2) { print name ":" FNR ": a job needs its schedule, the user root and a command"; next }
      if (head == 1 && $1 !~ /^@(reboot|yearly|annually|monthly|weekly|daily|midnight|hourly)$/ ||
          head == 5 && !(field_ok($1, 0, 59, "") && field_ok($2, 0, 23, "") && field_ok($3, 1, 31, "") &&
                         field_ok($4, 1, 12, " jan feb mar apr may jun jul aug sep oct nov dec ") &&
                         field_ok($5, 0, 7, " sun mon tue wed thu fri sat ")))
        print name ":" FNR ": a schedule cron rejects, and with it the whole file"
      if ($(head + 1) != "root") print name ":" FNR ": runs as " $(head + 1) ", not root"
      cmd = $0
      for (i = 0; i <= head; i++) sub(/^[[:space:]]*[^[:space:]]+/, "", cmd)
      # cron takes a backslash as escaping the next character only, so a % after an even run of
      # backslashes is still bare.
      if (cmd ~ /(^|[^\\])(\\\\)*%/) print name ":" FNR ": a bare % ends the command there; write \\%"
    }' "$file"
  while read -r rel; do
    script_problem "$name" "$rel"
  done < <(grep -v '^[[:space:]]*#' "$file" | grep -oE '/srv/jelly-stack/[A-Za-z0-9_./-]+\.sh' \
             | sed 's|^/srv/jelly-stack/||' | sort -u)
  while read -r path; do
    rel="host/${path##*/}"
    if [[ "$(sed -n 's/^INSTALLED_COPY="\(.*\)"$/\1/p' "$rel" 2>/dev/null)" != "$path" ]]; then
      echo "$name runs $path, but no $rel names it as its INSTALLED_COPY"
    else
      script_problem "$name" "$rel"
    fi
  done < <(grep -v '^[[:space:]]*#' "$file" | grep -oE '/usr/local/lib/jelly-stack/[A-Za-z0-9_.-]+' | sort -u)
}

# Write sample $1 with the content $2 and print how many problem lines crond_problems finds.
crond_count() {
  printf '%s' "$2" > "$SCRATCH/$1"
  crond_problems "$SCRATCH/$1" | wc -l | tr -d ' '
}

selftest "a cron.d name with a dot" 1 "$(crond_count jelly-stack.bak "0 3 * * * root /bin/true$NL")"
selftest "no newline at the end" 1 "$(crond_count no-newline "0 3 * * * root /bin/true")"
selftest "no user field" 1 "$(crond_count no-user "0 3 * * * /bin/true$NL")"
selftest "a user other than root" 1 "$(crond_count not-root "0 3 * * * nobody /bin/true$NL")"
selftest "schedules cron rejects" 4 "$(crond_count bad-schedule "0 3 * * 8 root /bin/true${NL}@rebot root /bin/true${NL}0 24 * * * root /bin/true${NL}5/10 * * * * root /bin/true${NL}")"
selftest "a bare %" 1 "$(crond_count bare-percent "*/5 * * * * root date +'%F'$NL")"
selftest "a % after two backslashes" 1 \
  "$(crond_count even-backslash "*/5 * * * * root date +'\\\\%F'$NL")"
selftest "a script that is not tracked" 1 \
  "$(crond_count missing-script "0 3 * * * root /srv/jelly-stack/host/no-such-script.sh$NL")"
selftest "a script outside the repository" 1 \
  "$(crond_count outside-script "0 3 * * * root /srv/jelly-stack/../elsewhere/run.sh$NL")"
selftest "a run file without its executable bit" 1 "$(script_problem sample README.md | wc -l | tr -d ' ')"
selftest "an installed copy no host script names" 1 \
  "$(crond_count bad-copy "57 4 * * * root /usr/local/lib/jelly-stack/update-relase.sh$NL")"
selftest "a good cron.d file" 0 "$(crond_count good-sample "# note${NL}${NL}SHELL=/bin/sh${NL}  MAILTO = \"\"${NL}@reboot root echo \\%${NL}1-5,30 0-23/2 * jan-dec mon-fri root /bin/true${NL}*/5 * * * * root /srv/jelly-stack/host/update-host.sh${NL}57 4 * * * root /usr/local/lib/jelly-stack/update-release.sh${NL}")"

# The cron jobs, installed as /etc/cron.d/jelly-stack, and the units' scripts.
CHECKS=$(( CHECKS + 1 ))
(( ${#CRON_FILES[@]} )) || fail "host/cron.d holds no tracked cron file"
for f in "${CRON_FILES[@]}"; do
  CHECKS=$(( CHECKS + 1 ))
  while read -r problem; do
    fail "host/cron.d/$problem"
  done < <(crond_problems "$f")
done

mapfile -t UNIT_FILES < <(git ls-files -- 'host/*.service')
UNIT_SCRIPTS=0
for unit in "${UNIT_FILES[@]}"; do
  while read -r rel; do
    UNIT_SCRIPTS=$(( UNIT_SCRIPTS + 1 ))
    CHECKS=$(( CHECKS + 1 ))
    problem="$(script_problem "$unit" "$rel")"
    [[ -z "$problem" ]] || fail "$problem"
  done < <(sed -n 's|^ExecStart=/srv/jelly-stack/\([^ ]*\.sh\).*|\1|p' "$unit")
done
(( UNIT_SCRIPTS )) || fail "host/*.service: no ExecStart runs a script here; the pattern no longer matches the files"

# Print "job script path" for each target of Promtail's jelly-stack-cron job in the config $1,
# whatever order its labels are in.
cron_targets() {
  awk 'function out() { if (path != "") print job, script, path; job = ""; script = ""; path = "" }
       /^  - job_name:/ { out(); injob = ($3 == "jelly-stack-cron"); next }
       injob && /^      - targets:/ { out() }
       injob && /^          job: / { job = $2 }
       injob && /^          script: / { script = $2 }
       injob && /^          __path__: / { path = $2 }
       END { out() }' "$1"
}

cat > "$SCRATCH/targets.yml" <<'EOF'
  - job_name: jelly-stack-cron
    static_configs:
      - targets:
          - localhost
        labels:
          __path__: /host-logs/a.log
          script: a
          job: jelly-stack-cron
      - targets:
          - localhost
        labels:
          script: b
          __path__: /host-logs/b.log
  - job_name: other
EOF
selftest "Promtail targets in any label order" "jelly-stack-cron a /host-logs/a.log| b /host-logs/b.log|" \
  "$(cron_targets "$SCRATCH/targets.yml" | tr '\n' '|')"

# Print a problem for each log ($2 and on) that the targets $1, as cron_targets prints them, do
# not ship under job jelly-stack-cron with a script label of the log's own name:
# jelly-stack-cron-error and the rules that select a script see a host log only that way.
log_problems() {
  local targets="$1" log name
  shift
  for log in "$@"; do
    name="${log##*/}"
    name="${name%.log}"
    grep -qxF "jelly-stack-cron $name /host-logs/$name.log" <<< "$targets" \
      || echo "$log: no Promtail target with job jelly-stack-cron, script $name and __path__ /host-logs/$name.log"
  done
}

selftest "host logs Promtail misses" 3 "$(log_problems "jelly-stack-cron a /host-logs/a.log${NL}jelly-stack-cron c /host-logs/other.log${NL}app-logs d /host-logs/d.log" \
  /var/log/a.log /var/log/b.log /var/log/c.log /var/log/d.log | wc -l | tr -d ' ')"

# Print a problem for each script ($1 and on) without exactly one LOGFILE line in the form
# LOGFILE="/var/log/<name>.log": any other form would keep its log out of the check below. A
# script that does not exist is script_problem's to report.
logfile_problems() {
  local f all readable
  for f in "$@"; do
    [[ -f "$f" ]] || continue
    all="$(grep -c '^[[:space:]]*LOGFILE=' "$f" || true)"
    readable="$(grep -c '^LOGFILE="/var/log/[A-Za-z0-9_.-]*\.log"$' "$f" || true)"
    [[ "$all" == 1 && "$readable" == 1 ]] \
      || echo "$f: name its log in one line, LOGFILE=\"/var/log/<name>.log\""
  done
}

printf 'LOGFILE=/var/log/unquoted.log\n' > "$SCRATCH/unquoted.sh"
printf "LOGFILE='/var/log/single-quoted.log'\n" > "$SCRATCH/single-quoted.sh"
printf 'readonly LOGFILE="/var/log/readonly.log"\n' > "$SCRATCH/readonly.sh"
printf 'echo "no log"\n' > "$SCRATCH/no-log.sh"
printf 'LOGFILE="/var/log/good.log"\n' > "$SCRATCH/good.sh"
selftest "LOGFILE lines this check cannot read" 4 "$(logfile_problems "$SCRATCH/unquoted.sh" \
  "$SCRATCH/single-quoted.sh" "$SCRATCH/readonly.sh" "$SCRATCH/no-log.sh" "$SCRATCH/good.sh" \
  | wc -l | tr -d ' ')"

# Every host script, and every script cron or a unit runs, names its log in that form; then
# every such log, and every log a cron job writes to, must be shipped.
TARGETS="$(cron_targets promtail/promtail-config.yml)"
mapfile -t LOG_SCRIPTS < <({ git ls-files -- 'host/*.sh'
                             cat "${CRON_FILES[@]}" "${UNIT_FILES[@]}" /dev/null | grep -v '^[[:space:]]*#' \
                               | grep -oE '/srv/jelly-stack/[A-Za-z0-9_./-]+\.sh' | sed 's|^/srv/jelly-stack/||'
                           } | sort -u)
CHECKS=$(( CHECKS + ${#LOG_SCRIPTS[@]} ))
while read -r problem; do
  [[ -z "$problem" ]] || fail "$problem"
done < <(logfile_problems "${LOG_SCRIPTS[@]}")
mapfile -t CRON_LOGS < <(cat "${CRON_FILES[@]}" /dev/null | grep -v '^[[:space:]]*#' \
                           | grep -oE '/var/log/[A-Za-z0-9_.-]+\.log' | sort -u)
CHECKS=$(( CHECKS + 1 ))
(( ${#CRON_LOGS[@]} )) || fail "host/cron.d: no job writes to a log; the pattern no longer matches the files"
mapfile -t HOST_LOGS < <({ for f in "${LOG_SCRIPTS[@]}"; do
                             [[ -f "$f" ]] && sed -n 's/^LOGFILE="\(\/var\/log\/[A-Za-z0-9_.-]*\.log\)"$/\1/p' "$f"
                           done
                           printf '%s\n' "${CRON_LOGS[@]}"; } | sort -u)
while read -r problem; do
  [[ -z "$problem" ]] || fail "$problem"
done < <(log_problems "$TARGETS" "${HOST_LOGS[@]}")
CHECKS=$(( CHECKS + ${#HOST_LOGS[@]} ))

# Print "uid script" for each script="..." that an alert rule in the rules file $1 selects.
rule_scripts() {
  awk '/^      - uid: / { uid = $3 }
       uid != "" && !/^[[:space:]]*#/ {
         line = $0
         while (match(line, /script="[^"]+"/)) {
           print uid, substr(line, RSTART + 8, RLENGTH - 9)
           line = substr(line, RSTART + RLENGTH)
         }
       }' "$1" | sort -u
}

# Print a problem for each rule in the rules file $2 that selects a script the targets $1 do
# not ship: an absent_over_time rule on such a stream would fire for good, and any other rule
# would never see a line.
script_rule_problems() {
  local uid script
  while read -r uid script; do
    grep -q "^jelly-stack-cron $script " <<< "$1" \
      || echo "$uid selects script=\"$script\", which no Promtail target ships"
  done < <(rule_scripts "$2")
}

cat > "$SCRATCH/script-rules.yaml" <<'EOF'
      - uid: shipped-stale
              expr: 'absent_over_time({job="jelly-stack-cron", script="a"} |= "done" [26h])'
      - uid: lost-stale
              expr: 'absent_over_time({job="jelly-stack-cron", script="b"} |= "done" [26h])'
      - uid: lost-canary
              expr: 'absent_over_time({job="jelly-stack-cron", script="c"} [15m])'
EOF
selftest "rules on a log nobody ships" 2 \
  "$(script_rule_problems "jelly-stack-cron a /host-logs/a.log" "$SCRATCH/script-rules.yaml" | wc -l | tr -d ' ')"

RULES=grafana/provisioning/alerting/rules.yaml
CHECKS=$(( CHECKS + 1 ))
[[ -n "$(rule_scripts "$RULES")" ]] || fail "$RULES: no rule selects a script; the pattern no longer matches the file"
while read -r problem; do
  [[ -z "$problem" ]] || fail "$RULES: $problem"
done < <(script_rule_problems "$TARGETS" "$RULES")

# Print "uid muted execErrState" for each alert rule in the rules file $1; muted is yes when
# its notification settings name a mute timing, in whatever layout.
rule_states() {
  awk 'function out() { if (item) print (uid == "" ? "(no-uid)" : uid), (muted ? "yes" : "no"), state }
       /^      - / { out(); item = 1; uid = ""; muted = 0; state = "none" }
       /^      (- |  )uid: / { uid = $NF }
       /^[[:space:]]+execErrState:/ { state = $2 }
       /^[^#]*mute_time_intervals/ { muted = 1 }
       END { out() }' "$1"
}

# Print a problem for each rule in the rules file $1 whose error state does not fit its mute. A
# rule no mute timing covers keeps its last state when its query fails, so a restart of Loki or
# Prometheus, which the nightly jobs make inside the mute windows, pages nobody. A muted rule
# alerts on a failing query, so a data source that stays down outside the windows still pages.
state_problems() {
  local uid muted state
  while read -r uid muted state; do
    if [[ "$muted" == yes && "$state" != Alerting ]]; then
      echo "$uid has a mute timing, so its execErrState must be Alerting, not $state"
    elif [[ "$muted" == no && "$state" != KeepLast ]]; then
      echo "$uid has no mute timing, so its execErrState must be KeepLast, not $state"
    fi
  done < <(rule_states "$1")
}

cat > "$SCRATCH/state-rules.yaml" <<'EOF'
      - uid: muted-keeplast
        execErrState: KeepLast
        notification_settings:
          receiver: discord
          mute_time_intervals:
            - nightly-maintenance
      - uid: unmuted-alerting
        execErrState: Alerting
        notification_settings:
          receiver: discord
      - uid: muted-alerting
        execErrState: Alerting
        notification_settings:
          receiver: discord
          mute_time_intervals:
            - nightly-maintenance
      - uid: unmuted-keeplast
        execErrState: KeepLast
        notification_settings:
          receiver: discord
      - title: Title first, unmuted, alerting
        uid: title-first
        execErrState: Alerting
        notification_settings:
          receiver: discord
      - uid: deep-muted-keeplast
        execErrState: KeepLast
        notification_settings:
            receiver: discord
            mute_time_intervals:
              - nightly-maintenance
      - uid: flow-muted-keeplast
        execErrState: KeepLast
        notification_settings: {receiver: discord, mute_time_intervals: [nightly-maintenance]}
EOF
selftest "error states that do not fit the mute" 5 \
  "$(state_problems "$SCRATCH/state-rules.yaml" | wc -l | tr -d ' ')"

RULE_COUNT="$(rule_states "$RULES" | wc -l | tr -d ' ')"
CHECKS=$(( CHECKS + RULE_COUNT ))
(( RULE_COUNT )) || fail "$RULES: no rule found; the pattern no longer matches the file"
while read -r problem; do
  [[ -z "$problem" ]] || fail "$RULES: $problem"
done < <(state_problems "$RULES")

# A tracked file that a .gitignore rule also matches is repository content and host state at
# once: on the host's checkout, a release could overwrite or delete what the host keeps there.
# Only the repository's .gitignore files count, not personal exclude rules.
tracked_ignored() {
  git -C "$1" ls-files -ci --exclude-per-directory=.gitignore
}

CONTROL="$SCRATCH/ignored-control"
git init -q "$CONTROL"
printf 'kept-on-host\n' > "$CONTROL/.gitignore"
: > "$CONTROL/kept-on-host"
git -C "$CONTROL" add -f .gitignore kept-on-host 2>/dev/null
selftest "a tracked file .gitignore matches" 1 "$(tracked_ignored "$CONTROL" | wc -l | tr -d ' ')"

CHECKS=$(( CHECKS + 1 ))
IGNORED="$(tracked_ignored .)"
[[ -z "$IGNORED" ]] || fail "tracked files that .gitignore also matches: ${IGNORED//$NL/, }"

if (( FAILED )); then
  exit 1
fi
echo "consistency: $CHECKS checks passed"
