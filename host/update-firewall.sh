#!/bin/bash
# -------------------------------------------------------
# Jelly Stack firewall
#
# Writes the rules of DOCKER-USER, the chain that all traffic Docker forwards passes first. The
# containers may reach only their own network. Four of them may also go out, each by its fixed
# address and to its own ports: qBittorrent, Squid, cloudflared and Pi-hole.
#
# The rules name no address that Docker chooses, so they hold from boot on, whichever containers
# run. After them the script records the addresses that Squid read at its start: squid-watchdog.sh
# restarts Squid when one of those has moved.
# -------------------------------------------------------

# =======================================================
#                      INITIALIZE
# =======================================================

# -E (errtrace) is required, not optional: without it the ERR trap below is not inherited by
# shell functions, so a failure inside one exits without the [ERROR] line the
# jelly-stack-cron-error alert counts.
set -Eeuo pipefail
IFS=$'\n\t'

# iptables and ip6tables live in the sbin directories cron's PATH omits,
# so under cron this dies at ensure_command while working by hand and from
# systemd. Hardcoded because nothing holds a correct value to read: $PATH here
# is cron's own, and `getconf PATH` has no sbin either. Prepended, not assigned,
# so a caller's own PATH survives. Sibling scripts carry this line too.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

STACKDIR="/srv/jelly-stack"

# Log to a dedicated file in addition to stdout, so update-firewall.service
# (which runs this at boot, outside the cron/docker-update.log chain) is
# still captured for log shipping.
LOGFILE="/var/log/update-firewall.log"
RED="\e[31m"; GREEN="\e[32m"; BLUE="\e[34m"; END="\e[0m"

# The fingerprint (see container_fingerprint) that the last successful run took.
APPLIED_FILE="/run/jelly-stack-firewall.applied"
# Held for a whole run; the watchdog also reads it to tell a run in progress.
FIREWALL_LOCK="/run/jelly-stack-firewall.lock"

# How long a run waits, in seconds, for Squid to listen before it takes the fingerprint. The rules
# are in place by then.
SQUID_WAIT=300

# =======================================================
#                       LOGGING
# =======================================================

# Emit one line to stdout in colour and the same line untinted to $LOGFILE.
# Takes the level and its colour ahead of the message, so callers go through the
# wrappers below rather than calling this directly.
log() {
  local level="$1"; shift
  local color="$1"; shift
  local msg="$*"
  local tag ts
  tag="$(printf '%-7s' "[$level]")"
  ts="$(date +'%Y-%m-%d %H:%M:%S')"
  # Neither write may end the run. stdout dies with an SSH session that hangs up or a pipe whose
  # reader quits, and under set -e a failed write would stop the run before its rules are in.
  echo -e "${color}${tag}${END} [$ts] $msg" 2>/dev/null || true
  printf '%s [%s] %s\n' "$tag" "$ts" "$msg" >> "$LOGFILE" || true
}

# Level tags, not severities: success() is an INFO line coloured green, and
# error() is the only one that writes the [ERROR] text Alloy turns into the
# level jelly-stack-cron-error alerts on.
info()    { log "INFO"  "$BLUE"   "$*"; }
success() { log "INFO"  "$GREEN"  "$*"; }
error()   { log "ERROR" "$RED"    "$*"; }

# The phase a failure is reported against.
STEP='init'

# Abort if a required command is missing. Logs at error, not warn: a WARN leaves
# no [ERROR] line for jelly-stack-cron-error to fire on.
ensure_command() {
  command -v "$1" >/dev/null 2>&1 || {
    error "required command '$1' not found in PATH ($PATH)"
    exit 1
  }
}

# =======================================================
#                    READ-ONLY MODES
# =======================================================

# Print one line for each running container that squid.conf names in a `src` rule: its name, then
# network=address for each network. Squid resolves those names only at its start. Sorted under the
# C locale so two calls over the same state compare equal. Never fails: a container that does not
# exist is simply missing from the output. Like every docker call here it gives up after 10
# seconds, so a hung engine cannot hold the run, and the update lock with it.
container_fingerprint() {
  { sed -nE 's/^acl +[^ ]+ +src +([a-z][a-z0-9_-]*) *$/\1/p' "$STACKDIR/squid/squid.conf" \
    | xargs -r timeout 10 docker inspect -f '{{if .State.Running}}{{.Name}}{{range $net, $ep := .NetworkSettings.Networks}} {{$net}}={{$ep.IPAddress}}{{end}}{{end}}' 2>/dev/null \
    || true; } | sed '/^$/d' | LC_ALL=C sort -u
}

