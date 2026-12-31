#!/bin/bash

# -------------------------------------------------------
# Firewall harness
#
# Runs host/update-firewall.sh against stubs of iptables, ip6tables, docker, flock and sleep, then
# checks what each run leaves behind: the rules, in one transaction; the old rules when the new
# ones do not load; and the addresses it records for the Squid watchdog. Needs no root, no Docker
# and no network, so check-local.sh runs it too: the script runs from a copy whose fixed paths
# point into a scratch folder. firewall-real.sh sends real traffic through the same rules.
# Exits 1 on a failed check.
#
#   bash scripts/ci/firewall-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/host/update-firewall.sh"

SCRATCH="$(mktemp -d)" && [[ "$SCRATCH" == /?*/?* && -d "$SCRATCH" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
BIN="$SCRATCH/bin"
COPY="$SCRATCH/update-firewall.sh"
export FW_STATE="$SCRATCH/state"
STACK="$SCRATCH/stack"
mkdir -p "$BIN" "$FW_STATE" "$STACK/squid"
trap 'rm -rf -- "${SCRATCH:?}"' EXIT

# =======================================================
#                        STUBS
# =======================================================
# Each stub keeps its state in files in $FW_STATE and logs its calls to $FW_STATE/calls. A chain is
# a file that holds its rules as `iptables -S` prints them.

# Without a file v4.DOCKER-USER the chain does not exist.
cat > "$BIN/iptables" <<'STUB'
#!/bin/bash
st="$FW_STATE"
fam=4
[[ "${0##*/}" == ip6tables ]] && fam=6
echo "v$fam $*" >> "$st/calls"
f="$st/v$fam.DOCKER-USER"
case "$*" in
  '-w 10 -S DOCKER-USER')
    if [[ ! -e "$f" ]]; then echo 'iptables: No chain/target/match by that name.' >&2; exit 1; fi
    echo '-N DOCKER-USER'
    cat "$f"
    ;;
  '-w 10 -F DOCKER-USER') : > "$f" ;;
  *) echo "stub iptables: $* is not stubbed" >&2; exit 2 ;;
esac
STUB
cp "$BIN/iptables" "$BIN/ip6tables"

# Takes one filter table that declares DOCKER-USER and nothing else, and replaces that chain as a
# whole. A file fail_restore makes it refuse the input and change nothing, as iptables does.
cat > "$BIN/iptables-restore" <<'STUB'
#!/bin/bash
st="$FW_STATE"
echo "v4 restore $*" >> "$st/calls"
mapfile -t input
if [[ -e "$st/fail_restore" ]]; then printf '%s\n' 'iptables-restore: injected' 'failure' >&2; exit 1; fi
n=${#input[@]}
if [[ "$*" != '--noflush --wait=10' || "${input[0]}" != '*filter' || "${input[1]}" != ':DOCKER-USER - [0:0]' || "${input[n-1]}" != COMMIT ]]; then
  echo 'stub iptables-restore: not one transaction on DOCKER-USER alone' >&2
  exit 2
fi
for l in "${input[@]:2:n-3}"; do
  [[ "$l" == '-A DOCKER-USER '* ]] || { echo "stub iptables-restore: unexpected line: $l" >&2; exit 2; }
done
printf '%s\n' "${input[@]:2:n-3}" > "$st/v4.DOCKER-USER"
STUB

# Containers come from a file containers: "name running network=address ...". subnet_monitoring and
# squid_ready are files too. Faults: signal_exec ("N SIG") signals the script during the Nth
# `docker exec`; hang_exec makes the first one never answer, as on a wedged engine; slow_exec makes
# every one hang until the script's `timeout 10` kills it; no_inspect holds how many calls of
# `docker inspect` fail; move_worker gives youtube-worker a new address at the second `docker exec`
# and lets Squid listen.
cat > "$BIN/docker" <<'STUB'
#!/bin/bash
st="$FW_STATE"
printf 'docker %s\n' "$*" >> "$st/calls"
cmd="$1"
shift
case "$cmd" in
  inspect)
    left=0
    [[ -e "$st/no_inspect" ]] && read -r left < "$st/no_inspect"
    if (( left > 0 )); then echo $(( left - 1 )) > "$st/no_inspect"; echo 'injected failure' >&2; exit 1; fi
    [[ "$1" == -f && "$2" == '{{if .State.Running}}{{.Name}}'* ]] || { echo 'stub docker: another inspect' >&2; exit 2; }
    shift 2
    rc=0
    for want in "$@"; do
      found=0
      while read -r name running nets; do
        [[ "$name" == "$want" ]] || continue
        found=1
        if [[ "$running" == true ]]; then echo "/$name $nets"; else echo; fi
      done < "$st/containers"
      if (( ! found )); then echo "Error: No such object: $want" >&2; rc=1; fi
    done
    exit "$rc"
    ;;
  network)
    cat "$st/subnet_monitoring"
    ;;
  exec)
    count=0
    [[ -e "$st/execs" ]] && read -r count < "$st/execs"
    count=$(( count + 1 ))
    echo "$count" > "$st/execs"
    if [[ -e "$st/hang_exec" ]]; then rm -f "$st/hang_exec"; exec /usr/bin/sleep 3600; fi
    if [[ -e "$st/signal_exec" ]]; then
      read -r at sig < "$st/signal_exec"
      if [[ "$at" == "$count" ]]; then read -r pid < "$st/pid"; kill -s "$sig" "$pid"; fi
    fi
    if [[ -e "$st/slow_exec" ]]; then /usr/bin/sleep 12; fi
    if [[ -e "$st/move_worker" && "$count" == 2 ]]; then
      sed -i '/^youtube-worker /s/\.13/.63/g' "$st/containers"
      touch "$st/squid_ready"
    fi
    [[ -e "$st/squid_ready" ]]
    ;;
  *)
    echo "stub docker: $cmd is not stubbed" >&2
    exit 2
    ;;
