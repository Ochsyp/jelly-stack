#!/bin/bash

# -------------------------------------------------------
# Cross-file consistency check
#
# Values that several files hard-code must agree with .env.example, the one place
# they are documented. Prints one line per mismatch and exits 1 if there is any.
# Runs in Git Bash on the workstation and in CI; reads only tracked files.
# -------------------------------------------------------

set -euo pipefail

# The repo root, whatever directory this is started from.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAILED=0
CHECKS=0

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
# the model `docker compose config` builds (scripts/ci/check-image-mask.py). Here: host/crontab
# must write the image into exactly that folder, since anywhere else on the media disk Jellyfin,
# which runs as root, reads it and its weekly copies past their root-only mode; and that check
# must look for the same folder, or it passes on nothing. Every uncommented crontab line that
# names image-backup counts, whatever path or wrapper runs it, so a second one fails too.
IMAGE_DIR="$(env_value DOCKERSTORAGEDIR)/media/.image-backup"
IMAGE_PATH="$(awk '!/^[[:space:]]*#/ && /image-backup/ { print $NF }' host/crontab)"
expect_equal "host/crontab image-backup folder" "${IMAGE_PATH%/*}" "$IMAGE_DIR"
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

# qBittorrent's WebUI port is hard-coded in the nginx vhost and the blackbox target list.
QBT_PORT="$(env_value QBITTORRENT_PORT)"
expect_equal "nginx/conf.d/qbittorrent.conf port" \
  "$(sed -n 's/.*proxy_pass http:\/\/$upstream_host:\([0-9]*\);.*/\1/p' nginx/conf.d/qbittorrent.conf)" "$QBT_PORT"
expect_equal "prometheus/prometheus.yml qbittorrent target port" \
  "$(sed -n 's/.*http:\/\/qbittorrent:\([0-9]*\).*/\1/p' prometheus/prometheus.yml)" "$QBT_PORT"

if (( FAILED )); then
  exit 1
fi
echo "consistency: $CHECKS checks passed"