# For squid-watchdog.sh and the updater's health gate: print a fingerprint and exit before the
# traps, the lock, the log or any rule is touched. --applied prints nothing when no run has
# succeeded since boot.
case "${1:-}" in
  --fingerprint)
    container_fingerprint
    exit 0
    ;;
  --applied)
    cat "$APPLIED_FILE" 2>/dev/null || true
    exit 0
    ;;
esac

# =======================================================
#                ERROR AND SIGNAL TRAPS
# =======================================================
# The rules go in as one transaction, so a run that fails or is stopped leaves either the old ones
# or the new ones, never a mix, and there is nothing to undo.

trap 'error "update-firewall failed during ${STEP} (line $LINENO)."' ERR

# Bash runs no ERR trap for a signal, so a stopped run needs its own [ERROR] line.
on_signal() {
  trap '' INT TERM HUP
  error "update-firewall failed during ${STEP} (signal $1)."
  exit $(( 128 + $2 ))
}
trap 'on_signal INT 2' INT
trap 'on_signal TERM 15' TERM
trap 'on_signal HUP 1' HUP
# Ignored, so a write to a pipe whose reader is gone fails, and log() carries on, instead of
# killing the run.
trap '' PIPE

# =======================================================
#                    PRECONDITIONS
# =======================================================

for COMMAND in docker iptables ip6tables iptables-restore flock timeout; do
  ensure_command "$COMMAND"
done

# The cron callers already share the stack's docker lock, but the boot unit does not. The lock also
# tells the watchdog that a record is on its way.
STEP='LOCK'
exec 8>"$FIREWALL_LOCK"
if ! flock -w 300 8; then
  error 'Another firewall run held the lock for 300s; leaving DOCKER-USER untouched.'
  exit 1
fi

# =======================================================
#                      ADDRESSES
# =======================================================
# Read from the files that define them, so the two cannot drift. .env is parsed rather than
# sourced: it also holds tokens and passwords this script has no use for, and sourcing would
# execute whatever is in there as bash.
STEP='ADDRESSES'

# Print the value of key $1 in .env, or nothing.
env_value() {
  sed -n "s/^$1=//p" "$STACKDIR/.env" 2>/dev/null | tail -n1 || true
}