esac
STUB

# A file lock_held stands for another run holding the firewall lock.
# shellcheck disable=SC2016  # the stub expands it, not this script
printf '#!/bin/bash\n[[ ! -e "$FW_STATE/lock_held" ]]\n' > "$BIN/flock"
# The wait for Squid counts the seconds it asked for, so a sleep that returns at once lets it run
# out in no time.
printf '#!/bin/bash\nexit 0\n' > "$BIN/sleep"
chmod +x "$BIN"/*

# =======================================================
#                       FIXTURE
# =======================================================

# The fixed addresses on proxy_lan, and what a run must write for them.
QBT=198.51.100.200
PIHOLE=198.51.100.201
SQUID=198.51.100.202
TUNNEL=198.51.100.203
SUBNETS=(192.0.2.0/24 198.51.100.0/24 203.0.113.0/24)
cat > "$SCRATCH/expected" <<EXPECTED
-A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
-A DOCKER-USER -s 192.0.2.0/24 -d 192.0.2.0/24 -j ACCEPT
-A DOCKER-USER -s 198.51.100.0/24 -d 198.51.100.0/24 -j ACCEPT
-A DOCKER-USER -s 203.0.113.0/24 -d 203.0.113.0/24 -j ACCEPT
-A DOCKER-USER -s $QBT -d 10/8 -j DROP
-A DOCKER-USER -s $QBT -d 172.16/12 -j DROP
-A DOCKER-USER -s $QBT -d 192.168/16 -j DROP
-A DOCKER-USER -s $QBT -d 169.254/16 -j DROP
-A DOCKER-USER -s $QBT -d 100.64/10 -j DROP
-A DOCKER-USER -s $QBT -p udp -j ACCEPT
-A DOCKER-USER -s $QBT -p tcp -j ACCEPT
-A DOCKER-USER -s $SQUID -p tcp --dport 80 -j ACCEPT
-A DOCKER-USER -s $SQUID -p tcp --dport 443 -j ACCEPT
-A DOCKER-USER -s $SQUID -p tcp --dport 5228 -j ACCEPT
-A DOCKER-USER -s $TUNNEL -p udp --dport 7844 -j ACCEPT
-A DOCKER-USER -s $TUNNEL -p tcp --dport 7844 -j ACCEPT
-A DOCKER-USER -s $PIHOLE -p udp --dport 53 -j ACCEPT
-A DOCKER-USER -s $PIHOLE -p tcp --dport 53 -j ACCEPT
-A DOCKER-USER -s 192.0.2.0/24 -j DROP
-A DOCKER-USER -s 198.51.100.0/24 -j DROP
-A DOCKER-USER -s 203.0.113.0/24 -j DROP
EXPECTED
# A former run's rules, which any container may leave by.
cat > "$SCRATCH/before" <<'BEFORE'
-A DOCKER-USER -s 192.0.2.250/32 -j ACCEPT
-A DOCKER-USER -s 192.0.2.0/24 -j DROP
-A DOCKER-USER -j RETURN
BEFORE

# A healthy stack: every container up, Squid listening, a former run's rules in the chain. The
# compose file is the real one with each fixed address moved into the documentation range.
write_fixture() {
  sed -E 's/^( +ipv4_address: )[0-9]+\.[0-9]+\.[0-9]+\./\1198.51.100./' "$ROOT/docker-compose.yml" > "$STACK/docker-compose.yml"
  cp "$ROOT/squid/squid.conf" "$STACK/squid/squid.conf"
  printf 'SUBNET_SERVICES=%s\nSUBNET_LAN=%s\nTUNNEL_TOKEN=not-a-secret\n' "${SUBNETS[0]}" "${SUBNETS[1]}" > "$STACK/.env"
  echo "${SUBNETS[2]}" > "$FW_STATE/subnet_monitoring"
  cat > "$FW_STATE/containers" <<'LIST'
youtube-manager true int=192.0.2.12 lan=198.51.100.12
youtube-worker true int=192.0.2.13 lan=198.51.100.13
bgutil-provider true int=192.0.2.14 lan=198.51.100.14
flaresolverr true int=192.0.2.15
tdarr true int=192.0.2.16
tdarr-node true int=192.0.2.17
pihole true lan=198.51.100.201 mon=203.0.113.18
grafana true mon=203.0.113.19
blackbox-exporter true int=192.0.2.20 lan=198.51.100.20 mon=203.0.113.20
jellyfin true int=192.0.2.21
squid true int=192.0.2.22 lan=198.51.100.202 mon=203.0.113.22
LIST
  touch "$FW_STATE/squid_ready"
  echo stale > "$FW_STATE/applied"
  cp "$SCRATCH/before" "$FW_STATE/v4.DOCKER-USER"
  echo '-A DOCKER-USER -j DROP' > "$FW_STATE/v6.DOCKER-USER"
  : > "$FW_STATE/calls"
}

# The script with its five fixed paths moved into the scratch folder. Matched as whole lines, so a
# changed line fails here instead of letting a run touch the real paths.
make_copy() {
  awk -v bin="$BIN" -v st="$FW_STATE" -v stack="$STACK" '
    $0 == "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH" { print "PATH=" bin ":$PATH"; n++; next }
    $0 == "STACKDIR=\"/srv/jelly-stack\"" { print "STACKDIR=\"" stack "\""; n++; next }
    $0 == "LOGFILE=\"/var/log/update-firewall.log\"" { print "LOGFILE=\"" st "/log\""; n++; next }
    $0 == "APPLIED_FILE=\"/run/jelly-stack-firewall.applied\"" { print "APPLIED_FILE=\"" st "/applied\""; n++; next }
    $0 == "FIREWALL_LOCK=\"/run/jelly-stack-firewall.lock\"" { print "FIREWALL_LOCK=\"" st "/lock\""; n++; next }
    { print }
    END { if (n != 5) { print "replaced " n + 0 " of the 5 fixed paths" > "/dev/stderr"; exit 1 } }' "$SCRIPT" > "$COPY"
}

# Run the copy with "$@"; RC gets its exit status. The pid file lets a stub signal the run.
# Bounded, so a run that hangs fails its case instead of holding CI to GitHub's 6-hour limit.
# A test started with & or nohup has INT or HUP ignored, and bash cannot trap what was ignored at its
# start, so env gives the run the default signals, as cron and systemd do.
run_fw() {
  timeout 300 env --default-signal=INT,HUP bash -c 'echo "$$" > "$FW_STATE/pid"; exec bash "$@"' _ "$COPY" "$@" > "$FW_STATE/out" 2>&1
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
expect_chain() {
  diff "$SCRATCH/$1" "$FW_STATE/v4.DOCKER-USER" > "$FW_STATE/diff" ||
    fail "DOCKER-USER differs from the rules in '$1': $(head -n 6 "$FW_STATE/diff" | tr '\n' ' ')"
}
expect_log() { grep -qF -- "$1" "$FW_STATE/log" 2>/dev/null || fail "the log lacks: $1"; }
expect_no_error() { ! grep -qF '[ERROR]' "$FW_STATE/log" 2>/dev/null || fail "the log has an [ERROR]"; }
expect_recorded() {
  run_fw --fingerprint
  if [[ ! -s "$FW_STATE/out" ]] || ! cmp -s "$FW_STATE/out" "$FW_STATE/applied"; then fail 'the record is not the fingerprint of now'; fi
}
expect_not_recorded() { [[ "$(cat "$FW_STATE/applied")" == stale ]] || fail 'the record changed'; }

# What DOCKER-USER does with the first packet from $2 to $3, protocol $4, port $5. RETURN means no
# rule matched, so Docker's own rules let the packet through. The conntrack rule never matches a
# first packet.
expect_verdict() {
  local got
  got="$(awk -v src="$2" -v dst="$3" -v proto="$4" -v port="$5" '
    function num(ip,  o) { split(ip, o, "."); return ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4] }
    function inside(ip, range,  r, size) {
      split(range "/32", r, "/")
      size = 2 ^ (32 - r[2])
      return int(num(ip) / size) == int(num(r[1]) / size)
    }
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
    END { print (done ? done : "RETURN") }' "$FW_STATE/v4.DOCKER-USER")"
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

if ! make_copy; then
  echo 'FAIL  copy: a fixed path in host/update-firewall.sh changed; update make_copy'
  exit 1
fi

begin 'a run replaces the old rules by the expected ones, in one transaction'
run_fw
expect_rc 0
expect_chain expected
expect_no_error
expect_log 'Firewall rules applied successfully.'
[[ "$(grep -c '^v4 restore' "$FW_STATE/calls")" == 1 ]] || fail 'the chain did not change in one transaction'
[[ ! -s "$FW_STATE/v6.DOCKER-USER" ]] || fail 'the IPv6 DOCKER-USER chain is not empty'
! grep -q '^docker restart' "$FW_STATE/calls" || fail 'the run restarted a container'
expect_recorded
end

# An address on the internet, and one device behind each container subnet's way out.
NET=233.252.0.1
begin 'the rules let out what they should, and nothing else'
run_fw
for range in 10/8 172.16/12 192.168/16 169.254/16 100.64/10; do
  mapfile -t edge < <(range_edges "$range")
  for proto in udp tcp; do
    expect_verdict DROP "$QBT" "${edge[1]}" "$proto" 445
    expect_verdict DROP "$QBT" "${edge[2]}" "$proto" 51413
    expect_verdict ACCEPT "$QBT" "${edge[0]}" "$proto" 51413
    expect_verdict ACCEPT "$QBT" "${edge[3]}" "$proto" 51413
  done
done
for port in 80 443 5228; do expect_verdict ACCEPT "$SQUID" "$NET" tcp "$port"; done
expect_verdict DROP "$SQUID" "$NET" tcp 8080
expect_verdict DROP "$SQUID" "$NET" udp 443
for proto in udp tcp; do
  expect_verdict ACCEPT "$TUNNEL" "$NET" "$proto" 7844
  expect_verdict DROP "$TUNNEL" "$NET" "$proto" 443
  expect_verdict ACCEPT "$PIHOLE" "$NET" "$proto" 53
  expect_verdict DROP "$PIHOLE" "$NET" "$proto" 443
done
# Any other container, on each network.
for src in 192.0.2.13 198.51.100.13 203.0.113.19; do
  expect_verdict DROP "$src" "$NET" tcp 443
  expect_verdict DROP "$src" "$NET" udp 53
done
# From one container network into another, and inside one, which only br_netfilter shows the chain.
expect_verdict DROP 192.0.2.13 203.0.113.19 tcp 3000
expect_verdict ACCEPT 198.51.100.13 "$SQUID" tcp 3128
expect_verdict ACCEPT "$QBT" "$PIHOLE" udp 53
expect_verdict ACCEPT 203.0.113.19 203.0.113.22 tcp 3128
# What comes in is left to Docker's own rules.
expect_verdict RETURN "$NET" 198.51.100.26 tcp 443
end

# Bash would take the real file's addresses for granted; this reads them a second way.
begin "the repository's own files: every service that is let out has its fixed address"
cp "$ROOT/docker-compose.yml" "$STACK/docker-compose.yml"
cp "$ROOT/.env.example" "$STACK/.env"
run_fw
expect_rc 0
[[ "$(wc -l < "$FW_STATE/v4.DOCKER-USER")" == "$(wc -l < "$SCRATCH/expected")" ]] || fail 'the chain has another number of rules'
got="$(awk '$3 == "-s" && $4 !~ "/" { print $4 }' "$FW_STATE/v4.DOCKER-USER" | sort -u)"
want="$(sed -nE 's/^ +ipv4_address: //p' "$ROOT/docker-compose.yml" | sort -u)"
[[ -n "$want" && "$got" == "$want" ]] || fail 'the rules name other addresses than docker-compose.yml fixes'
end

begin 'a boot with every container still down: the rules are complete'
sed -i 's/ true / false /' "$FW_STATE/containers"
rm -f "$FW_STATE/squid_ready"
: > "$FW_STATE/v4.DOCKER-USER"
run_fw
expect_rc 1
expect_chain expected
expect_log 'Squid did not accept connections on 3128'
expect_log 'The firewall rules are in place.'
expect_not_recorded
end

begin 'the rules do not load: the old ones stay'
touch "$FW_STATE/fail_restore"
run_fw
expect_rc 1
expect_chain before
expect_log '[ERROR]'
expect_log 'DOCKER-USER keeps the ones it had: iptables-restore: injected failure'
expect_not_recorded
end

begin 'Docker has made no chain DOCKER-USER: an error, and none is made'
rm -f "$FW_STATE/v4.DOCKER-USER"
run_fw
expect_rc 1
[[ ! -e "$FW_STATE/v4.DOCKER-USER" ]] || fail 'the run made a chain that no traffic passes'
expect_log 'The chain DOCKER-USER cannot be read'
end

# Each value a rule needs, taken away: the file, a sed that breaks it, and what the log must name.
while IFS='|' read -r file edit named; do
  begin "no valid $named: the old rules stay"
  sed -i -E "$edit" "$file"
  run_fw
  expect_rc 1
  expect_chain before
  expect_log '[ERROR]'
  expect_log "$named"
  expect_not_recorded
  end
done <<LIST
$STACK/.env|/^SUBNET_SERVICES=/d|SUBNET_SERVICES
$STACK/.env|s/^SUBNET_LAN=.*/SUBNET_LAN=nonsense/|SUBNET_LAN
$FW_STATE/subnet_monitoring|d|SUBNET_MONITORING
$STACK/docker-compose.yml|/ipv4_address: .*\.200$/d|qbittorrent
$STACK/docker-compose.yml|/ipv4_address: .*\.201$/d|pihole
$STACK/docker-compose.yml|s/(ipv4_address: ).*\.202$/\1squid/|squid
$STACK/docker-compose.yml|/ipv4_address: .*\.203$/d|cloudflared
LIST

