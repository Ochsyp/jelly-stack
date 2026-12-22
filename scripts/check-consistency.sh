#!/bin/bash

# -------------------------------------------------------
# Cross-file consistency check
#
# Values that several files hard-code must agree with .env.example, the one place
# they are documented. The files cron and systemd run must be in a form they accept,
# every host log must reach Loki, and each alert rule's error state must fit its mute.
# Prints one line per mismatch and exits 1 if there is any. Runs on the workstation and
# in CI; reads only tracked files, apart from the samples its self-tests write to a
# scratch folder.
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

# crond_problems lives in the updater, which runs it on every release it tests. It calls the
# script_problem above when it runs here.
eval "$(sed -n '/^crond_problems() {$/,/^}$/p' host/update-release.sh)"
declare -F crond_problems > /dev/null || fail "host/update-release.sh: no crond_problems function"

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

# Print "job script" for each fixed {job="...", script="..."} selector in the dashboard JSON $1.
dashboard_selectors() {
  grep -oE '\{job=\\"[^\\"]+\\", script=\\"[^\\"]+\\"\}' "$1" | sed 's/{job=\\"\([^\\"]*\)\\", script=\\"\([^\\"]*\)\\"}/\1 \2/' | sort -u
}

# Print a problem for each selector in the dashboard $2 whose job and script no Promtail target
# among $1 ships: the panel would stay empty.
dashboard_selector_problems() {
  local job script
  while read -r job script; do
    grep -q "^$job $script " <<< "$1" \
      || echo "{job=\"$job\", script=\"$script\"}: no Promtail target ships it"
  done < <(dashboard_selectors "$2")
}

cat > "$SCRATCH/dashboard.json" <<'EOF'
      "expr": "sum(count_over_time({job=\"jelly-stack-cron\", script=\"a\"} | level=\"warn\" [7d]))",
      "expr": "{job=\"jelly-stack-cron\", script=\"b\"} | level=\"warn\"",
      "expr": "{job=\"app-logs\", script=\"a\"}",
      "expr": "{job=\"jelly-stack-cron\", script=~\"$script\"}",
EOF
selftest "dashboard selectors nobody ships" 2 \
  "$(dashboard_selector_problems "jelly-stack-cron a /host-logs/a.log" "$SCRATCH/dashboard.json" | wc -l | tr -d ' ')"

# The Logs dashboard's updater warnings select the updater's own stream and Promtail's level
# "warn", which its jelly-stack-cron job sets as structured metadata from the [WARN] tag.
LOGS_DASHBOARD=grafana/provisioning/dashboards/jelly-stack/jelly-stack-logs.json
expect_equal "$LOGS_DASHBOARD: the updater's selector" \
  "$(dashboard_selectors "$LOGS_DASHBOARD" | grep ' update-release$' || true)" "jelly-stack-cron update-release"
while read -r problem; do
  [[ -z "$problem" ]] || fail "$LOGS_DASHBOARD: $problem"
done < <(dashboard_selector_problems "$TARGETS" "$LOGS_DASHBOARD")
CRON_PIPELINE="$(awk '/^  - job_name:/ { injob = ($3 == "jelly-stack-cron") } injob' promtail/promtail-config.yml)"
expect_equal "promtail jelly-stack-cron: [WARN] becomes level warn as structured metadata" \
  "$(grep -cE '^          source: level$|"WARN" \}\}warn\{\{|^      - structured_metadata:$|^          level:$' <<< "$CRON_PIPELINE")" 4
expect_equal "$LOGS_DASHBOARD: two updater warning panels filter on level warn" \
  "$(grep -cF 'script=\"update-release\"} | level=\"warn\"' "$LOGS_DASHBOARD")" 2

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

# The daily check says OK when its query fails: with KeepLast a failure inside its hour would keep
# it firing, and its 23 h repeat would send "Alerts reach Discord" while the path is broken.
HEARTBEAT=jelly-stack-alerts-heartbeat