# Print the address docker-compose.yml fixes for service $1 on proxy_lan, or nothing.
fixed_address() {
  awk -v want="$1:" '
    /^  [^ #]/ { service = $1; network = "" }
    /^      [^ #]/ { network = $1 }
    service == want && network == "proxy_lan:" && $1 == "ipv4_address:" { print $2 }' "$STACKDIR/docker-compose.yml" 2>/dev/null || true
}

SUBNET_SERVICES="$(env_value SUBNET_SERVICES)"
SUBNET_LAN="$(env_value SUBNET_LAN)"
# The monitoring network is the one docker-compose.yml does not pin, so Docker picks its range
# and it has to be read back instead.
SUBNET_MONITORING="$(timeout 10 docker network inspect jelly-stack_monitoring \
  --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)"
QBITTORRENT="$(fixed_address qbittorrent)"
PIHOLE="$(fixed_address pihole)"
SQUID="$(fixed_address squid)"
CLOUDFLARED="$(fixed_address cloudflared)"

# Checked before use, so that an error names the value that is missing or malformed.
IPV4='[0-9]{1,3}(\.[0-9]{1,3}){3}'
for NAME in SUBNET_SERVICES SUBNET_LAN SUBNET_MONITORING; do
  if [[ ! "${!NAME}" =~ ^${IPV4}/[0-9]{1,2}$ ]]; then
    error "$NAME is not a CIDR: '${!NAME}'; leaving DOCKER-USER untouched."
    exit 1
  fi
done
for NAME in QBITTORRENT PIHOLE SQUID CLOUDFLARED; do
  if [[ ! "${!NAME}" =~ ^${IPV4}$ ]]; then
    error "docker-compose.yml has no fixed address on proxy_lan for ${NAME,,}: '${!NAME}'; leaving DOCKER-USER untouched."
    exit 1
  fi
done
info "Container subnets: $SUBNET_SERVICES, $SUBNET_LAN, $SUBNET_MONITORING"

# =======================================================
#                          RULES
# =======================================================

# Print the whole chain as iptables-restore reads it. The first rule that matches decides, and a
# packet that none matches goes on to Docker's own rules: what comes in from the home network.
chain_rules() {
  local subnet range port proto
  echo '*filter'
  echo ':DOCKER-USER - [0:0]'

  # The replies to everything below, and to what comes in.
  echo '-A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT'

  # Containers on one network reach each other without this chain, unless the kernel module
  # br_netfilter hands bridged traffic to iptables. These rules are there for that case.
  for subnet in "$SUBNET_SERVICES" "$SUBNET_LAN" "$SUBNET_MONITORING"; do
    echo "-A DOCKER-USER -s $subnet -d $subnet -j ACCEPT"
  done

  # qBittorrent reaches trackers and peers directly: they are arbitrary hosts on arbitrary ports,
  # which no proxy list can name. So any public address is open to it. The DROPs before that keep
  # it away from the other devices at home: the three private ranges, link-local, and the shared
  # range (RFC 6598) that VPNs use. Pi-hole, which answers its lookups, is on its own network.
  # Not covered: services on the host itself, whose traffic passes INPUT instead of this chain.
  for range in 10/8 172.16/12 192.168/16 169.254/16 100.64/10; do
    echo "-A DOCKER-USER -s $QBITTORRENT -d $range -j DROP"
  done
  for proto in udp tcp; do
    echo "-A DOCKER-USER -s $QBITTORRENT -p $proto -j ACCEPT"
  done

  # Squid's way to the origin servers. Keep in step with the ports squid.conf permits: one allowed
  # there but missing here stalls until connect_timeout. 5228 is FCM push, used by flaresolverr.
  for port in 80 443 5228; do
    echo "-A DOCKER-USER -s $SQUID -p tcp --dport $port -j ACCEPT"
  done

  # The tunnel to the Cloudflare edge, QUIC first and TCP as fallback.
  for proto in udp tcp; do
    echo "-A DOCKER-USER -s $CLOUDFLARED -p $proto --dport 7844 -j ACCEPT"
  done

  # Pi-hole's own upstream DNS queries.
  for proto in udp tcp; do
    echo "-A DOCKER-USER -s $PIHOLE -p $proto --dport 53 -j ACCEPT"
  done

  # Everything else that leaves a container. The updater's health gate looks for these three.
  for subnet in "$SUBNET_SERVICES" "$SUBNET_LAN" "$SUBNET_MONITORING"; do
    echo "-A DOCKER-USER -s $subnet -j DROP"
  done
  echo 'COMMIT'
}

STEP='RULES'
# iptables-restore would create a chain that is not there, and no traffic would ever pass it.
if ! OUT="$(iptables -w 10 -S DOCKER-USER 2>&1)"; then
  error "The chain DOCKER-USER cannot be read, so nothing is filtered: ${OUT//$'\n'/ }"
  exit 1
fi
# With --noflush only the chain that the input declares is replaced, in one transaction.
if ! OUT="$(chain_rules | iptables-restore --noflush --wait=10 2>&1)"; then
  error "The rules do not load, so DOCKER-USER keeps the ones it had: ${OUT//$'\n'/ }"
  exit 1
fi
# Left empty deliberately: no v6 rule is wanted, and every container has IPv6 disabled by the
# sysctl in docker-compose.yml, so nothing should be forwarded for this chain to filter.
ip6tables -w 10 -F DOCKER-USER
success 'Firewall rules applied successfully.'

# =======================================================
#                   RECORD FOR THE WATCHDOG
# =======================================================

# Whole seconds since boot, which the wait below counts alongside its sleeps: each docker call in
# it can take its full 10 seconds. Read from /proc/uptime, not $SECONDS: bash takes that from the
# wall clock, which the first NTP sync after a boot can step forward by hours, ending a wait under
# way at once.
uptime_s() {
  local secs
  IFS=' .' read -r secs _ < /proc/uptime
  printf '%s\n' "$secs"
}

# True once Squid listens; FINGERPRINT then holds the addresses it read, since Squid does not start
# before every container it names has one. An empty fingerprint means that Docker did not answer in
# time, so it counts as not yet: recorded, it would make the watchdog restart Squid.
squid_has_read() {
  timeout 10 docker exec squid bash -c "</dev/tcp/0.0.0.0/3128" &>/dev/null || return 1
  FINGERPRINT="$(container_fingerprint)"
  [[ -n "$FINGERPRINT" ]]
}

STEP='WAIT-SQUID'
WAITED=0
START="$(uptime_s)"
until squid_has_read; do
  ELAPSED=$(( $(uptime_s) - START ))
  if (( WAITED >= SQUID_WAIT || ELAPSED >= SQUID_WAIT )); then
    error "Squid did not accept connections on 3128 within ${ELAPSED}s, or Docker did not name the containers' addresses. The firewall rules are in place."
    exit 1
  fi
  sleep 2
  WAITED=$(( WAITED + 2 ))
done

STEP='RECORD'
# Written through a rename so the watchdog never reads a half-written file.
printf '%s\n' "$FINGERPRINT" > "${APPLIED_FILE}.tmp"
mv -f "${APPLIED_FILE}.tmp" "$APPLIED_FILE"
info 'Recorded the container addresses that Squid read.'