begin 'another run holds the lock: changes nothing'
touch "$FW_STATE/lock_held"
run_fw
expect_rc 1
expect_chain before
expect_log 'held the lock'
end

for entry in 'TERM 143' 'INT 130'; do
  read -r sig rc <<< "$entry"
  begin "SIG$sig while the run waits for Squid: the new rules stay, and the log says so"
  rm -f "$FW_STATE/squid_ready"
  echo "2 $sig" > "$FW_STATE/signal_exec"
  run_fw
  expect_rc "$rc"
  expect_chain expected
  expect_log "failed during WAIT-SQUID (signal $sig)"
  expect_not_recorded
  end
done

# A dropped SSH session sends HUP and leaves stdout a hung-up terminal that fails every write;
# /dev/full fails them the same way.
begin 'SIGHUP while the run waits, its terminal gone: the log still says so'
rm -f "$FW_STATE/squid_ready"
echo '2 HUP' > "$FW_STATE/signal_exec"
timeout 300 env --default-signal=INT,HUP bash -c 'echo "$$" > "$FW_STATE/pid"; exec bash "$1"' _ "$COPY" > /dev/full 2> "$FW_STATE/out"
RC=$?
expect_rc 129
expect_chain expected
expect_log '(signal HUP)'
end

# A `| tee` or `| less` whose reader is gone: every write to stdout fails, and the run carries on.
begin 'stdout is a pipe nobody reads: the run completes'
{ timeout 300 env --default-signal=INT,HUP bash -c 'echo "$$" > "$FW_STATE/pid"; exec bash "$1"' _ "$COPY"; echo "$?" > "$FW_STATE/rc"; } 2> "$FW_STATE/out" | true
RC="$(cat "$FW_STATE/rc")"
expect_rc 0
expect_chain expected
expect_log 'Recorded the container addresses'
end

