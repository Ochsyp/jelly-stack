#!/bin/bash

# -------------------------------------------------------
# Firewall harness
#
# Runs host/update-firewall.sh against stubs of iptables, ip6tables, docker, flock and sleep,
# then checks what each run leaves behind: the DOCKER-USER rules a full run builds, the chain a
# boot run closes even when it gives up, the old rules a later run keeps, the restore after a
# failure or a signal, and that no step ever takes a catch-all DROP out of a closed chain. Needs
# no root, no Docker and no network, so check-local.sh runs it too: the script runs from a copy
# whose fixed paths point into a scratch folder. Exits 1 on a failed check.
#
#   bash scripts/ci/firewall-test.sh           every scenario
#   bash scripts/ci/firewall-test.sh --regen   rewrite firewall-expected.rules from a full run
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/host/update-firewall.sh"
EXPECTED="$ROOT/scripts/ci/firewall-expected.rules"

SCRATCH="$(mktemp -d)"
BIN="$SCRATCH/bin"
COPY="$SCRATCH/update-firewall.sh"
EXPECTED_RULES="$SCRATCH/expected.rules"
export FW_STATE="$SCRATCH/state"
mkdir "$BIN" "$FW_STATE"

# Every file sits directly in one of these folders, so they go without a recursive delete.
cleanup() {
  rm -f -- "${BIN:?}"/* "${FW_STATE:?}"/* "$COPY" "$EXPECTED_RULES"
  rmdir -- "$BIN" "$FW_STATE" "$SCRATCH"
}
trap cleanup EXIT

# =======================================================
#                        STUBS
# =======================================================
# Each stub keeps its state in files in $FW_STATE and logs its calls to $FW_STATE/calls. The
# chain stubs use bash builtins only: a run makes a few hundred calls.

# A chain is a file holding its rules the way `iptables -S` prints them. Inserts and deletes
# by position behave like iptables's, including its refusal of an index past the end. Every
# change to the IPv4 DOCKER-USER chain that takes a catch-all DROP out of a chain holding all
# of them is written to $FW_STATE/violations. Files in $FW_STATE inject faults: fail_insert
# (fail the Nth insert into DOCKER-USER), signal_insert ("N SIG": signal the script right after
# the Nth insert), fail_delete (fail the Nth delete from DOCKER-USER) and output_change (a rule
# that another tool adds to OUTPUT right after the first insert, as Docker changes its own
# chains while a run is under way). When a file trace exists, the IPv4 DOCKER-USER chain is added
# to it after every change, each copy closed by a line "--".
cat > "$BIN/iptables" <<'EOF'
#!/bin/bash
st="$FW_STATE"
fam=4
[[ "${0##*/}" == ip6tables ]] && fam=6
args=()
while (( $# )); do
  if [[ "$1" == -w ]]; then shift 2; else args+=("$1"); shift; fi
done
op="${args[0]}"
chain="${args[1]}"
spec=("${args[@]:2}")
f="$st/v$fam.$chain"
lines=()
[[ -e "$f" ]] && mapfile -t lines < "$f"
printf 'v%s %s %s %s\n' "$fam" "$op" "$chain" "${spec[*]}" >> "$st/calls"

closed() {
  local s l found subnets
  mapfile -t subnets < "$st/subnets"
  for s in "${subnets[@]}"; do
    found=0
    for l in "${lines[@]}"; do
      if [[ "$l" == "-A DOCKER-USER -s $s -j DROP" ]]; then found=1; break; fi
    done
    (( found )) || return 1
  done
}
watched=0
[[ $fam == 4 && $chain == DOCKER-USER ]] && watched=1
was_closed=0
if (( watched )) && closed; then was_closed=1; fi
save() {
  if (( ${#lines[@]} )); then printf '%s\n' "${lines[@]}" > "$f"; else : > "$f"; fi
  if (( was_closed )) && ! closed; then
    printf 'v%s %s %s %s\n' "$fam" "$op" "$chain" "${spec[*]}" >> "$st/violations"
  fi
  if (( watched )) && [[ -e "$st/trace" ]]; then printf '%s\n' "${lines[@]}" -- >> "$st/trace"; fi
}

case "$op" in
  -C)
    rule="-A $chain ${spec[*]}"
    for l in "${lines[@]}"; do [[ "$l" == "$rule" ]] && exit 0; done
    exit 1
    ;;
  -A)
    lines+=("-A $chain ${spec[*]}")
    save
    ;;
  -I)
    n=1
    if [[ "${spec[0]:-}" =~ ^[0-9]+$ ]]; then n="${spec[0]}"; spec=("${spec[@]:1}"); fi
    if (( n > ${#lines[@]} + 1 )); then echo 'iptables: Index of insertion too big.' >&2; exit 1; fi
    count=0
    if (( watched )); then
      [[ -e "$st/inserts" ]] && read -r count < "$st/inserts"
      count=$(( count + 1 ))
      echo "$count" > "$st/inserts"
      if [[ -e "$st/fail_insert" ]]; then
        read -r at < "$st/fail_insert"
        if [[ "$at" == "$count" ]]; then echo 'iptables: injected failure.' >&2; exit 1; fi
      fi
    fi
    lines=("${lines[@]:0:n-1}" "-A $chain ${spec[*]}" "${lines[@]:n-1}")
    save
    if (( watched )) && [[ "$count" == 1 && -e "$st/output_change" ]]; then
      cat "$st/output_change" >> "$st/v4.OUTPUT"
    fi
    if (( watched )) && [[ -e "$st/signal_insert" ]]; then
      read -r at sig < "$st/signal_insert"
      if [[ "$at" == "$count" ]]; then read -r pid < "$st/pid"; kill -s "$sig" "$pid"; fi
    fi
    ;;
  -D)
    if [[ ! "${spec[0]:-}" =~ ^[0-9]+$ ]]; then echo 'stub iptables: -D takes a position here' >&2; exit 2; fi
    n="${spec[0]}"
    if (( n < 1 || n > ${#lines[@]} )); then echo 'iptables: Index of deletion too big.' >&2; exit 1; fi
    if (( watched )) && [[ -e "$st/fail_delete" ]]; then
      dcount=0
      [[ -e "$st/deletes" ]] && read -r dcount < "$st/deletes"
      dcount=$(( dcount + 1 ))
      echo "$dcount" > "$st/deletes"
      read -r at < "$st/fail_delete"
      if [[ "$at" == "$dcount" ]]; then echo 'iptables: Resource temporarily unavailable.' >&2; exit 4; fi
    fi
    lines=("${lines[@]:0:n-1}" "${lines[@]:n}")
    save
    ;;
  -F)
    lines=()
    save
    ;;
  -S)
    if [[ $chain == OUTPUT ]]; then echo '-P OUTPUT ACCEPT'; else echo "-N $chain"; fi
    if (( ${#lines[@]} )); then printf '%s\n' "${lines[@]}"; fi
    ;;
  *)
    echo "stub iptables: $op is not stubbed" >&2
    exit 2
    ;;
esac
exit 0
EOF
cp "$BIN/iptables" "$BIN/ip6tables"

# The IPv4 filter table's two chains this script cares about, in iptables-save format.
cat > "$BIN/iptables-save" <<'EOF'
#!/bin/bash
st="$FW_STATE"
echo '*filter'
echo ':OUTPUT ACCEPT [0:0]'
echo ':DOCKER-USER - [0:0]'
for c in OUTPUT DOCKER-USER; do
  [[ -s "$st/v4.$c" ]] && cat "$st/v4.$c"
done
echo 'COMMIT'
EOF

# Replaces both chains with the rules in the input. With --noflush it leaves every chain alone
# except a user chain the input declares, which it replaces, as iptables does. A file
# fail_restore makes it fail.
cat > "$BIN/iptables-restore" <<'EOF'
#!/bin/bash
st="$FW_STATE"
echo 'v4 restore' >> "$st/calls"
if [[ -e "$st/fail_restore" ]]; then echo 'iptables-restore: injected failure.' >&2; exit 1; fi
mapfile -t input
drops() {
  local s l found subnets
  mapfile -t subnets < "$st/subnets"
  for s in "${subnets[@]}"; do
    found=0
    for l in "$@"; do
      if [[ "$l" == "-A DOCKER-USER -s $s -j DROP" ]]; then found=1; break; fi
    done
    (( found )) || return 1
  done
}
old=()
[[ -e "$st/v4.DOCKER-USER" ]] && mapfile -t old < "$st/v4.DOCKER-USER"
noflush=0
[[ "${1:-}" == --noflush ]] && noflush=1
out=()
dock=()
declared=0
for l in "${input[@]}"; do
  [[ "$l" == ':DOCKER-USER '* ]] && declared=1
  [[ "$l" == "-A OUTPUT "* ]] && out+=("$l")
  [[ "$l" == "-A DOCKER-USER "* ]] && dock+=("$l")
done
if (( ! noflush || declared )) && drops "${old[@]}" && ! drops "${dock[@]}"; then echo 'v4 restore' >> "$st/violations"; fi
if (( ! noflush )); then
  if (( ${#out[@]} )); then printf '%s\n' "${out[@]}" > "$st/v4.OUTPUT"; else : > "$st/v4.OUTPUT"; fi
fi
if (( ! noflush || declared )); then
  if (( ${#dock[@]} )); then printf '%s\n' "${dock[@]}" > "$st/v4.DOCKER-USER"; else : > "$st/v4.DOCKER-USER"; fi
fi
EOF

# Containers, their addresses and Squid's readiness come from files: containers (one name a
# line), ips ("name network address"), fixed (the same, for the addresses Compose pins, which
# Docker knows while the container is down), subnet_monitoring and squid_ready. Faults: signal_exec
# ("N SIG") signals the script during the Nth `docker exec`; hang_cmd (a subcommand) makes the
# first call of it never answer, as on a wedged engine; slow_inspect and slow_exec make every
# wait probe hang until the script's `timeout 10` kills it; move_squid gives Squid new addresses
# (.45) at the second `docker exec`, as a Squid that restarts during the wait; restart_fail
# fails `docker restart`.
cat > "$BIN/docker" <<'EOF'
#!/bin/bash
st="$FW_STATE"
printf 'docker %s\n' "$*" >> "$st/calls"
mapfile -t containers < "$st/containers"
mapfile -t ips < "$st/ips"
has() {
  local c
  for c in "${containers[@]}"; do [[ "$c" == "$1" ]] && return 0; done
  return 1
}
cmd="$1"
shift
if [[ -e "$st/hang_cmd" && "$(cat "$st/hang_cmd")" == "$cmd" ]]; then
  rm -f "$st/hang_cmd"
  exec /usr/bin/sleep 3600
fi
case "$cmd" in
  inspect)
    if [[ "${1:-}" == -f ]]; then
      fmt="$2"
      shift 2
      if [[ "$fmt" == *'.Name'* ]]; then
        for c in "$@"; do
          has "$c" || continue
          line="/$c"
          for e in "${ips[@]}"; do
            read -r name net ip <<< "$e"
            [[ "$name" == "$c" ]] && line+=" $net=$ip"
          done
          echo "$line"
        done
        exit 0
      fi
      want="${fmt#*Networks \"}"
      want="${want%%\"*}"
      has "${1:-}" || exit 1
      if [[ "$fmt" == *IPAMConfig* ]]; then mapfile -t ips < "$st/fixed"; fi
      for e in "${ips[@]}"; do
        read -r name net ip <<< "$e"
        if [[ "$name" == "$1" && "$net" == "$want" ]]; then echo "$ip"; exit 0; fi
      done
      exit 1
    fi
    if [[ -e "$st/slow_inspect" ]]; then /usr/bin/sleep 12; fi
    for c in "$@"; do
      has "$c" || { echo "Error: No such object: $c" >&2; exit 1; }
    done
    echo '[]'
    ;;
  network)
    read -r s < "$st/subnet_monitoring"
    echo "$s"
    ;;
  ps)
    declare -A seen
    for e in "${ips[@]}"; do
      read -r name _ <<< "$e"
      [[ -n "${seen[$name]:-}" ]] && continue
      seen[$name]=1
      echo "$name"
    done
    ;;
  exec)
    count=0
    [[ -e "$st/execs" ]] && read -r count < "$st/execs"
    count=$(( count + 1 ))
    echo "$count" > "$st/execs"
    if [[ -e "$st/signal_exec" ]]; then
      read -r at sig < "$st/signal_exec"
      if [[ "$at" == "$count" ]]; then read -r pid < "$st/pid"; kill -s "$sig" "$pid"; fi
    fi
    if [[ -e "$st/slow_exec" ]]; then /usr/bin/sleep 12; fi
    if [[ -e "$st/move_squid" && "$count" == 2 ]]; then
      sed -i -E 's/^(squid [^ ]* (192\.0\.2|198\.51\.100|203\.0\.113)\.)25$/\145/' "$st/ips"
      touch "$st/squid_ready"
    fi
    [[ -e "$st/squid_ready" ]]
    ;;
  restart)
    if [[ -e "$st/restart_fail" ]]; then echo 'Error response from daemon: injected failure' >&2; exit 1; fi
    echo "$1"
    ;;
  *)
    echo "stub docker: $cmd is not stubbed" >&2
    exit 2
    ;;
esac
EOF

# A file lock_held stands for another run holding the firewall lock.
cat > "$BIN/flock" <<'EOF'
#!/bin/bash
[[ ! -e "$FW_STATE/lock_held" ]]
EOF

# Every wait in the script counts the seconds it asked for, so a sleep that returns at once
# lets a timeout run out in no time.
cat > "$BIN/sleep" <<'EOF'
#!/bin/bash
exit 0
EOF

chmod +x "$BIN"/*

# =======================================================
#                       FIXTURE
# =======================================================

NET_INT=jelly-stack_jelly_internal
NET_LAN=jelly-stack_proxy_lan
NET_MON=jelly-stack_monitoring
SUBNETS=(192.0.2.0/24 198.51.100.0/24 203.0.113.0/24)

# Each service with the last octet of its addresses and the networks it is on: i for
# jelly_internal (192.0.2.x), l for proxy_lan (198.51.100.x), m for monitoring (203.0.113.x).
CONTAINERS=(
  'jellyfin 10 i' 'seerr 11 i' 'youtube-manager 12 il' 'youtube-worker 13 il'
  'bgutil-provider 14 il' 'qbittorrent 15 il' 'jackett 16 i' 'radarr 17 i' 'sonarr 18 i'
  'bazarr 19 i' 'prowlarr 20 i' 'tdarr 21 i' 'tdarr-node 22 i' 'flaresolverr 23 i'
  'cloudflared 24 ilm' 'squid 25 ilm' 'nginx 26 ilm' 'pihole 27 lm' 'prometheus 28 m'
  'grafana 29 m' 'cadvisor 30 m' 'node-exporter 31 m' 'blackbox-exporter 32 ilm'
  'pihole-exporter 33 m' 'loki 34 m' 'promtail 35 m'
)

# A healthy stack after a boot: every container up, Squid listening, both OUTPUT chains
# holding one rule of some other tool, and Docker's RETURN alone in DOCKER-USER.
write_fixture() {
  local entry name host nets
  : > "$FW_STATE/containers"
  : > "$FW_STATE/ips"
  for entry in "${CONTAINERS[@]}"; do
    read -r name host nets <<< "$entry"
    echo "$name" >> "$FW_STATE/containers"
    if [[ $nets == *i* ]]; then echo "$name $NET_INT 192.0.2.$host" >> "$FW_STATE/ips"; fi
    if [[ $nets == *l* ]]; then echo "$name $NET_LAN 198.51.100.$host" >> "$FW_STATE/ips"; fi
    if [[ $nets == *m* ]]; then echo "$name $NET_MON 203.0.113.$host" >> "$FW_STATE/ips"; fi
  done
  printf '%s\n' "${SUBNETS[@]}" > "$FW_STATE/subnets"
  echo "${SUBNETS[2]}" > "$FW_STATE/subnet_monitoring"
  printf 'SUBNET_SERVICES=%s\nSUBNET_LAN=%s\nTUNNEL_TOKEN=not-a-secret\n' "${SUBNETS[0]}" "${SUBNETS[1]}" > "$FW_STATE/env"
  printf '%s\n' "qbittorrent $NET_LAN 198.51.100.15" "pihole $NET_LAN 198.51.100.27" > "$FW_STATE/fixed"
  touch "$FW_STATE/squid_ready"
  echo 'stale' > "$FW_STATE/applied"
  echo '-A OUTPUT -o lo -j ACCEPT' > "$FW_STATE/v4.OUTPUT"
  echo '-A OUTPUT -o lo -j ACCEPT' > "$FW_STATE/v6.OUTPUT"
  echo '-A DOCKER-USER -j DROP' > "$FW_STATE/v6.DOCKER-USER"
  echo '-A DOCKER-USER -j RETURN' > "$FW_STATE/v4.DOCKER-USER"
  : > "$FW_STATE/calls"
}

# The script with its six fixed paths moved into the scratch folder. Matched as whole lines,
# so a changed line fails here instead of letting a run touch the real paths.
make_copy() {
  awk -v bin="$BIN" -v st="$FW_STATE" '
    $0 == "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH" { print "PATH=" bin ":$PATH"; n++; next }
    $0 == "LOGFILE=\"/var/log/update-firewall.log\"" { print "LOGFILE=\"" st "/log\""; n++; next }
    $0 == "APPLIED_FILE=\"/run/jelly-stack-firewall.applied\"" { print "APPLIED_FILE=\"" st "/applied\""; n++; next }
    $0 == "FIREWALL_LOCK=\"/run/jelly-stack-firewall.lock\"" { print "FIREWALL_LOCK=\"" st "/lock\""; n++; next }
    $0 == "ENV_FILE=/srv/jelly-stack/.env" { print "ENV_FILE=" st "/env"; n++; next }
    index($0, "mktemp /tmp/jelly-firewall-XXXXXX.rules") { sub(/\/tmp\/jelly-firewall-/, st "/jelly-firewall-"); n++ }
    { print }
    END { if (n != 6) { print "replaced " n + 0 " of the 6 fixed paths" > "/dev/stderr"; exit 1 } }' "$SCRIPT" > "$COPY"
}

# Run the copy with "$@"; RC gets its exit status. The pid file lets a stub signal the run.
# Bounded, so a run that hangs fails its case instead of holding CI to GitHub's 6-hour limit.
run_fw() {
  timeout 300 bash -c 'echo "$$" > "$FW_STATE/pid"; exec bash "$@"' _ "$COPY" "$@" > "$FW_STATE/out" 2>&1
  RC=$?
  [[ "$RC" != 124 ]] || fail 'the run did not end within 300s'
}

# =======================================================
#                       CHECKS
# =======================================================

FAILURES=0
CASE=''
CASE_OK=1

begin() {
  CASE="$1"
  CASE_OK=1
  rm -f -- "${FW_STATE:?}"/*
  write_fixture
}
fail() {
  echo "FAIL  $CASE: $*"
  FAILURES=$(( FAILURES + 1 ))
  CASE_OK=0
}
end() {
  if (( CASE_OK )); then
    echo "PASS  $CASE"
  else
    sed 's/^/      /' "$FW_STATE/out" | tail -n 15
  fi
}

expect_rc() { [[ "$RC" == "$1" ]] || fail "exit status $RC, expected $1"; }
expect_failed() { [[ "$RC" != 0 ]] || fail 'exit status 0, expected a failure'; }
expect_chain() {
  diff "$1" "$FW_STATE/v4.DOCKER-USER" > "$FW_STATE/diff" ||
    fail "DOCKER-USER differs from $2: $(head -n 6 "$FW_STATE/diff" | tr '\n' ' ')"
}
expect_log() { grep -qF -- "$1" "$FW_STATE/log" 2>/dev/null || fail "the log lacks: $1"; }
expect_no_log() { ! grep -qF -- "$1" "$FW_STATE/log" 2>/dev/null || fail "the log has: $1"; }
expect_closed() {
  local s
  for s in "${SUBNETS[@]}"; do
    grep -qxF -- "-A DOCKER-USER -s $s -j DROP" "$FW_STATE/v4.DOCKER-USER" || fail "DOCKER-USER lacks the DROP for $s"
  done
}
expect_never_opened() {
  [[ ! -s "$FW_STATE/violations" ]] || fail "a step took a catch-all DROP out: $(head -n 3 "$FW_STATE/violations" | tr '\n' ' ')"
}
expect_untouched() {
  ! grep -qE '^v4 -(A|I|D|F) DOCKER-USER' "$FW_STATE/calls" || fail 'the run changed DOCKER-USER'
}
# What the chains in file $1 (one, or several that each end in a line "--") do with the first
# packet from $2 to $3, protocol $4, port $5: one verdict per chain. RETURN means no rule matched,
# so Docker's own rules let the packet through. The conntrack rule never matches a first packet.
verdicts() {
  awk -v src="$2" -v dst="$3" -v proto="$4" -v port="$5" '
    function num(ip,  o) { split(ip, o, "."); return ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4] }
    function inside(ip, range,  r, size) {
      split(range "/32", r, "/")
      size = 2 ^ (32 - r[2])
      return int(num(ip) / size) == int(num(r[1]) / size)
    }
    $0 == "--" { print (done ? done : "RETURN"); done = ""; open = 0; next }
    { open = 1 }
    done { next }
    {
      hit = 1
      for (i = 3; i < NF; i += 2) {
        if ($i == "-s") hit = hit && inside(src, $(i + 1))
        else if ($i == "-d") hit = hit && inside(dst, $(i + 1))
        else if ($i == "-p") hit = hit && $(i + 1) == proto
        else if ($i == "--dport") hit = hit && $(i + 1) == port
        else if ($i == "-m") hit = 0
        else if ($i == "-j") { if (hit) done = $(i + 1) }
        else if (hit) { done = "UNKNOWN-" $i }
      }
    }
    END { if (open) print (done ? done : "RETURN") }' "$1"
}
expect_verdict() {
  local got
  got="$(verdicts "$FW_STATE/v4.DOCKER-USER" "$2" "$3" "$4" "$5")"
  [[ "$got" == "$1" ]] || fail "$2 to $3 $4/$5: $got, expected $1"
}
# The address just before the range $1 (such as 10/8), its first, its last and the one after it.
range_edges() {
  local base size a=0 b=0 n
  IFS=./ read -r a b _ <<< "${1%/*}.0.0"
  base=$(( (a << 24) + (b << 16) ))
  size=$(( 1 << (32 - ${1#*/}) ))
  for n in $(( base - 1 )) "$base" $(( base + size - 1 )) $(( base + size )); do
    printf '%d.%d.%d.%d\n' $(( n >> 24 )) $(( n >> 16 & 255 )) $(( n >> 8 & 255 )) $(( n & 255 ))
  done
}
expect_no_snapshot() {
  ! compgen -G "$FW_STATE/jelly-firewall-*" > /dev/null || fail 'the snapshot file was left behind'
}

if ! make_copy; then
  echo 'FAIL  copy: a fixed path in host/update-firewall.sh changed; update make_copy'
  exit 1
fi

# --regen: one full run from a boot, written out as the expected rules.
if [[ "${1:-}" == --regen ]]; then
  begin regen
  run_fw
  if [[ "$RC" != 0 ]]; then echo "the run failed with $RC:"; tail -n 20 "$FW_STATE/out"; exit 1; fi
  {
    echo '# DOCKER-USER after a full run of host/update-firewall.sh against the fixture in'
    echo '# scripts/ci/firewall-test.sh. Regenerate with: bash scripts/ci/firewall-test.sh --regen'
    cat "$FW_STATE/v4.DOCKER-USER"
  } > "$EXPECTED"
  echo "wrote $EXPECTED: $(grep -c . "$FW_STATE/v4.DOCKER-USER") rules"
  exit 0
fi

grep -v '^#' "$EXPECTED" > "$EXPECTED_RULES"

# The previous run's rules with one stale rule among them and Docker's RETURN after them.
previous_rules() {
  head -n 1 "$EXPECTED_RULES"
  echo '-A DOCKER-USER -s 192.0.2.250/32 -j ACCEPT'
  tail -n +2 "$EXPECTED_RULES"
  echo '-A DOCKER-USER -j RETURN'
}

begin 'boot: builds the expected rules'
run_fw
expect_rc 0
expect_chain "$EXPECTED_RULES" 'the expected rules'
grep -qxF -- '-A OUTPUT -o lo -j ACCEPT' "$FW_STATE/v4.OUTPUT" || fail 'the IPv4 OUTPUT chain lost its rule'
grep -qxF -- '-A OUTPUT -o lo -j ACCEPT' "$FW_STATE/v6.OUTPUT" || fail 'the IPv6 OUTPUT chain lost its rule'
[[ ! -s "$FW_STATE/v6.DOCKER-USER" ]] || fail 'the IPv6 DOCKER-USER chain is not empty'
expect_log 'Firewall rules applied successfully.'
expect_no_log '[ERROR]'
grep -qx 'docker restart seerr' "$FW_STATE/calls" || fail 'seerr was not restarted'
expect_no_snapshot
applied="$(cat "$FW_STATE/applied")"
run_fw --fingerprint
[[ "$applied" != stale && "$applied" == "$(cat "$FW_STATE/out")" ]] || fail 'the applied file does not hold the fingerprint'
end

begin 'rerun: replaces every old rule and never opens the chain'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
run_fw
expect_rc 0
expect_chain "$EXPECTED_RULES" 'the expected rules'
expect_never_opened
end

# qBittorrent's address on proxy_lan, and the ranges it must not reach: the three private ones,
# link-local, and the shared range that VPNs and providers use.
QBT=198.51.100.15
PRIVATE_RANGES=(10/8 172.16/12 192.168/16 169.254/16 100.64/10)

# The previous run's rules as they were before qBittorrent's rules named a destination.
rules_before_private_drops() {
  previous_rules | awk -v q="$QBT" '!($3 == "-s" && $4 == q && $5 == "-d")'
}

begin 'an update from the rules without them: qBittorrent loses the private ranges for good'
rules_before_private_drops > "$FW_STATE/v4.DOCKER-USER"
cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
: > "$FW_STATE/trace"
run_fw
expect_rc 0
expect_chain "$EXPECTED_RULES" 'the expected rules'
expect_never_opened
for range in "${PRIVATE_RANGES[@]}"; do
  mapfile -t edge < <(range_edges "$range")
  for proto in udp tcp; do
    [[ "$(verdicts "$FW_STATE/before" "$QBT" "${edge[1]}" "$proto" 445)" == ACCEPT ]] || fail "the old rules already dropped $range"
    expect_verdict DROP "$QBT" "${edge[1]}" "$proto" 445
    expect_verdict DROP "$QBT" "${edge[2]}" "$proto" 51413
    expect_verdict ACCEPT "$QBT" "${edge[0]}" "$proto" 51413
    expect_verdict ACCEPT "$QBT" "${edge[3]}" "$proto" 51413
    # After every single change of the run: once dropped, never let through again.
    verdicts "$FW_STATE/trace" "$QBT" "${edge[1]}" "$proto" 445 |
      awk '$0 == "DROP" { d = 1; next } d { bad = 1 } END { exit bad || !d }' || fail "a step of the run left $range open to qBittorrent ($proto)"
  done
done
# Its lookups go to Pi-hole, whose real address is a private one, so that rule has to come first.
dns_line="$(grep -nxF -- "-A DOCKER-USER -s $QBT -d 198.51.100.27 -p udp --dport 53 -j ACCEPT" "$FW_STATE/v4.DOCKER-USER" | cut -d: -f1)"
drop_line="$(grep -nxF -- "-A DOCKER-USER -s $QBT -d ${PRIVATE_RANGES[0]} -j DROP" "$FW_STATE/v4.DOCKER-USER" | cut -d: -f1)"
(( ${dns_line:-0} > 0 && ${dns_line:-0} < ${drop_line:-0} )) || fail "the Pi-hole rule (line ${dns_line:-none}) is not above the first DROP (line ${drop_line:-none})"
# Squid, and what comes in from nginx, Sonarr and Radarr, is treated as before.
expect_verdict ACCEPT 192.0.2.15 192.0.2.25 tcp 3128
for client in "192.0.2.26 192.0.2.15" "198.51.100.26 $QBT" "192.0.2.17 192.0.2.15" "192.0.2.18 192.0.2.15"; do
  read -r src dst <<< "$client"
  expect_verdict "$(verdicts "$FW_STATE/before" "$src" "$dst" tcp 8080)" "$src" "$dst" tcp 8080
done
end

# The insert that writes a rule: four close the chain first, then the rules follow in order.
insert_of() { echo $(( $(grep -nxF -- "$1" "$EXPECTED_RULES" | cut -d: -f1) + 3 )); }

for rule in "-d 192.168/16 -j DROP" "-p udp -j ACCEPT" "-p tcp -j ACCEPT"; do
  begin "a run fails at qBittorrent's rule '$rule': restores the old rules"
  rules_before_private_drops > "$FW_STATE/v4.DOCKER-USER"
  cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
  insert_of "-A DOCKER-USER -s $QBT $rule" > "$FW_STATE/fail_insert"
  run_fw
  expect_failed
  last="$(grep '^v4 -I DOCKER-USER' "$FW_STATE/calls" | tail -n 1)"
  [[ "$last" == *" -s $QBT $rule" ]] || fail "the run failed at another rule: $last"
  expect_chain "$FW_STATE/before" 'the rules before the run'
  expect_never_opened
  expect_log 'Restored the ruleset'
  end
done

begin 'Squid never listens: changes nothing'
cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
rm -f "$FW_STATE/squid_ready"
run_fw
expect_failed
expect_chain "$EXPECTED_RULES" 'the rules before the run'
expect_untouched
expect_log '[ERROR]'
[[ "$(cat "$FW_STATE/applied")" == stale ]] || fail 'the applied file changed'
expect_no_snapshot
end

begin 'a core container is missing: changes nothing'
cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
sed -i '/^seerr$/d; /^seerr /d' "$FW_STATE/containers" "$FW_STATE/ips"
run_fw
expect_failed
expect_chain "$EXPECTED_RULES" 'the rules before the run'
expect_untouched
expect_log '[ERROR]'
end

for name in loki jellyfin; do
  begin "$name has no address: changes nothing"
  cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
  sed -i "/^$name /d" "$FW_STATE/ips"
  run_fw
  expect_failed
  expect_chain "$EXPECTED_RULES" 'the rules before the run'
  expect_untouched
  expect_log "No address for $name"
  expect_log '[ERROR]'
  end
done

# What a run that gives up after a boot must still leave: the DROPs, and a way out for the four
# services that have one of their own.
expect_closed_with_ways_out() {
  expect_closed
  expect_never_opened
  expect_verdict DROP 192.0.2.17 233.252.0.1 tcp 443
  expect_verdict ACCEPT "$QBT" 233.252.0.1 tcp 51413
  expect_verdict DROP "$QBT" "$(range_edges 192.168/16 | sed -n 2p)" tcp 445
  expect_verdict ACCEPT 198.51.100.27 233.252.0.1 udp 53
  expect_verdict ACCEPT 198.51.100.24 233.252.0.1 udp 7844
}

# The expected rules without those that name an address of container $1, given as its last octet.
rules_without() { grep -vE -- "(192\.0\.2|198\.51\.100|203\.0\.113)\.$1( |\$)" "$EXPECTED_RULES"; }

begin 'a boot with a container down: closes the chain, leaves out its rules and reports it'
sed -i '/^loki /d' "$FW_STATE/ips"
run_fw
expect_rc 1
rules_without 34 > "$FW_STATE/want"
expect_chain "$FW_STATE/want" 'the expected rules without the missing container'
expect_closed_with_ways_out
expect_verdict ACCEPT 198.51.100.25 233.252.0.1 tcp 443
expect_verdict ACCEPT 192.0.2.17 192.0.2.25 tcp 3128
expect_log 'No address for loki'
expect_log '[ERROR]'
[[ ! -e "$FW_STATE/applied" ]] || fail 'the applied file claims a complete run'
! grep -qx 'docker restart seerr' "$FW_STATE/calls" || fail 'seerr was restarted without its rules'
expect_no_snapshot
# The boot unit's next try: still down, and Squid has moved meanwhile.
sed -i -E 's/^(squid [^ ]* .*\.)25$/\145/' "$FW_STATE/ips"
run_fw
expect_rc 1
sed -E 's/((192\.0\.2|198\.51\.100|203\.0\.113)\.)25( |$)/\145\3/g' "$FW_STATE/want" > "$FW_STATE/want2"
expect_chain "$FW_STATE/want2" 'the partial rules with the new address of Squid'
expect_never_opened
# And once it is up.
sed -i -E 's/^(squid [^ ]* .*\.)45$/\125/' "$FW_STATE/ips"
echo "loki $NET_MON 203.0.113.34" >> "$FW_STATE/ips"
run_fw
expect_rc 0
expect_chain "$EXPECTED_RULES" 'the expected rules'
expect_never_opened
[[ -s "$FW_STATE/applied" ]] || fail 'the complete run left no applied file'
end

begin 'a boot where Squid never listens: the chain is closed all the same'
rm -f "$FW_STATE/squid_ready"
run_fw
expect_failed
expect_closed_with_ways_out
expect_log '[ERROR]'
expect_no_snapshot
end

begin 'a boot where a core container is missing: the chain is closed all the same'
sed -i '/^seerr$/d; /^seerr /d' "$FW_STATE/containers" "$FW_STATE/ips"
run_fw
expect_failed
expect_closed_with_ways_out
expect_log '[ERROR]'
end

# Their addresses are pinned in docker-compose.yml, so their rules need not wait for them.
begin 'a boot where qBittorrent and Pi-hole start late: their rules are in already'
sed -i '/^qbittorrent /d; /^pihole /d' "$FW_STATE/ips"
rm -f "$FW_STATE/squid_ready"
run_fw
expect_failed
expect_closed_with_ways_out
end

begin 'a boot run is stopped while it waits for Squid: the chain stays closed'
rm -f "$FW_STATE/squid_ready"
echo '2 TERM' > "$FW_STATE/signal_exec"
run_fw
expect_rc 143
expect_closed_with_ways_out
! grep -qx 'v4 restore' "$FW_STATE/calls" || fail 'the run restored the open chain from before it'
end

begin 'SIGTERM during the rebuild: restores the old rules'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
echo '12 TERM' > "$FW_STATE/signal_insert"
run_fw
expect_rc 143
expect_chain "$FW_STATE/before" 'the rules before the run'
expect_never_opened
expect_log '(signal TERM)'
expect_log 'Restored the ruleset'
expect_no_snapshot
end

# A dropped SSH session sends HUP and leaves stdout a hung-up terminal that fails every write;
# /dev/full fails them the same way.
begin 'SIGHUP during the rebuild, its terminal gone: restores the old rules'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
echo '12 HUP' > "$FW_STATE/signal_insert"
timeout 300 bash -c 'echo "$$" > "$FW_STATE/pid"; exec bash "$1"' _ "$COPY" > /dev/full 2> "$FW_STATE/out"
RC=$?
expect_rc 129
expect_chain "$FW_STATE/before" 'the rules before the run'
expect_never_opened
expect_log '(signal HUP)'
expect_log 'Restored the ruleset'
expect_no_snapshot
end

# A `| tee` or `| less` whose reader is gone: every write to stdout fails, and the run carries on.
begin 'stdout is a pipe nobody reads: the run completes'
{ timeout 300 bash -c 'echo "$$" > "$FW_STATE/pid"; exec bash "$1"' _ "$COPY"; echo "$?" > "$FW_STATE/rc"; } 2> "$FW_STATE/out" | true
RC="$(cat "$FW_STATE/rc")"
expect_rc 0
expect_chain "$EXPECTED_RULES" 'the expected rules'
expect_log 'Seerr restarted successfully.'
end

begin 'SIGINT while waiting for Squid: changes nothing'
cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
rm -f "$FW_STATE/squid_ready"
echo '2 INT' > "$FW_STATE/signal_exec"
run_fw
expect_rc 130
expect_chain "$EXPECTED_RULES" 'the rules before the run'
expect_untouched
expect_log '(signal INT)'
end

begin 'an iptables call fails during the rebuild: restores the old rules'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
echo 20 > "$FW_STATE/fail_insert"
run_fw
expect_failed
expect_chain "$FW_STATE/before" 'the rules before the run'
expect_never_opened
expect_log 'Restored the ruleset'
end

# A delete that stops early leaves old rules below the DROPs, where -C would find them and the
# run would end with every ACCEPT dead; the count after CLEAR must stop it.
begin 'a delete stops early: restores the old rules'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
echo 3 > "$FW_STATE/fail_delete"
run_fw
expect_failed
expect_chain "$FW_STATE/before" 'the rules before the run'
expect_never_opened
expect_log 'rules left after clearing'
end

# The monitoring network came back on a new range: the saved chain's DROP names the old one, so
# replaying it would reopen the new range that the partial chain already drops.
# The old range is a /25 of a documentation range, since the three /24s are the current networks.
# has_all_drops compares the rule text exactly, never the ranges, so the overlap changes nothing.
begin 'a subnet moved and the rebuild fails: keeps the partial chain'
previous_rules | sed 's|-s 203.0.113.0/24 -j DROP|-s 203.0.113.128/25 -j DROP|' > "$FW_STATE/v4.DOCKER-USER"
echo 20 > "$FW_STATE/fail_insert"
run_fw
expect_failed
expect_closed
expect_never_opened
expect_log 'lacked a catch-all DROP for a current subnet'
end

begin 'a restore puts back DOCKER-USER only'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
cp "$FW_STATE/v4.DOCKER-USER" "$FW_STATE/before"
echo '-A OUTPUT -d 192.0.2.7/32 -j ACCEPT' > "$FW_STATE/output_change"
echo 20 > "$FW_STATE/fail_insert"
run_fw
expect_failed
expect_chain "$FW_STATE/before" 'the rules before the run'
grep -qxF -- '-A OUTPUT -d 192.0.2.7/32 -j ACCEPT' "$FW_STATE/v4.OUTPUT" || fail 'the restore rewound a chain other than DOCKER-USER'
end

begin 'the restore fails as well: the chain stays closed'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
echo 20 > "$FW_STATE/fail_insert"
touch "$FW_STATE/fail_restore"
run_fw
expect_failed
expect_closed
expect_never_opened
expect_log 'Could not restore'
end

begin 'a boot run fails during the rebuild: the chain stays closed'
echo 20 > "$FW_STATE/fail_insert"
run_fw
expect_failed
expect_closed
expect_never_opened
! grep -qx 'v4 restore' "$FW_STATE/calls" || fail 'the run restored the open chain from before it'
end

begin 'docker exec hangs once: the timeout cuts it'
echo exec > "$FW_STATE/hang_cmd"
run_fw
expect_rc 0
expect_chain "$EXPECTED_RULES" 'the expected rules'
end

# Each probe hangs for its full 10 s, so a wait bounded by its sleeps alone would make 6 probes.
begin 'a hung engine: the container wait still ends on time'
cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
sed -i '/^seerr$/d; /^seerr /d' "$FW_STATE/containers" "$FW_STATE/ips"
touch "$FW_STATE/slow_inspect"
sed -i 's/^CONTAINER_WAIT=300$/CONTAINER_WAIT=6/' "$COPY"
run_fw
sed -i 's/^CONTAINER_WAIT=6$/CONTAINER_WAIT=300/' "$COPY"
expect_failed
expect_untouched
probes="$(grep -cx 'docker inspect squid jellyfin seerr cloudflared' "$FW_STATE/calls")"
[[ "$probes" == 1 ]] || fail "a 6 s wait made ${probes} probes of 10 s each, not 1"
end

begin 'a hung engine: the Squid wait still ends on time'
cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
rm -f "$FW_STATE/squid_ready"
touch "$FW_STATE/slow_exec"
sed -i 's/^SQUID_WAIT=300$/SQUID_WAIT=6/' "$COPY"
run_fw
sed -i 's/^SQUID_WAIT=6$/SQUID_WAIT=300/' "$COPY"
expect_failed
expect_untouched
probes="$(grep -c '^docker exec squid' "$FW_STATE/calls")"
[[ "$probes" == 1 ]] || fail "a 6 s wait made ${probes} probes of 10 s each, not 1"
end

# The rules must name the addresses the containers hold once Squid listens, not before.
begin 'Squid moves while the run waits for it: the rules name its new address'
rm -f "$FW_STATE/squid_ready"
touch "$FW_STATE/move_squid"
run_fw
expect_rc 0
grep -qxF -- '-A DOCKER-USER -s 192.0.2.10 -d 192.0.2.45 -p tcp --dport 3128 -j ACCEPT' "$FW_STATE/v4.DOCKER-USER" ||
  fail 'no proxy rule names the address Squid moved to'
! grep -qF -- '192.0.2.25' "$FW_STATE/v4.DOCKER-USER" || fail 'a rule names the address Squid left'
end

begin 'the seerr restart fails: keeps the new rules'
previous_rules > "$FW_STATE/v4.DOCKER-USER"
touch "$FW_STATE/restart_fail"
run_fw
expect_failed
expect_chain "$EXPECTED_RULES" 'the expected rules'
expect_never_opened
! grep -qx 'v4 restore' "$FW_STATE/calls" || fail 'the run restored the old rules after its own were complete'
expect_log 'failed during RESTART-SEERR'
[[ "$(cat "$FW_STATE/applied")" == stale ]] || fail 'the applied file changed'
end

begin 'another run holds the lock: changes nothing'
cp "$EXPECTED_RULES" "$FW_STATE/v4.DOCKER-USER"
touch "$FW_STATE/lock_held"
run_fw
expect_rc 1
expect_chain "$EXPECTED_RULES" 'the rules before the run'
expect_untouched
expect_log 'held the lock'
end

begin 'read-only modes: print and change nothing'
run_fw --fingerprint
expect_rc 0
[[ "$(grep -c . "$FW_STATE/out")" == "${#CONTAINERS[@]}" ]] || fail '--fingerprint does not print one line per container'
run_fw --applied
expect_rc 0
[[ "$(cat "$FW_STATE/out")" == stale ]] || fail '--applied does not print the applied file'
[[ ! -e "$FW_STATE/log" ]] || fail 'a read-only mode wrote the log'
! grep -qE '^v[46] ' "$FW_STATE/calls" || fail 'a read-only mode called iptables'
expect_no_snapshot
end

echo
if (( FAILURES )); then
  echo "$FAILURES firewall check(s) failed."
  exit 1
fi
echo 'All firewall checks passed.'
