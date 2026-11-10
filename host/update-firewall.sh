#!/bin/bash
# -------------------------------------------------------
# Jellyfin + Cloudflared firewall
#
# Enforces container network isolation in DOCKER-USER: egress only via Squid or
# the Cloudflare tunnel, ingress to Jellyfin only from the Cloudflare CIDRs held
# in ipset. Rules are appended in order, so the catch-all DROP must stay last.
# -------------------------------------------------------

# =======================================================
#                      INITIALIZE
# =======================================================

# -E (errtrace) is required, not optional: without it the ERR trap below is not
# inherited by shell functions, so a failure inside run_logged exits without the
# [ERROR] line the jelly-stack-cron-error alert counts.
set -Eeuo pipefail
IFS=$'\n\t'

# iptables, ip6tables and ipset live in the sbin directories cron's PATH omits,
# so under cron this dies at ensure_command while working by hand and from
# systemd. Hardcoded because nothing holds a correct value to read: $PATH here
# is cron's own, and `getconf PATH` has no sbin either. Prepended, not assigned,
# so a caller's own PATH survives. Sibling scripts carry this line too.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH

# Log to a dedicated file in addition to stdout, so update-firewall.service
# (which runs this at boot, outside the cron/docker-update.log chain) is
# still captured for log shipping.
LOGFILE="/var/log/update-firewall.log"
RED="\e[31m"; GREEN="\e[32m"; YELLOW="\e[33m"; BLUE="\e[34m"; END="\e[0m"

# The container addresses the current rules were built from, written by each successful run.
# A Docker engine restart or a reboot reassigns them without recreating anything, so
# squid-watchdog.sh compares this with the live fingerprint to catch rules gone stale.
APPLIED_FILE="/run/jelly-stack-firewall.applied"
# Held for a whole rule-writing run; the watchdog also reads it to tell a run in progress.
FIREWALL_LOCK="/run/jelly-stack-firewall.lock"

# =======================================================
#                LOGGING AND ERROR TRAPS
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
  echo -e "${color}${tag}${END} [$ts] $msg"
  printf '%s [%s] %s\n' "$tag" "$ts" "$msg" >> "$LOGFILE"
}

# Level tags, not severities: success() is an INFO line coloured green, and
# error() is the only one that writes the [ERROR] text Promtail turns into the
# level jelly-stack-cron-error alerts on.
info()    { log "INFO"  "$BLUE"   "$*"; }
success() { log "INFO"  "$GREEN"  "$*"; }
warn()    { log "WARN"  "$YELLOW" "$*"; }
error()   { log "ERROR" "$RED"    "$*"; }

# Emit a greppable ERROR line on any failure, so Promtail/Loki can alert without
# parsing exit codes. $LINENO pinpoints the top-level commands; for anything run
# via run_logged it resolves to that helper, so STEP names the phase instead.
STEP='init'

# Written just before the flush below and replayed if anything afterwards fails. Without it a
# failure partway through leaves DOCKER-USER holding ACCEPTs but no catch-all DROP, so the chain
# falls through to RETURN and every container has unrestricted egress -- the failure mode is
# open, which is the wrong way round for a firewall.
FIREWALL_SNAPSHOT="$(mktemp /tmp/jelly-firewall-XXXXXX.rules)"

# Log the failure the alert greps for, then put the previous ruleset back. Empty snapshot means
# the run failed before the flush, so there is nothing to undo.
restore_firewall() {
  error "update-firewall failed during ${STEP} (line ${1:-unknown})."
  if [[ ! -s "$FIREWALL_SNAPSHOT" ]]; then
    rm -f "$FIREWALL_SNAPSHOT"
    return
  fi
  if iptables-restore < "$FIREWALL_SNAPSHOT"; then
    warn 'Restored the ruleset that was in force before this run.'
  else
    error 'Could not restore the previous ruleset; DOCKER-USER may be left empty.'
  fi
  rm -f "$FIREWALL_SNAPSHOT"
}

trap 'restore_firewall $LINENO' ERR