begin 'docker exec hangs once: the timeout cuts it'
touch "$FW_STATE/hang_exec"
run_fw
expect_rc 0
expect_recorded
end

# Each probe hangs for its full 10 s, so a wait bounded by its sleeps alone would make 3 probes.
begin 'a hung engine: the wait for Squid still ends on time'
touch "$FW_STATE/slow_exec"
rm -f "$FW_STATE/squid_ready"
sed -i 's/^SQUID_WAIT=300$/SQUID_WAIT=6/' "$COPY"
run_fw
sed -i 's/^SQUID_WAIT=6$/SQUID_WAIT=300/' "$COPY"
expect_rc 1
expect_chain expected
probes="$(grep -c '^docker exec squid' "$FW_STATE/calls")"
[[ "$probes" == 1 ]] || fail "a 6 s wait made ${probes} probes of 10 s each, not 1"
end

begin 'Docker does not answer twice when the addresses are read: the run asks again'
echo 2 > "$FW_STATE/no_inspect"
run_fw
expect_rc 0
expect_recorded
end

begin 'Docker never answers when the addresses are read: an error, and the old record stays'
echo 9999 > "$FW_STATE/no_inspect"
run_fw
expect_rc 1
expect_chain expected
expect_log "Docker did not name the containers' addresses"
expect_not_recorded
end