# Print a problem for each rule in the rules file $1 whose error state does not fit its mute. A
# rule no mute timing covers keeps its last state when its query fails, so a restart of Loki or
# Prometheus, which the nightly jobs make inside the mute windows, pages nobody. A muted rule
# alerts on a failing query, so a data source that stays down outside the windows still pages.
# The daily check, never muted, must say OK instead (see HEARTBEAT).
state_problems() {
  local uid muted state
  while read -r uid muted state; do
    if [[ "$uid" == "$HEARTBEAT" ]]; then
      [[ "$muted" == no && "$state" == OK ]] \
        || echo "$uid must have no mute timing and execErrState OK, not $state"
    elif [[ "$muted" == yes && "$state" != Alerting ]]; then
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
      - uid: unmuted-ok
        execErrState: OK
        notification_settings:
          receiver: discord
      - uid: jelly-stack-alerts-heartbeat
        execErrState: OK
        notification_settings:
          receiver: discord-heartbeat
      - uid: jelly-stack-alerts-heartbeat
        execErrState: KeepLast
        notification_settings:
          receiver: discord-heartbeat
EOF
selftest "error states that do not fit the mute" 7 \
  "$(state_problems "$SCRATCH/state-rules.yaml" | wc -l | tr -d ' ')"

RULE_COUNT="$(rule_states "$RULES" | wc -l | tr -d ' ')"
CHECKS=$(( CHECKS + RULE_COUNT ))
(( RULE_COUNT )) || fail "$RULES: no rule found; the pattern no longer matches the file"
while read -r problem; do
  [[ -z "$problem" ]] || fail "$RULES: $problem"
done < <(state_problems "$RULES")

# Print "uid receiver muted" for each alert rule in the rules file $1, in whatever layout.
rule_receivers() {
  awk 'function out() { if (item) print (uid == "" ? "(no-uid)" : uid), (recv == "" ? "(none)" : recv), (muted ? "yes" : "no") }
       /^      - / { out(); item = 1; uid = ""; recv = ""; muted = 0 }
       /^      (- |  )uid: / { uid = $NF }
       /^[^#]*[{ ]receiver: *[A-Za-z0-9_-]+/ {
         match($0, /receiver: *[A-Za-z0-9_-]+/)
         recv = substr($0, RSTART, RLENGTH); sub(/receiver: */, "", recv)
       }
       /^[^#]*mute_time_intervals/ { muted = 1 }
       END { out() }' "$1"
}

# Print a problem for each rule in the rules file $1 that names no receiver, or one that the
# contact points file $2 does not define: the policy tree would catch it, not the rule's own.
receiver_problems() {
  local uid recv muted names
  names="$(awk '/^    name: / { print $2 }' "$2")"
  while read -r uid recv muted; do
    grep -qxF -- "$recv" <<< "$names" || echo "$uid sends to $recv, which $2 does not define"
  done < <(rule_receivers "$1")
}

cat > "$SCRATCH/receiver-rules.yaml" <<'EOF'
      - uid: known
        notification_settings:
          receiver: discord
      - uid: flow-known
        notification_settings: {receiver: discord, mute_time_intervals: [nightly-maintenance]}
      - uid: unknown
        notification_settings:
          receiver: nobody
      - uid: none
        labels:
          severity: warning
EOF
printf '%s\n' 'contactPoints:' '  - orgId: 1' '    name: discord' > "$SCRATCH/contactpoints.yaml"
selftest "rules whose receiver no contact point defines" 2 \
  "$(receiver_problems "$SCRATCH/receiver-rules.yaml" "$SCRATCH/contactpoints.yaml" | wc -l | tr -d ' ')"
selftest "a receiver in flow style" "flow-known discord yes" \
  "$(rule_receivers "$SCRATCH/receiver-rules.yaml" | sed -n 2p)"

CONTACTS=grafana/provisioning/alerting/contactpoints.yaml
CHECKS=$(( CHECKS + RULE_COUNT ))
while read -r problem; do
  [[ -z "$problem" ]] || fail "$RULES: $problem"
done < <(receiver_problems "$RULES" "$CONTACTS")

# The daily check is the one message that must come every morning, so no mute may hold it, and
# its own contact point keeps it out of the resolve messages and the critical mention.
expect_equal "$RULES jelly-stack-alerts-heartbeat: receiver and mute" \
  "$(rule_receivers "$RULES" | awk '$1 == "jelly-stack-alerts-heartbeat" { print $2, $3 }')" "discord-heartbeat no"

# The failed-sends panel's query is the one promtool's unit tests prove; the dashboard JSON holds
# it unescaped, since it carries no quote or backslash.
HOME_DASHBOARD=grafana/provisioning/dashboards/jelly-stack/jelly-stack-home.json
FAILED_EXPR="$(sed -n 's/^        expr: \(round(.*\)$/\1/p' scripts/ci/heartbeat-test.yml | sort -u)"
expect_equal "scripts/ci/heartbeat-test.yml: one failed-sends query" "$(wc -l <<< "$FAILED_EXPR" | tr -d ' ')" 1
expect_equal "$HOME_DASHBOARD: the failed-sends query of heartbeat-test.yml" \
  "$(grep -cF "\"expr\": \"$FAILED_EXPR\"" "$HOME_DASHBOARD")" 1

# The dead-man posts when the same counter rises: the name the smoke test pins through the panel.
WATCHDOG_COUNTER="$(sed -n 's/^FAILED_COUNTER="\([a-z_]*\)"$/\1/p' host/alert-path-watchdog.sh)"
expect_equal "host/alert-path-watchdog.sh: FAILED_COUNTER is the panel's counter" \
  "$(grep -oE 'grafana_alerting_[a-z_]+' <<< "$FAILED_EXPR" | sort -u)" "$WATCHDOG_COUNTER"

# Docker publishes a port only for a container on a network that is not internal, so a `ports` on a
# service whose networks are all internal answers nowhere, and whoever relies on it finds out late.
# Print each such service of the Compose file $1.
dead_ports() {
  awk -v svc_re="$SERVICE_KEY" '
    /^[^ #]/ { top = $1; svc = ""; key = "" }
    top == "networks:" && /^  [^ #]/ { net = $1; sub(/:$/, "", net) }
    top == "networks:" && /^    internal: true/ { internal[net] = 1 }
    top != "services:" { next }
    $0 ~ svc_re { svc = $1; sub(/:$/, "", svc); key = ""; next }
    /^    networks: *\[/ { s = $0; sub(/^[^[]*\[/, "", s); sub(/\].*/, "", s); gsub(/[," ]+/, " ", s); nets[svc] = s }
    /^    [^ #]/ { key = $1; if (key == "ports:") ports[svc] = 1; next }
    key == "networks:" && /^      [^ #]/ { n = ($1 == "-" ? $2 : $1); sub(/:$/, "", n); nets[svc] = nets[svc] " " n }
    END {
      for (s in ports) {
        n = split(nets[s], list, " "); open = (n == 0)
        for (i = 1; i <= n; i++) if (!(list[i] in internal)) open = 1
        if (!open) print s
      }
    }' "$1" | LC_ALL=C sort
}

cat > "$SCRATCH/ports.yml" <<'EOF'
services:
  list-inside:
    networks:
      - inside
      # a comment
      - inside_too
    ports:
      - 1:1
  map-inside:
    ports:
      - 2:2
    networks:
      inside:
        ipv4_address: 192.0.2.2
  flow-inside:
    networks: [inside, "inside_too"]
    ports: ["5:5"]
  flow-both:
    networks: [inside, lan]
    ports: ["6:6"]
  both:
    networks:
      - inside
      - lan
    ports:
      - 3:3
  default-network:
    ports:
      - 4:4
  no-ports:
    networks:
      - inside
    # ports:
networks:
  inside:
    internal: true
  lan:
    driver: bridge
  inside_too:
    driver: bridge
    internal: true
EOF
selftest "services whose published port answers nowhere" "flow-inside list-inside map-inside" \
  "$(dead_ports "$SCRATCH/ports.yml" | tr '\n' ' ' | sed 's/ $//')"

CHECKS=$(( CHECKS + 1 ))
while read -r service; do
  fail "docker-compose.yml $service publishes a port, but sits only on internal networks, where none answers"
done < <(dead_ports docker-compose.yml)

# Print "<service> <entry>" for each entry under a service's `ports` in the Compose file $1. An
# entry in a form this cannot read is printed as it stands, so it matches no expected port. So is
# what opens ports in another way: `ports` in a shared block, or the host's own network.
published_ports() {
  awk -v svc_re="$SERVICE_KEY" '
    function show(entry) { gsub(/["\047 ]/, "", entry); if (entry != "") print svc, entry }
    { sub(/(^| )#.*/, "") }
    /^[^ ]/ { top = $1; on = 0 }
    top != "services:" { if (/^ +ports:/) print top, "ports"; next }
    $0 ~ svc_re { svc = $1; sub(/:$/, "", svc); on = 0; next }
    /^    network_mode:.*host/ { print svc, "host-network" }
    /^    ports:/ {
      on = 1; sub(/^    ports:/, ""); gsub(/[][]/, "")
      n = split($0, list, ","); for (i = 1; i <= n; i++) show(list[i])
      next
    }
    /^    [^ -]/ { on = 0 }
    on { sub(/^ *- /, ""); show($0) }
  ' "$1" | LC_ALL=C sort
}

cat > "$SCRATCH/published.yml" <<'EOF'
x-ports:
  ports:
    - 1:1
services:
  block:
    ports:
      # a comment
      - 2:2

      - "3:3/udp" # a comment
    expose:
      - 4
  flow:
    ports: ['5:5', 6:6]
  same-indent:
    ports:
    - 7:7
    restart: always
  long-form:
    ports:
      - target: 8
        published: 8
  host-net:
    network_mode: "host"
  none:
    # ports:
    #   - 9:9
    volumes:
      - /a:/a
networks:
  lan:
EOF
selftest "published ports" \
  "block 2:2,block 3:3/udp,flow 5:5,flow 6:6,host-net host-network,long-form published:8,long-form target:8,same-indent 7:7,x-ports: ports" \
  "$(published_ports "$SCRATCH/published.yml" | paste -sd,)"

# A published port answers the whole home network beside nginx, and some of the apps have no login.
# So only nginx and Pi-hole's DNS publish any.
expect_equal "docker-compose.yml published ports" "$(published_ports docker-compose.yml | paste -sd,)" \
  "nginx 443:443,nginx 80:80,pihole 53:53/tcp,pihole 53:53/udp"

# nginx answers 404 for Grafana's /metrics page and the plugins' pages below it, also behind a path
# with .. in it, which would otherwise reach anyone on the home network who knows Grafana's name.
for rule in 'location = /metrics' 'location ^~ /metrics/' \
            'if ($request_uri ~* "^[^?]*(/|%2f)([.]|%2e){2}(/|%2f|[?#]|$)")'; do
  expect_equal "nginx/conf.d/grafana.conf: $rule answers 404" \
    "$(awk -v open="    $rule {" '
      $0 == open { f = 1; next } f && /^    \}$/ { exit } f { sub(/^ +/, ""); print }' \
      nginx/conf.d/grafana.conf)" "return 404;"
done

# A page of any site can open a WebSocket to an app here, and an app may accept it whatever nginx
# passes on. So each vhost refuses it itself; nginx.conf sets the variable.
expect_equal "nginx/conf.d: vhosts that refuse a foreign page's WebSocket" \
  "$(grep -lxF '    if ($foreign_websocket) { return 403; }' nginx/conf.d/*.conf | paste -sd,)" \
  "$(grep -l '^ *proxy_pass ' nginx/conf.d/*.conf | paste -sd,)"

# Prometheus scrapes Grafana by its Compose service name, on the container port nginx proxies to.
GRAFANA_PORT="$(sed -n 's/.*proxy_pass http:\/\/$upstream_host:\([0-9]*\);.*/\1/p' nginx/conf.d/grafana.conf)"
expect_equal "prometheus/prometheus.yml grafana job target" \
  "$(awk '/^  - job_name: / { job = $3 } job == "grafana" && /^          - / { print $2 }' prometheus/prometheus.yml)" \
  "grafana:$GRAFANA_PORT"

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

# -------------------------------------------------------
# The docs and the host scripts. The owner runs the docs' commands on the host, so an option the
# updater lacks, or a host file no script names, sends the owner the wrong way. The table "Files
# on the host" must list every file the scripts keep under /etc/jelly-stack and
# /var/lib/jelly-stack. The CHANGELOG is history and may name what is gone.
# -------------------------------------------------------

UPDATER=host/update-release.sh
mapfile -t HOST_SCRIPTS < <(git ls-files -- 'host/*.sh')
# The document with the table "Files on the host".
FILES_DOC=docs/releases.md
# The documents whose commands and paths must match the host scripts.
mapfile -t DOCS < <(git ls-files -- README.md CONTRIBUTING.md SECURITY.md 'docs/*.md')

# The options main() in the updater $1 takes: the patterns of its first case, and --component.
updater_options() {
  sed -n '/^main() {$/,/^}$/p' "$1" | sed -n '/case "${1:-}" in/,/esac/p' | grep -oE -- '--[a-z-]+' | sort -u
  sed -n '/^main() {$/,/^}$/p' "$1" | grep -oE -- '== --[a-z-]+' | sed 's/^== //' | sort -u
}

# Print a problem for each option the docs ($2 and on) give update-release.sh that the updater
# $1 does not take. An option counts when it follows update-release.sh on the same line.
doc_option_problems() {
  local updater="$1" known opt doc
  shift
  known="$(updater_options "$updater")"
  # A document that names no option is no fault: grep's status 1 must not end the loop.
  for doc in "$@"; do
    { grep -oE 'update-release\.sh( +[^ `|]+)*' "$doc" || true; } | { grep -oE -- ' --[a-z-]+' || true; } |
      sed 's/^ //' | sort -u |
      while read -r opt; do
        grep -qxF -- "$opt" <<< "$known" || echo "$doc: update-release.sh $opt, which the updater does not take"
      done
  done
}

# The files under /etc/jelly-stack and /var/lib/jelly-stack that the scripts $@ name outside
# comment lines: as a full path or after $ETC_DIR or $STATE_DIR, also "${ETC_DIR}/x" and
# "$ETC_DIR"/x, with $COMPONENT as either component.
host_paths() {
  sed '/^[[:space:]]*#/d' "$@" |
    sed -E -e 's#\$\{?ETC_DIR\}?"?/#/etc/jelly-stack/#g' -e 's#\$\{?STATE_DIR\}?"?/#/var/lib/jelly-stack/#g' |
    { grep -oE '/(etc|var/lib)/jelly-stack/[A-Za-z0-9._$-]*[A-Za-z0-9_-]' || true; } |
    sed -e '/\$COMPONENT/{h;s/\$COMPONENT/jelly-stack/;p;g;s/\$COMPONENT/image-backup/;}' | sort -u
}

# The paths in the first column of the table "Files on the host" in $1. A bare name after a path
# in the same cell lies in that path's folder.
table_paths() {
  awk '/^## / { on = ($0 == "## Files on the host") }
    on && /^\| `/ {
      split($0, cell, "|"); n = split(cell[2], part, "`"); dir = ""
      for (i = 2; i <= n; i += 2) {
        path = part[i]; sub(/\/$/, "", path)
        if (path ~ /^\//) { dir = path; sub(/[^\/]*$/, "", dir) } else path = dir path
        print path
      }
    }' "$1" | sort -u
}

# Print a problem for each path the scripts $2 and on name that the table in $1 lacks. A name
# with a leading dot is a temporary file and needs no row.
table_path_problems() {
  local doc="$1" listed path
  shift
  listed="$(table_paths "$doc")"
  host_paths "$@" | { grep -vE '/\.[^/]*$' || true; } |
    while read -r path; do
      grep -qxF -- "$path" <<< "$listed" || echo "$doc: \"Files on the host\" lacks $path, which a host script names"
    done
}

# Paths the docs may name that only the owner creates: a repaired transaction moved aside, and
# the public half of the deploy key, which ssh-keygen writes beside it.
OWNER_PATHS="/var/lib/jelly-stack/transaction.repaired${NL}/etc/jelly-stack/deploy_key.pub"

HOST_PATHS="$(host_paths "${HOST_SCRIPTS[@]}")"

# Print a problem for each /etc/jelly-stack or /var/lib/jelly-stack file the docs ($2 and on)
# name that is not among the known paths $1; in the table, a bare name counts too.
doc_path_problems() {
  local known="$1$NL$OWNER_PATHS" path doc
  shift
  for doc in "$@"; do
    { grep -oE '/(etc|var/lib)/jelly-stack/[A-Za-z0-9._-]*[A-Za-z0-9_-]' "$doc" || true
      table_paths "$doc" | grep -E '^/(etc|var/lib)/jelly-stack/' || true; } | sort -u |
      while read -r path; do
        grep -qxF -- "$path" <<< "$known" || echo "$doc: $path, which no host script names"
      done
  done
}

printf '%s\n' 'Run `sudo update-release.sh --check` or `update-release.sh --record vX.Y.Z --component image-backup`.' \
  'Then `sudo /usr/local/lib/jelly-stack/update-release.sh --undo` and `update-release.sh --status`.' \
  'Read /etc/jelly-stack/remote, /var/lib/jelly-stack/jelly-stack.state and /etc/jelly-stack/hold.' \
  'Then /etc/jelly-stack/tokens and /var/lib/jelly-stack/lastrun.' > "$SCRATCH/doc.md"
selftest "options the updater lacks" "$SCRATCH/doc.md: update-release.sh --undo, which the updater does not take" \
  "$(doc_option_problems "$UPDATER" "$SCRATCH/doc.md")"
selftest "host files no script names" 2 "$(doc_path_problems "$HOST_PATHS" "$SCRATCH/doc.md" | wc -l | tr -d ' ')"

# A table that lists a path, bare names and a folder; a script that names those but one, one path
# in a comment, one temporary file, and three files the table lacks, in each way to write one.
printf '%s\n' '| `/etc/jelly-stack/tokens` | Another table |' '## Files on the host' \
  '| `/etc/jelly-stack/hold`, `skip`, `gone` | Not `tokens` |' '| `/var/lib/jelly-stack/kept/` | Copies |' \
  '| `/var/lib/jelly-stack/jelly-stack.state` | State |' '## Logs' > "$SCRATCH/table.md"
printf '%s\n' '# Not /etc/jelly-stack/comment' 'cat "$ETC_DIR/hold" "$ETC_DIR/skip" "$ETC_DIR"/tokens "${STATE_DIR}/seen"' \
  'cp a "$STATE_DIR/kept/a"; mv "$STATE_DIR/.new" "$STATE_DIR/$COMPONENT.state"' > "$SCRATCH/table.sh"
selftest "host files the table lacks" "/etc/jelly-stack/tokens /var/lib/jelly-stack/image-backup.state /var/lib/jelly-stack/seen " \
  "$(table_path_problems "$SCRATCH/table.md" "$SCRATCH/table.sh" | sed 's/.* lacks \([^,]*\),.*/\1/' | tr '\n' ' ')"

selftest "a bare name in the table no script names" "$SCRATCH/table.md: /etc/jelly-stack/gone, which no host script names" \
  "$(doc_path_problems "$(host_paths "$SCRATCH/table.sh")" "$SCRATCH/table.md")"

# The checks over the documents $2 and on, against the updater $1 and the host scripts' paths.
doc_problems() {
  local updater="$1"
  shift
  doc_option_problems "$updater" "$@"
  doc_path_problems "$HOST_PATHS" "$@"
}

# A document with no match must not end the check before the next one: read the problems the way
# the real check below reads them, not through a command substitution, which drops errexit.
: > "$SCRATCH/none.md"
SELF_PROBLEMS=()
while read -r problem; do
  SELF_PROBLEMS+=("$problem")
done < <(doc_problems "$UPDATER" "$SCRATCH/none.md" "$SCRATCH/doc.md")
selftest "a document with no match before one with problems" 3 "${#SELF_PROBLEMS[@]}"

CHECKS=$(( CHECKS + 1 ))
(( ${#DOCS[@]} )) || fail "no tracked document to check against the updater"
(( $(updater_options "$UPDATER" | wc -l) >= 9 )) || fail "$UPDATER: fewer than nine options found; the pattern no longer matches main()"
[[ -n "$(table_paths "$FILES_DOC")" ]] || fail "$FILES_DOC: no table \"Files on the host\" found"
while read -r problem; do
  [[ -z "$problem" ]] || fail "$problem"
done < <(doc_problems "$UPDATER" "${DOCS[@]}"; table_path_problems "$FILES_DOC" "${HOST_SCRIPTS[@]}")

# -------------------------------------------------------
# The bootstrap runbook. The owner runs it once, on the live host, so a helper it loads that the
# helpers file lacks, or a rule uid its rollback deletes that no rule has, fails mid-sitting.
# -------------------------------------------------------

RUNBOOK=docs/bootstrap.md
HELPERS=docs/bootstrap-helpers.sh
RULES_FILE=grafana/provisioning/alerting/rules.yaml

# Print a problem for each difference between the helpers the runbook $1 loads (its one line
# `type ... >/dev/null && echo 'helpers: loaded'`) and the functions the helpers file $2 defines.
runbook_helper_problems() {
  local runbook="$1" helpers="$2" loads defines name
  loads="$( { grep -E "^type .* >/dev/null && echo 'helpers: loaded'\$" "$runbook" || true; } |
    sed -e 's/^type //' -e "s| >/dev/null && echo 'helpers: loaded'\$||" | tr ' ' '\n' | grep . | sort -u || true)"
  defines="$( { grep -oE '^[A-Za-z_][A-Za-z0-9_]*\(\)' "$helpers" || true; } | sed 's/()$//' | sort -u)"
  if [[ -z "$loads" ]]; then
    echo "$runbook: no line \`type <helpers> >/dev/null && echo 'helpers: loaded'\`"
    return 0
  fi
  for name in $loads; do
    grep -qxF -- "$name" <<< "$defines" || echo "$runbook loads $name, which $helpers does not define"
  done
  for name in $defines; do
    grep -qxF -- "$name" <<< "$loads" || echo "$helpers defines $name, which $runbook does not load"
  done
}

# Print a problem for each rule uid the runbook $1 names that is no rule of the rules file $2.
runbook_uid_problems() {
  local runbook="$1" rules="$2" known uid
  known="$( { grep -oE '^[[:space:]]*- uid: [a-z0-9-]+' "$rules" || true; } | awk '{ print $3 }')"
  { grep -oE 'uid: jelly-stack-[a-z0-9-]+' "$runbook" || true; } | awk '{ print $2 }' | sort -u |
    while read -r uid; do
      grep -qxF -- "$uid" <<< "$known" || echo "$runbook: uid $uid, which no rule in $rules has"
    done
}

printf '%s\n' 'f() { :; }' 'g() { :; }' > "$SCRATCH/helpers.sh"
printf '%s\n' 'text' "type f h >/dev/null && echo 'helpers: loaded'" "'    uid: jelly-stack-no-such-rule'" \
  "'    uid: jelly-stack-mount-missing'" > "$SCRATCH/runbook.md"
selftest "helpers the runbook and the helpers file disagree on" 2 \
  "$(runbook_helper_problems "$SCRATCH/runbook.md" "$SCRATCH/helpers.sh" | wc -l | tr -d ' ')"
selftest "a runbook without its helpers line" 1 \
  "$(runbook_helper_problems "$SCRATCH/none.md" "$SCRATCH/helpers.sh" | wc -l | tr -d ' ')"
selftest "rule uids no rule has" "$SCRATCH/runbook.md: uid jelly-stack-no-such-rule, which no rule in $RULES_FILE has" \
  "$(runbook_uid_problems "$SCRATCH/runbook.md" "$RULES_FILE")"

CHECKS=$(( CHECKS + 1 ))
if [[ ! -f "$RUNBOOK" ]]; then
  fail "$RUNBOOK is missing"
else
  while read -r problem; do
    [[ -z "$problem" ]] || fail "$problem"
  done < <(runbook_helper_problems "$RUNBOOK" "$HELPERS"; runbook_uid_problems "$RUNBOOK" "$RULES_FILE")
fi

# Step 7.12 expects every rule of the release, and the rollback's delete file names each one the
# host did not have before the import: Grafana keeps a rule that only leaves the file. This list
# holds the imported rules the release still has; a rule added later never joins it.
IMPORTED_RULES="svc-down exporter-down cron-error container-error indexer-failing
  container-crashloop container-vanished container-unhealthy disk-space cert-expiry cpu-critical
  memory-critical pihole-disabled app-log-error backup-stale container-update-stale
  host-update-stale cron-canary internal-cert-expiry promtail-dropped tunnel-down"
expect_equal "$RUNBOOK: the rule count of step 7.12" \
  "$(sed -n 's/^- \*\*The rule count is \([0-9]*\).*/\1/p' "$RUNBOOK")" "$RULE_COUNT"
expect_equal "$RUNBOOK: the rules in the rollback's delete file" \
  "$( { grep -oE ' uid: jelly-stack-[a-z0-9-]+' "$RUNBOOK" || true; } | awk '{ print $2 }' | sort -u | xargs)" \
  "$(rule_states "$RULES" | awk -v old="$IMPORTED_RULES" '
      BEGIN { n = split(old, o); for (i = 1; i <= n; i++) imported["jelly-stack-" o[i]] = 1 }
      !($1 in imported) { print $1 }' | sort -u | xargs)"

# -------------------------------------------------------
# The release version. The updater refuses a seal whose commit's VERSION differs from the tag, and
# the release notes are the CHANGELOG's newest dated section, so the two must name one version.
# -------------------------------------------------------

# Print a problem for each way the version file $1 and the CHANGELOG $2 disagree: VERSION is one
# X.Y.Z line; the CHANGELOG opens with an [Unreleased] section, its newest dated section is
# `## [X.Y.Z] - YYYY-MM-DD` for that version, and its links point [Unreleased] at the changes
# since vX.Y.Z and [X.Y.Z] at the release.
version_problems() {
  local vfile="$1" log="$2" v first newest
  if [[ ! -f "$vfile" ]]; then
    echo "$vfile is missing"
    return 0
  fi
  v="$(tr -d '\r' < "$vfile")"
  if [[ ! "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "$vfile holds '$v', not one X.Y.Z line"
    return 0
  fi
  first="$( { grep -E '^## \[' "$log" || true; } | head -n 1)"
  [[ "$first" == '## [Unreleased]' ]] || echo "$log: the first section is '$first', not '## [Unreleased]'"
  newest="$( { grep -E '^## \[[0-9]' "$log" || true; } | head -n 1)"
  if [[ ! "$newest" =~ ^'## ['([0-9]+\.[0-9]+\.[0-9]+)'] - '[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "$log: no dated section '## [X.Y.Z] - YYYY-MM-DD' (found '$newest')"
  elif [[ "${BASH_REMATCH[1]}" != "$v" ]]; then
    echo "$log: the newest section is ${BASH_REMATCH[1]}, but $vfile says $v"
  fi
  grep -qE "^\[Unreleased\]: https://github\.com/[^ ]+/compare/v${v//./\\.}\.\.\.HEAD$" "$log" ||
    echo "$log: no link '[Unreleased]: .../compare/v$v...HEAD'"
  grep -qE "^\[${v//./\\.}\]: https://github\.com/[^ ]+(/releases/tag/|/compare/v[0-9.]+\.\.\.)v${v//./\\.}$" "$log" ||
    echo "$log: no link '[$v]: .../releases/tag/v$v' or '[$v]: .../compare/vW...v$v'"
}

printf '1.0.1\n' > "$SCRATCH/VERSION"
printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2026-11-26' '' \
  '[Unreleased]: https://github.com/o/r/compare/v1.0.0...HEAD' \
  '[1.0.0]: https://github.com/o/r/releases/tag/v1.0.0' > "$SCRATCH/CHANGELOG.md"
selftest "a version the CHANGELOG does not carry" 3 \
  "$(version_problems "$SCRATCH/VERSION" "$SCRATCH/CHANGELOG.md" | wc -l | tr -d ' ')"
printf '1.0.0\n' > "$SCRATCH/VERSION"
selftest "a version and CHANGELOG that agree" 0 \
  "$(version_problems "$SCRATCH/VERSION" "$SCRATCH/CHANGELOG.md" | wc -l | tr -d ' ')"
printf 'v1.0.0\n' > "$SCRATCH/VERSION"
selftest "a version with a v" 1 "$(version_problems "$SCRATCH/VERSION" "$SCRATCH/CHANGELOG.md" | wc -l | tr -d ' ')"
printf '1.0.0\n' > "$SCRATCH/VERSION"
sed -i '/^## \[Unreleased\]$/d' "$SCRATCH/CHANGELOG.md"
selftest "a CHANGELOG without its [Unreleased] section" 1 \
  "$(version_problems "$SCRATCH/VERSION" "$SCRATCH/CHANGELOG.md" | wc -l | tr -d ' ')"
printf '%s\n' '## [Unreleased]' '## [1.0.1] - 2026-12-02' \
  '[Unreleased]: https://github.com/o/r/compare/v1.0.1...HEAD' \
  '[1.0.1]: https://github.com/o/r/compare/v1.0.0..v1.0.1' > "$SCRATCH/CHANGELOG.md"
printf '1.0.1\n' > "$SCRATCH/VERSION"
selftest "a broken compare link names both forms" \
  "$SCRATCH/CHANGELOG.md: no link '[1.0.1]: .../releases/tag/v1.0.1' or '[1.0.1]: .../compare/vW...v1.0.1'" \
  "$(version_problems "$SCRATCH/VERSION" "$SCRATCH/CHANGELOG.md")"

# youtube-worker's stop grace period: youtube-manager asks for 60 s, because Docker's default of
# 10 s can cut off a copy into the library or the database snapshot. Print the stop_grace_period
# of service $2 in Compose file $1, or nothing; another service's line never counts.
stop_grace_of() {
  awk -v svc="  $2:" '$0 == svc { f = 1; next } /^[^ #]/ || /^  [^ #]/ { f = 0 }
    f && /^    stop_grace_period:/ { v = $2; gsub(/^["\047]|["\047]$/, "", v); print v }' "$1"
}
printf '%s\n' 'services:' '  youtube-worker:' '    image: x' '    # a comment' '    stop_grace_period: 60s' \
  '  other:' '    stop_grace_period: 5s' 'volumes:' > "$SCRATCH/compose-with.yml"
selftest "stop_grace_of reads the service's own line" 60s "$(stop_grace_of "$SCRATCH/compose-with.yml" youtube-worker)"
printf '%s\n' 'services:' '  youtube-worker:' '    image: x' '  other:' '    stop_grace_period: 5s' > "$SCRATCH/compose-without.yml"
selftest "stop_grace_of ignores another service's line" "" "$(stop_grace_of "$SCRATCH/compose-without.yml" youtube-worker)"
printf '%s\n' 'services:' '  youtube-worker:' '    stop_grace_period: "60s"' > "$SCRATCH/compose-quoted.yml"
selftest "stop_grace_of reads a quoted value" 60s "$(stop_grace_of "$SCRATCH/compose-quoted.yml" youtube-worker)"
expect_equal "docker-compose.yml youtube-worker stop_grace_period" "$(stop_grace_of docker-compose.yml youtube-worker)" 60s

# The images this repository pins: youtube-manager, which both of its services run, the PO-token
# provider, which must be the release of the image's plugin, and cAdvisor and Promtail, which could
# take over the host. Print a problem for each service ($2 and on) of Compose file $1 whose image is
# no version with a digest, and one when they name different images.
pin_problems() {
  local file="$1" svc image first=''
  shift
  for svc in "$@"; do
    image="$(awk -v svc="  $svc:" '$0 == svc { f = 1; next } /^[^ #]/ || /^  [^ #]/ { f = 0 }
      f && /^    image:/ { print $2 }' "$file")"
    [[ "$image" =~ ^[^:@[:space:]]+:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}$ ]] \
      || echo "$file $svc: image '$image' is not NAME:X.Y.Z@sha256:DIGEST"
    [[ -n "$first" ]] || first="$image"
    [[ "$image" == "$first" ]] || echo "$file $svc: image '$image' differs from $1's '$first'"
  done
}

# Print each line of Compose file $1 that builds an image, or mounts something over /app itself,
# which would hide the code in the image.
own_code_problems() {
  awk -v file="$1" '/^[ ]*#/ { next }
    /(^|[ {,])(build|pull_policy):/ { print file ":" NR ": builds an image on the host" }
    /^ *- [^ ]+:\/app\/?(:[^ ]*)?["\047]?$/ || /(^|[ {,])target: ["\047]?\/app\/?["\047]?[ ,}]*$/ {
      print file ":" NR ": mounts over /app" }' "$1"
}

DIGEST="$(printf 'a%.0s' {1..64})"
printf '%s\n' 'services:' '  web:' "    image: r.example.invalid/app:1.2.3@sha256:$DIGEST" '    volumes:' '      - ./data:/app/data' \
  '  worker:' "    image: r.example.invalid/app:1.2.3@sha256:$DIGEST" '  tag:' '    image: r.example.invalid/app:1.2.3' \
  '  latest:' "    image: r.example.invalid/app:latest@sha256:$DIGEST" '  newer:' "    image: r.example.invalid/app:1.2.4@sha256:$DIGEST" \
  '  none:' '    command: x' > "$SCRATCH/pins.yml"
selftest "one pin in two services" "" "$(pin_problems "$SCRATCH/pins.yml" web worker)"
selftest "images without a version or a digest" 3 \
  "$(for svc in tag latest none; do pin_problems "$SCRATCH/pins.yml" "$svc"; done | wc -l | tr -d ' ')"
selftest "two services with different pins" 1 "$(pin_problems "$SCRATCH/pins.yml" web newer | wc -l | tr -d ' ')"
selftest "a Compose file that runs the image's own code" "" "$(own_code_problems "$SCRATCH/pins.yml")"
printf '%s\n' 'services:' '  a:' '    build: ./a' '    pull_policy: build' '    # build: a comment' '    volumes:' \
  '      - ./a:/app' '      - ${DIR}/a:/app:delegated' '      - ./a/data:/app/data' '      - type: bind' '        target: /app' \
  '        target: /app/config' '  b: { build: ./b }' > "$SCRATCH/own-code.yml"
selftest "builds and mounts over /app" "3 4 7 8 11 13" \
  "$(own_code_problems "$SCRATCH/own-code.yml" | cut -d: -f2 | paste -sd' ' -)"

CHECKS=$(( CHECKS + 5 ))
while read -r problem; do
  [[ -z "$problem" ]] || fail "$problem"
done < <(pin_problems docker-compose.yml youtube-manager youtube-worker
         pin_problems docker-compose.yml bgutil-provider
         pin_problems docker-compose.yml cadvisor
         pin_problems docker-compose.yml promtail
         own_code_problems docker-compose.yml)

CHECKS=$(( CHECKS + 1 ))
while read -r problem; do
  [[ -z "$problem" ]] || fail "$problem"
done < <(version_problems VERSION CHANGELOG.md)

# ci/lint pins yamllint once, for both of its runs; Dependabot does not bump the pin. ShellCheck
# is the standard's pinned one.
expect_equal "ci/lint: one pin of yamllint" \
  "$(grep -oE 'yamllint==[0-9.]+' ci/lint | sort -u | wc -l | tr -d ' ')" 1
expect_equal "ci/lint: one install of yamllint" "$(grep -cE 'yamllint==[0-9.]+' ci/lint)" 1

# ci/lint runs check-local.sh once in the runner's locale and once under en_US.UTF-8, both with
# REQUIRE_TOOLS exported, so a missing ShellCheck or yamllint fails CI instead of skipping.
expect_equal "ci/lint: exports REQUIRE_TOOLS='shellcheck yamllint'" \
  "$(grep -cxE "export PATH REQUIRE_TOOLS='shellcheck yamllint'" ci/lint)" 1
expect_equal "ci/lint: check-local.sh runs once in the runner's locale" \
  "$(grep -cxE ' *bash scripts/check-local\.sh \|\| status=1' ci/lint)" 1
expect_equal "ci/lint: check-local.sh runs once under en_US.UTF-8" \
  "$(grep -cxE ' *LC_ALL=en_US\.UTF-8 bash scripts/check-local\.sh \|\| status=1' ci/lint)" 1
expect_equal "ci/lint: every run of check-local.sh is one of those two" \
  "$(grep -cE 'bash scripts/check-local\.sh' ci/lint)" 2

# The real-Docker watchdog check reuses ci/test's Debian image for the updater harnesses;
# Dependabot bumps neither pin, so a hand bump of one must take the other along.
expect_equal "debian:12 digest in mount-watchdog-real.sh and ci/test" \
  "$(grep -oE 'debian:12@sha256:[0-9a-f]{64}' scripts/ci/mount-watchdog-real.sh | sort -u)" \
  "$(grep -oE 'debian:12@sha256:[0-9a-f]{64}' ci/test | sort -u)"

# Each real-Docker check runs once in the runner's locale and once under en_US.UTF-8, which
# `sudo env "LC_ALL=..."` carries to the script whatever sudoers keeps.
# The watchdog runs under `timeout -k 30 300` inside sudo, so a hang ends and its KILL reaches the
# root shell; the preflight runs without one.
for script in preflight-real.sh mount-watchdog-real.sh; do
  limit=''
  [[ $script == mount-watchdog-real.sh ]] && limit='timeout -k 30 300 '
  expect_equal "ci/system: $script runs once in the runner's locale" \
    "$(grep -cE "^ +sudo env \"PATH=\\\$PATH\" ${limit}bash scripts/ci/${script//./\\.}\$" ci/system)" 1
  expect_equal "ci/system: $script runs once with sudo env passing LC_ALL=en_US.UTF-8" \
    "$(grep -cE "^ +sudo env \"LC_ALL=en_US\.UTF-8\" \"PATH=\\\$PATH\" ${limit}bash scripts/ci/${script//./\\.}\$" ci/system)" 1
  expect_equal "ci/system: every run of $script is one of those two" \
    "$(grep -cE "bash scripts/ci/${script//./\\.}" ci/system)" 2
done
# A harness that set the locale itself would turn the en_US run into a second C run unseen.
expect_equal "no real-Docker harness sets the locale for the whole run" \
  "$(grep -cE '^[[:space:]]*(export[[:space:]]+)?(LC_ALL|LC_COLLATE|LANG)=' \
       scripts/ci/preflight-real.sh scripts/ci/mount-watchdog-real.sh scripts/ci/update-release-lib.sh \
     | awk -F: '{ n += $NF } END { print n }')" 0

if (( FAILED )); then
  exit 1
fi
echo "consistency: $CHECKS checks passed"