# Run "$@" with its output relabelled under `tag`, which also becomes STEP.
# Fold stdout and stderr into the logfile, or a command's error text goes to
# cron's stdout instead of the log Promtail ships; info() keeps the level tag
# first, which is what Promtail reads as the level. The bulk iptables calls are
# not wrapped: their `-C || -A` pairs fail by design on the check half.
run_logged() {
  local tag="$1"; shift
  STEP="$tag"
  "$@" 2>&1 | while IFS= read -r line; do
    if [[ -z "${line//[[:space:]]/}" ]]; then
      continue
    fi
    info "[$tag] $line"
  done
}

# Abort if a required command is missing. Logs at error, not warn: a WARN leaves
# no [ERROR] line for jelly-stack-cron-error to fire on.
ensure_command() {
  command -v "$1" >/dev/null 2>&1 || {
    error "required command '$1' not found in PATH ($PATH)"
    exit 1
  }
}

# Print container `name`'s IPv4 on `network`, or nothing: a container that is
# absent, stopped or not attached to that network yields an empty string instead
# of an error, so a caller must test the result before building a rule from it.
fetch_container_ip() {
  local name="$1" network="$2"
  docker inspect -f "{{index .NetworkSettings.Networks \"$network\" \"IPAddress\"}}" "$name" 2>/dev/null || true
}

# Print one line per running stack service container: its name, then network=address for each
# network, leaving out one-off `compose run` containers. Sorted under the C locale so two calls
# over the same state compare equal. Never fails: a container that exits between `ps` and
# `inspect` is simply missing from the output.
container_fingerprint() {
  { docker ps -q --filter label=com.docker.compose.project=jelly-stack \
      --filter label=com.docker.compose.oneoff=False 2>/dev/null \
    | xargs -r docker inspect -f '{{.Name}}{{range $net, $ep := .NetworkSettings.Networks}} {{$net}}={{$ep.IPAddress}}{{end}}' 2>/dev/null \
    || true; } | LC_ALL=C sort
}

# =======================================================
#                    READ-ONLY MODES
# =======================================================
# For squid-watchdog.sh: print a fingerprint and exit before the lock, the log or any rule is
# touched. --applied prints nothing when no run has succeeded since boot.
case "${1:-}" in
  --fingerprint|--applied)
    # The trap and snapshot above belong to the rule-writing path, which these modes never
    # reach; a failure here must not log a rollback that never happened.
    trap - ERR
    rm -f "$FIREWALL_SNAPSHOT"
    if [[ "$1" == '--fingerprint' ]]; then
      container_fingerprint
    else
      cat "$APPLIED_FILE" 2>/dev/null || true
    fi
    exit 0
    ;;
esac

# =======================================================
#             PRECONDITIONS AND CHAIN RESET
# =======================================================

ensure_command docker
ensure_command iptables
ensure_command ip6tables
ensure_command ipset
ensure_command curl
ensure_command iptables-save
ensure_command iptables-restore
ensure_command flock

# Serialises every writer of DOCKER-USER. The cron callers already share the stack's docker lock,
# but the boot unit does not, and two interleaved runs append rules after the catch-all DROP.
# Taken here, before the snapshot and flush, so a run that gives up has changed nothing.
STEP='LOCK'
exec 8>"$FIREWALL_LOCK"
if ! flock -w 300 8; then
  error 'Another firewall run held the lock for 300s; leaving DOCKER-USER untouched.'
  rm -f "$FIREWALL_SNAPSHOT"
  exit 1
fi

# The container subnets, read from the same .env docker-compose.yml uses so the two cannot
# drift. Parsed rather than sourced: .env also holds tunnel tokens and passwords this script
# has no use for, and sourcing would execute whatever is in there as bash.
STEP='SUBNETS'
ENV_FILE=/srv/jelly-stack/.env
[[ -r "$ENV_FILE" ]] || { error "Cannot read $ENV_FILE; the catch-all DROP has no subnets."; exit 1; }
SUBNET_SERVICES="$(sed -n 's/^SUBNET_SERVICES=//p' "$ENV_FILE" | tail -n1)"
SUBNET_LAN="$(sed -n 's/^SUBNET_LAN=//p' "$ENV_FILE" | tail -n1)"