# Squid listens only after it has read every address, so the record must be younger than that.
begin 'a container moves while the run waits for Squid: the record has its new address'
rm -f "$FW_STATE/squid_ready"
touch "$FW_STATE/move_worker"
run_fw
expect_rc 0
grep -qxF '/youtube-worker int=192.0.2.63 lan=198.51.100.63' "$FW_STATE/applied" || fail 'the record lacks the new address'
end

begin 'read-only modes: the running containers that squid.conf names, and no change'
sed -i '/^tdarr-node /s/ true / false /; /^grafana /d' "$FW_STATE/containers"
run_fw --fingerprint
expect_rc 0
want='/bgutil-provider /blackbox-exporter /flaresolverr /pihole /tdarr /youtube-manager /youtube-worker'
got="$(awk '{ print $1 }' "$FW_STATE/out" | paste -sd ' ')"
[[ "$got" == "$want" ]] || fail "--fingerprint names: $got"
grep -qxF '/pihole lan=198.51.100.201 mon=203.0.113.18' "$FW_STATE/out" || fail '--fingerprint lacks an address'
run_fw --applied
expect_rc 0
[[ "$(cat "$FW_STATE/out")" == stale ]] || fail '--applied does not print the record'
[[ ! -e "$FW_STATE/log" ]] || fail 'a read-only mode wrote the log'
! grep -qE '^v[46] ' "$FW_STATE/calls" || fail 'a read-only mode called iptables'
expect_chain before
end

echo
if (( FAILURES )); then
  echo "$FAILURES firewall check(s) failed."
  exit 1
fi
echo 'All firewall checks passed.'