# The monitoring network is the one docker-compose.yml does not pin, so Docker picks its range
# and it has to be read back instead. It still needs the catch-all: the network is internal and
# has no route out, but the DROP is also what stops container-to-container traffic there.
SUBNET_MONITORING="$(docker network inspect jelly-stack_monitoring \
  --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)"

# Validated before use: an empty or malformed value would silently become a DROP that matches
# nothing, leaving every container unrestricted while the run still reports success.
for SUBNET_VAR in SUBNET_SERVICES SUBNET_LAN SUBNET_MONITORING; do
  if [[ ! "${!SUBNET_VAR}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]]; then
    error "$SUBNET_VAR is not a CIDR: '${!SUBNET_VAR}'"
    exit 1
  fi
done
info "Container subnets: $SUBNET_SERVICES, $SUBNET_LAN, $SUBNET_MONITORING"

# Flush first: every rule below is re-appended from scratch, so container
# traffic is unfiltered until the RULES section completes.
STEP='FLUSH'
# Captured before the first destructive change, so restore_firewall has something to replay.
iptables-save > "$FIREWALL_SNAPSHOT"
iptables -w 10 -F DOCKER-USER
# Left empty deliberately: no v6 rule is wanted, and every container has IPv6 disabled by the
# sysctl in docker-compose.yml, so nothing should be forwarded for this chain to filter.
ip6tables -w 10 -F DOCKER-USER
# The host's own OUTPUT chain, which nothing below refills: whatever another
# tool put there is gone until that tool runs again.
iptables -w 10 -F OUTPUT
ip6tables -w 10 -F OUTPUT

# -exist makes a re-run harmless and keeps the CIDRs already loaded when a fetch below fails.
# The refresh section replaces the contents by swapping in a freshly built set, so a range
# Cloudflare withdraws stops matching on the next successful run.
ipset create cloudflare4 hash:net maxelem 65536 -exist
ipset create cloudflare6 hash:net family inet6 maxelem 65536 -exist

# =======================================================
#                CLOUDFLARE CIDR REFRESH
# =======================================================

# Command substitution, not process substitution: the latter's exit status
# escapes both set -e and pipefail, so a failed curl reads as an empty list and
# leaves the CIDRs silently stale. Logged but not fatal -- DOCKER-USER is already
# flushed, so aborting would leave container traffic unfiltered until next run.
STEP='CLOUDFLARE'
info 'Refreshing Cloudflare IP lists...'
for FAMILY in 4 6; do
  if ! CIDRS="$(curl -fsSL "https://www.cloudflare.com/ips-v${FAMILY}" 2>&1)"; then
    error "Cloudflare IPv${FAMILY} fetch failed, keeping existing cloudflare${FAMILY} entries: ${CIDRS}"
    continue
  fi
  # Built in a scratch set and swapped in at the end: adding in place can only grow the set, so
  # a range Cloudflare withdraws would keep its ingress to Jellyfin forever. Flushed first in
  # case an earlier run died before destroying it, and spelled out per family because swap
  # refuses sets whose type or parameters differ.
  SCRATCH="cloudflare${FAMILY}_new"
  if [[ "$FAMILY" == 6 ]]; then
    ipset create "$SCRATCH" hash:net family inet6 maxelem 65536 -exist
  else
    ipset create "$SCRATCH" hash:net maxelem 65536 -exist
  fi
  ipset flush "$SCRATCH"

  COUNT=0
  while IFS= read -r ip; do
    # Validate before adding: a captive portal or error page returns 200 with a
    # body that is not a CIDR list, and ipset add on that aborts under set -e.
    if [[ "$ip" =~ ^[0-9a-fA-F.:]+/[0-9]+$ ]]; then
      ipset add "$SCRATCH" "$ip" -exist
      COUNT=$(( COUNT + 1 ))
    fi
  done <<< "$CIDRS"

  # Swapped only on a list that parsed, so a bad response leaves the previous CIDRs in force
  # instead of emptying the set and cutting off external access to Jellyfin.
  if [ "$COUNT" -eq 0 ]; then
    error "Cloudflare IPv${FAMILY} list held no usable CIDRs, keeping existing cloudflare${FAMILY} entries."
  else
    ipset swap "$SCRATCH" "cloudflare${FAMILY}"
    info "Loaded $COUNT Cloudflare IPv${FAMILY} CIDRs."
  fi
  # Holds the old contents after a swap, the rejected ones otherwise. Either way it goes.
  ipset destroy "$SCRATCH"
done

# =======================================================
#                  CONTAINER DISCOVERY
# =======================================================

# Wait until the core containers exist before querying their networks. Untimed,
# and satisfied by a container that merely exists rather than one that runs: a
# stopped squid falls straight through to an empty address below, one that never
# appears blocks here forever, and the chain is already flushed either way.
STEP='WAIT-CONTAINERS'
info 'Waiting for core containers...'
until docker inspect squid >/dev/null 2>&1 && \
      docker inspect jellyfin >/dev/null 2>&1 && \
      docker inspect seerr >/dev/null 2>&1 && \
      docker inspect cloudflared >/dev/null 2>&1
do
  sleep 2
done

# Assign `name`'s address on `network` to the global named by `varname`, empty
# when the lookup finds nothing. It always assigns, so `set -u` never catches a
# missing container -- the empty value surfaces later, at rule-building time.
container_ip() {
  local varname="$1" name="$2" network="$3"
  local addr

  addr=$(fetch_container_ip "$name" "$network")
  # An empty result means the container is down, renamed, or off this network. Named here
  # because the rule that later fails on it reports only an iptables syntax error, which says
  # nothing about which container went missing.
  if [[ -z "$addr" ]]; then
    warn "No address for $name on $network; rules naming $varname will fail."
  fi
  declare -g "$varname"="$addr"
}

# Docker reassigns these on every recreate and every engine restart, so the rules below are built
# from whatever the containers hold right now. Only the `for IP in ...` loops skip an empty
# result; a standalone rule for a missing container passes an empty -d to iptables and trips the
# ERR trap, which now restores the previous ruleset rather than leaving the chain half-built.
STEP='DISCOVER'
info 'Discovering container IPs...'
# Taken alongside the lookups below and recorded only once the run succeeds -- see APPLIED_FILE.
APPLIED_FINGERPRINT="$(container_fingerprint)"
container_ip JELLYFIN_INT jellyfin jelly-stack_jelly_internal
container_ip SEERR_INT seerr jelly-stack_jelly_internal
container_ip YOUTUBEMANAGER_INT youtube-manager jelly-stack_jelly_internal
container_ip YOUTUBEMANAGER_PROXY youtube-manager jelly-stack_proxy_lan
container_ip YOUTUBEWORKER_INT youtube-worker jelly-stack_jelly_internal
container_ip YOUTUBEWORKER_PROXY youtube-worker jelly-stack_proxy_lan
container_ip BGUTIL_INT bgutil-provider jelly-stack_jelly_internal
container_ip BGUTIL_PROXY bgutil-provider jelly-stack_proxy_lan
container_ip QBITTORRENT_INT qbittorrent jelly-stack_jelly_internal
container_ip QBITTORRENT_PROXY qbittorrent jelly-stack_proxy_lan
container_ip JACKETT_INT jackett jelly-stack_jelly_internal
container_ip RADARR_INT radarr jelly-stack_jelly_internal
container_ip SONARR_INT sonarr jelly-stack_jelly_internal
container_ip BAZARR_INT bazarr jelly-stack_jelly_internal
container_ip PROWLARR_INT prowlarr jelly-stack_jelly_internal
container_ip TDARR_INT tdarr jelly-stack_jelly_internal
container_ip TDARRNODE_INT tdarr-node jelly-stack_jelly_internal
container_ip FLARESOLVERR_INT flaresolverr jelly-stack_jelly_internal
container_ip CLOUDFLARED_INT cloudflared jelly-stack_jelly_internal
container_ip CLOUDFLARED_PROXY cloudflared jelly-stack_proxy_lan
container_ip CLOUDFLARED_MON cloudflared jelly-stack_monitoring
container_ip SQUID_INT squid jelly-stack_jelly_internal
container_ip SQUID_PROXY squid jelly-stack_proxy_lan
container_ip SQUID_MON squid jelly-stack_monitoring
container_ip NGINX_INT nginx jelly-stack_jelly_internal
container_ip NGINX_PROXY nginx jelly-stack_proxy_lan
container_ip NGINX_MON nginx jelly-stack_monitoring
container_ip PIHOLE_PROXY pihole jelly-stack_proxy_lan
container_ip PIHOLE_MON pihole jelly-stack_monitoring
container_ip PROMETHEUS_MON prometheus jelly-stack_monitoring
container_ip GRAFANA_MON grafana jelly-stack_monitoring
container_ip CADVISOR_MON cadvisor jelly-stack_monitoring
container_ip NODEEXPORTER_MON node-exporter jelly-stack_monitoring
container_ip BLACKBOXEXPORTER_INT blackbox-exporter jelly-stack_jelly_internal
container_ip BLACKBOXEXPORTER_PROXY blackbox-exporter jelly-stack_proxy_lan
container_ip BLACKBOXEXPORTER_MON blackbox-exporter jelly-stack_monitoring
container_ip PIHOLEEXPORTER_MON pihole-exporter jelly-stack_monitoring
container_ip LOKI_MON loki jelly-stack_monitoring
container_ip PROMTAIL_MON promtail jelly-stack_monitoring

info "JELLYFIN:           $JELLYFIN_INT"
info "SEERR:              $SEERR_INT"
info "YOUTUBE-MANAGER:    $YOUTUBEMANAGER_INT, $YOUTUBEMANAGER_PROXY"
info "YOUTUBE-WORKER:     $YOUTUBEWORKER_INT, $YOUTUBEWORKER_PROXY"
info "BGUTIL-PROVIDER:    $BGUTIL_INT, $BGUTIL_PROXY"
info "QBITTORRENT:        $QBITTORRENT_INT, $QBITTORRENT_PROXY"
info "JACKETT:            $JACKETT_INT"
info "RADARR:             $RADARR_INT"
info "SONARR:             $SONARR_INT"
info "BAZARR:             $BAZARR_INT"
info "PROWLARR:           $PROWLARR_INT"
info "TDARR:              $TDARR_INT"
info "TDARRNODE:          $TDARRNODE_INT"
info "FLARESOLVERR:       $FLARESOLVERR_INT"
info "CLOUDFLARED:        $CLOUDFLARED_INT, $CLOUDFLARED_PROXY, $CLOUDFLARED_MON"
info "SQUID:              $SQUID_INT, $SQUID_PROXY, $SQUID_MON"
info "NGINX:              $NGINX_INT, $NGINX_PROXY, $NGINX_MON"
info "PIHOLE:             $PIHOLE_PROXY, $PIHOLE_MON"
info "PROMETHEUS:         $PROMETHEUS_MON"
info "GRAFANA:            $GRAFANA_MON"
info "CADVISOR:           $CADVISOR_MON"
info "NODE-EXPORTER:      $NODEEXPORTER_MON"
info "BLACKBOX-EXPORTER:  $BLACKBOXEXPORTER_INT, $BLACKBOXEXPORTER_PROXY, $BLACKBOXEXPORTER_MON"
info "PIHOLE-EXPORTER:    $PIHOLEEXPORTER_MON"
info "LOKI:               $LOKI_MON"
info "PROMTAIL:           $PROMTAIL_MON"

# Wait until Squid is ready before applying firewall rules that rely on it.
# Untimed as well, and it sits after the discovery above: a container recreated
# while this spins gets its rules written against the address it no longer has.
STEP='WAIT-SQUID'
info 'Waiting for Squid to be ready...'
until docker exec squid bash -c "</dev/tcp/0.0.0.0/3128" &>/dev/null; do
    sleep 1
done
info 'Squid ready.'

# =======================================================
#                 FIREWALL RULES
# =======================================================

STEP='RULES'
info 'Applying firewall rules...'

# Keep these groups in sync with the discovery section above.

# DNS clients, and also the list the catch-all DROP at the end is built from.
dns_clients=(
  "$JELLYFIN_INT"
  "$SEERR_INT"
  "$YOUTUBEMANAGER_INT"
  "$YOUTUBEMANAGER_PROXY"
  "$YOUTUBEWORKER_INT"
  "$YOUTUBEWORKER_PROXY"
  "$BGUTIL_INT"
  "$BGUTIL_PROXY"
  "$QBITTORRENT_INT"
  "$QBITTORRENT_PROXY"
  "$JACKETT_INT"
  "$RADARR_INT"
  "$SONARR_INT"
  "$BAZARR_INT"
  "$PROWLARR_INT"
  "$TDARR_INT"
  "$TDARRNODE_INT"
  "$FLARESOLVERR_INT"
  "$CLOUDFLARED_INT"
  "$CLOUDFLARED_PROXY"
  "$CLOUDFLARED_MON"
  "$SQUID_INT"
  "$SQUID_PROXY"
  "$SQUID_MON"
  "$NGINX_INT"
  "$NGINX_PROXY"
  "$NGINX_MON"
  "$PIHOLE_PROXY"
  "$PIHOLE_MON"
  "$PROMETHEUS_MON"
  "$GRAFANA_MON"
  "$CADVISOR_MON"
  "$NODEEXPORTER_MON"
  "$BLACKBOXEXPORTER_INT"
  "$BLACKBOXEXPORTER_PROXY"
  "$BLACKBOXEXPORTER_MON"
  "$PIHOLEEXPORTER_MON"
  "$LOKI_MON"
  "$PROMTAIL_MON"
)

# Multi-homed containers reach Squid from whichever address Docker's DNS returns,
# so every interface they own is listed -- the same reason the bgutil rules below
# cover each pair. A missing one looks fine while same-bridge traffic bypasses
# DOCKER-USER, and breaks as soon as that stops being true.
squid_clients=(
  "$JELLYFIN_INT"
  "$SEERR_INT"
  "$FLARESOLVERR_INT"
  "$PROWLARR_INT"
  "$SONARR_INT"
  "$RADARR_INT"
  "$BAZARR_INT"
  "$TDARR_INT"
  "$TDARRNODE_INT"
  "$QBITTORRENT_INT"
  "$JACKETT_INT"
  "$PIHOLE_PROXY"
  "$GRAFANA_MON"
  "$BLACKBOXEXPORTER_INT"
  "$BLACKBOXEXPORTER_PROXY"
  "$BLACKBOXEXPORTER_MON"
  "$YOUTUBEMANAGER_INT"
  "$YOUTUBEMANAGER_PROXY"
  "$YOUTUBEWORKER_INT"
  "$YOUTUBEWORKER_PROXY"
  "$BGUTIL_INT"
  "$BGUTIL_PROXY"
)

# First rule in the chain, and it has to be: every ACCEPT below opens one
# direction only and the replies come back on this one. The `-C || -A` pairs
# throughout make a rule land at most once but never move an existing one, so
# position is append order -- a rule added after the catch-all DROP is dead.
iptables -w 10 -C DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || \
iptables -w 10 -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# Allow containers to resolve DNS via Docker's internal DNS server.
for IP in "${dns_clients[@]}"; do
  [[ -z "$IP" ]] && continue
  for PROTO in udp tcp; do
    iptables -w 10 -C DOCKER-USER -s "$IP" -d 127.0.0.11 -p "$PROTO" --dport 53 -j ACCEPT 2>/dev/null || \
    iptables -w 10 -A DOCKER-USER -s "$IP" -d 127.0.0.11 -p "$PROTO" --dport 53 -j ACCEPT
  done
done

# The proxy hop, which for everything here bar qBittorrent is the whole of its
# egress. Destination is pinned to Squid's jelly_internal address, so that has
# to stay the address `squid` resolves to for HTTP_PROXY in .env and the one
# squid.conf's http_port listens on; a client reaching Squid on any other
# address of its own is not matched here and falls to the catch-all DROP.
for IP in "${squid_clients[@]}"; do
  [[ -z "$IP" ]] && continue
  iptables -w 10 -C DOCKER-USER -s "$IP" -d "$SQUID_INT" -p tcp --dport 3128 -j ACCEPT 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -s "$IP" -d "$SQUID_INT" -p tcp --dport 3128 -j ACCEPT
done

# Allow Squid to reply to requests from those containers.
for IP in "${squid_clients[@]}"; do
  [[ -z "$IP" ]] && continue
  iptables -w 10 -C DOCKER-USER -d "$IP" -s "$SQUID_INT" -j ACCEPT 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -d "$IP" -s "$SQUID_INT" -j ACCEPT
done

# The only ingress allowance in the chain: Cloudflare edge addresses to Jellyfin
# and nothing else, matched against the set refreshed above. IPv4 only --
# cloudflare6 is filled but no ip6tables rule reads it, and the flush leaves the
# ip6tables DOCKER-USER chain empty.
iptables -w 10 -C DOCKER-USER -m set --match-set cloudflare4 src -d "$JELLYFIN_INT" -j ACCEPT 2>/dev/null || \
iptables -w 10 -A DOCKER-USER -m set --match-set cloudflare4 src -d "$JELLYFIN_INT" -j ACCEPT

# qBittorrent's proxy_lan address reaches peers directly rather than via Squid: trackers and
# peers are arbitrary hosts on arbitrary ports, which no proxy ACL can enumerate. The one
# unrestricted path in the chain -- any destination, both protocols.
for PROTO in udp tcp; do
  iptables -w 10 -C DOCKER-USER -s "$QBITTORRENT_PROXY" -p "$PROTO" -j ACCEPT 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -s "$QBITTORRENT_PROXY" -p "$PROTO" -j ACCEPT
done

# Squid's own egress to origin servers: the rules above cover only client <->
# Squid, and SQUID_PROXY is a dns_clients member subject to the catch-all DROP.
# Keep in step with the ports squid.conf permits -- one allowed there but missing
# here stalls until connect_timeout. 5228 is FCM push, used by flaresolverr.
SQUID_EGRESS_PORTS=(80 443 5228)
for PORT in "${SQUID_EGRESS_PORTS[@]}"; do
  iptables -w 10 -C DOCKER-USER -s "$SQUID_PROXY" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -s "$SQUID_PROXY" -p tcp --dport "$PORT" -j ACCEPT
done

# cloudflared's tunnel to the Cloudflare edge, port 7844 over both protocols
# (QUIC first, TCP as fallback). It is a dns_clients member, so the catch-all
# DROP applies; without this the tunnel only survives on connections opened
# before that rule was added and dies the next time the container reconnects.
if [[ -n "$CLOUDFLARED_PROXY" ]]; then
  for PROTO in udp tcp; do
    iptables -w 10 -C DOCKER-USER -s "$CLOUDFLARED_PROXY" -p "$PROTO" --dport 7844 -j ACCEPT 2>/dev/null || \
    iptables -w 10 -A DOCKER-USER -s "$CLOUDFLARED_PROXY" -p "$PROTO" --dport 7844 -j ACCEPT
  done
fi

# Pi-hole's own upstream DNS queries, which the catch-all DROP would take.
for PROTO in udp tcp; do
  iptables -w 10 -C DOCKER-USER -s "$PIHOLE_PROXY" -p "$PROTO" --dport 53 -j ACCEPT 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -s "$PIHOLE_PROXY" -p "$PROTO" --dport 53 -j ACCEPT
done

# Grafana's UI, reachable only from the two things that actually call it: nginx proxies
# Grafana's LAN hostname here, and blackbox-exporter probes http://grafana:3000/login (see
# prometheus.yml). Both are dns_clients members whose hop the catch-all DROP would take.
for SRC in "$NGINX_MON" "$BLACKBOXEXPORTER_MON"; do
  [[ -z "$SRC" ]] && continue
  iptables -w 10 -C DOCKER-USER -s "$SRC" -d "$GRAFANA_MON" -p tcp --dport 3000 -j ACCEPT 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -s "$SRC" -d "$GRAFANA_MON" -p tcp --dport 3000 -j ACCEPT
done

# Promtail's push to Loki is a new outbound connection, not ESTABLISHED,RELATED,
# and both ends are dns_clients members subject to the catch-all DROP -- sharing
# a bridge is not enough. Canonical note for the container-to-container allows.
iptables -w 10 -C DOCKER-USER -s "$PROMTAIL_MON" -d "$LOKI_MON" -p tcp --dport 3100 -j ACCEPT 2>/dev/null || \
iptables -w 10 -A DOCKER-USER -s "$PROMTAIL_MON" -d "$LOKI_MON" -p tcp --dport 3100 -j ACCEPT
iptables -w 10 -C DOCKER-USER -d "$PROMTAIL_MON" -s "$LOKI_MON" -j ACCEPT 2>/dev/null || \
iptables -w 10 -A DOCKER-USER -d "$PROMTAIL_MON" -s "$LOKI_MON" -j ACCEPT

# Prometheus scraping cloudflared's tunnel-health metrics; same reason as above.
iptables -w 10 -C DOCKER-USER -s "$PROMETHEUS_MON" -d "$CLOUDFLARED_MON" -p tcp --dport 20241 -j ACCEPT 2>/dev/null || \
iptables -w 10 -A DOCKER-USER -s "$PROMETHEUS_MON" -d "$CLOUDFLARED_MON" -p tcp --dport 20241 -j ACCEPT
iptables -w 10 -C DOCKER-USER -d "$PROMETHEUS_MON" -s "$CLOUDFLARED_MON" -j ACCEPT 2>/dev/null || \
iptables -w 10 -A DOCKER-USER -d "$PROMETHEUS_MON" -s "$CLOUDFLARED_MON" -j ACCEPT

# PO-token fetches and blackbox probes to bgutil; same reason as above. Every
# interface pair is covered because both ends sit on jelly_internal and proxy_lan
# and which address Docker's DNS returns is not fixed.
for SRC in "$YOUTUBEWORKER_INT" "$YOUTUBEWORKER_PROXY" "$YOUTUBEMANAGER_INT" "$YOUTUBEMANAGER_PROXY" "$BLACKBOXEXPORTER_INT"; do
  [[ -z "$SRC" ]] && continue
  for DST in "$BGUTIL_INT" "$BGUTIL_PROXY"; do
    [[ -z "$DST" ]] && continue
    iptables -w 10 -C DOCKER-USER -s "$SRC" -d "$DST" -p tcp --dport 4416 -j ACCEPT 2>/dev/null || \
    iptables -w 10 -A DOCKER-USER -s "$SRC" -d "$DST" -p tcp --dport 4416 -j ACCEPT
    iptables -w 10 -C DOCKER-USER -s "$DST" -d "$SRC" -j ACCEPT 2>/dev/null || \
    iptables -w 10 -A DOCKER-USER -s "$DST" -d "$SRC" -j ACCEPT
  done
done

# The catch-all every ACCEPT above exists to carve out of: all traffic from the container
# subnets, container-to-container included. Matched per subnet rather than per discovered
# address, so a container that was added since, renamed, or simply down when discovery ran is
# covered too -- addressed individually, any of those fell through to RETURN with no restriction
# at all. Must stay the last thing appended, or nothing after it ever matches.
for SUBNET in "$SUBNET_SERVICES" "$SUBNET_LAN" "$SUBNET_MONITORING"; do
  iptables -w 10 -C DOCKER-USER -s "$SUBNET" -j DROP 2>/dev/null || \
  iptables -w 10 -A DOCKER-USER -s "$SUBNET" -j DROP
done

success 'Firewall rules applied successfully.'

# =======================================================
#                 RESTART SEERR
# =======================================================
info 'Restarting seerr.'

# Seerr is restarted only after the rules are in place.
sleep 5
run_logged RESTART-SEERR docker restart seerr

success 'Seerr restarted successfully.'

# Everything above succeeded, so there is nothing left to roll back to.
rm -f "$FIREWALL_SNAPSHOT"

# Written through a rename so the watchdog never reads a half-written file.
STEP='RECORD'
printf '%s\n' "$APPLIED_FINGERPRINT" > "${APPLIED_FILE}.tmp"
mv -f "${APPLIED_FILE}.tmp" "$APPLIED_FILE"
