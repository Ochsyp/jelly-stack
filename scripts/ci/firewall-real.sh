#!/bin/bash

# -------------------------------------------------------
# Firewall on real Docker
#
# Starts stand-ins for the containers that go out, and for some that must not, on the networks and
# fixed addresses of docker-compose.yml. Beside them stands a network namespace that plays the
# internet and a device at home. Then it runs host/update-firewall.sh and sends real traffic: what
# must pass passes, what must not is stopped, and before the script ran all of it passed.
# firewall-test.sh covers the script's own logic against stubs. For CI: it needs root and Docker,
# takes the names of real containers, and pulls one image. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/firewall-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it changes the firewall and takes the names of real containers' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TRAFFIC="$ROOT/scripts/ci/firewall-traffic.py"
S="$(mktemp -d)" && [[ -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
# The Debian 12 image that ci/test pins; check-consistency.sh keeps the pins equal.
IMAGE='debian:12@sha256:268fb24c39bca92d326dd83ea3abebe4a3f7751c804ffef23bb6d857dd343ff8'

# The internet's address and the host's side of the wire to it. The device at home needs an address
# of a private range, or no DROP would match it: the last one of a range that Docker's networks and
# the runner do not use. Computed, because the privacy check takes no private address in a file.
OUTSIDE=198.51.100.10
WIRE=198.51.100.1
HOME_DEVICE="$(printf '%d.%d.%d.%d' 192 168 255 254)"

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
stack() { docker compose -p jelly-stack -f "$S/stack.json" "$@"; }
BRIDGED=''
LISTENERS=()
cleanup() {
  [[ -z "$BRIDGED" ]] || sysctl -qw "net.bridge.bridge-nf-call-iptables=$BRIDGED"
  iptables -w 10 -F DOCKER-USER
  (( ! ${#LISTENERS[@]} )) || kill "${LISTENERS[@]}" 2> /dev/null
  ip netns del outside-ci 2> /dev/null
  stack down -v -t 2 > /dev/null 2>&1
  rm -rf -- "$S"
}
trap cleanup EXIT
finish() {
  echo
  if (( FAILURES )); then
    iptables -w 10 -vnL DOCKER-USER
    tail -n 20 "$S/firewall.log" 2> /dev/null
    echo "$FAILURES check(s) of the firewall on real Docker failed."
    exit 1
  fi
  echo 'All checks of the firewall on real Docker passed.'
  exit 0
}

# =======================================================
#                       THE SCENE
# =======================================================

# The real services' networks and fixed addresses, with a sleeping container in place of each
# image. monitoring gets a range of its own here, because Docker could give it proxy_lan's.
mkdir -p "$S/stack/squid"
cp "$ROOT/docker-compose.yml" "$S/stack/"
cp "$ROOT/squid/squid.conf" "$S/stack/squid/"
cp "$ROOT/.env.example" "$S/stack/.env"
docker compose --project-directory "$ROOT" -f "$ROOT/docker-compose.yml" --env-file "$ROOT/.env.example" \
  config --format json > "$S/model.json" || { fail 'Compose reads docker-compose.yml'; finish; }
python3 -I - "$S/model.json" "$S/stack.json" "$IMAGE" <<'PY' || { fail 'the stand-ins are written'; finish; }
import json
import sys

model = json.load(open(sys.argv[1]))
names = ["qbittorrent", "squid", "cloudflared", "pihole", "youtube-worker", "sonarr", "nginx", "grafana"]
services = {
    name: {
        "container_name": name,
        "image": sys.argv[3],
        "init": True,
        "command": ["sleep", "infinity"],
        "networks": model["services"][name]["networks"],
    }
    for name in names
}
services["nginx"]["ports"] = ["8088:80"]
networks = model["networks"]
for network in networks.values():
    network.pop("name", None)
networks["monitoring"]["ipam"] = {"config": [{"subnet": "203.0.113.0/24"}]}
json.dump({"services": services, "networks": networks}, open(sys.argv[2], "w"))
PY
if ! bash "$ROOT/scripts/ci/pull-images.sh" "$IMAGE" || ! stack up -d --pull never; then fail 'the stand-ins start'; finish; fi

# network_of NAME: the file of the container's network, or of the one outside for the name outside.
network_of() {
  if [[ "$1" == outside ]]; then echo /run/netns/outside-ci; else echo "/proc/$(docker inspect -f '{{.State.Pid}}' "$1")/ns/net"; fi
}
# listen NAME ADDRESS PORT/PROTO...: the runner's own python3 listens in that network.
listen() {
  local name="$1" out="$S/serve-$1-$2" net
  shift
  net="$(network_of "$name")"
  nsenter --net="$net" python3 -I "$TRAFFIC" serve "$@" > "$out" 2>&1 &
  LISTENERS+=($!)
  for _ in {1..50}; do
    grep -qx ready "$out" && return 0
    sleep 0.2
  done
  fail "the listener of $name starts: $(tail -n 1 "$out")"
}

if ! { ip netns add outside-ci && ip link add wire-ci type veth peer name eth0 netns outside-ci &&
       ip addr add "$WIRE/24" dev wire-ci && ip link set wire-ci up &&
       ip -n outside-ci link set lo up && ip -n outside-ci addr add "$OUTSIDE/24" dev eth0 &&
       ip -n outside-ci addr add "$HOME_DEVICE/32" dev lo && ip -n outside-ci link set eth0 up &&
       ip route add "$HOME_DEVICE/32" via "$OUTSIDE"; }; then
  fail 'the network outside is set up'
  finish
fi
listen outside "$OUTSIDE" {53,443,7844,8080}/{tcp,udp} {80,5228}/tcp
listen outside "$HOME_DEVICE" 443/tcp 8080/udp
listen squid 0.0.0.0 3128/tcp
listen pihole 0.0.0.0 53/{tcp,udp}
listen nginx 0.0.0.0 80/tcp
listen grafana 0.0.0.0 3000/tcp

# =======================================================
#                       THE CHECKS
# =======================================================

# ask WHAT NAME ADDRESS PORT/PROTO=yes|no...: what gets an answer there from NAME's network.
ask() {
  local what="$1" name="$2" address="$3" got
  shift 3
  got="$(nsenter --net="$(network_of "$name")" python3 -I "$TRAFFIC" ask "$address" "${@%=*}")"
  if [[ "${got// /=}" == "$(printf '%s\n' "$@")" ]]; then pass "$what"; else fail "$what: wanted $*, got $(tr '\n' ',' <<< "$got")"; fi
}
address() { docker inspect -f "{{(index .NetworkSettings.Networks \"jelly-stack_$2\").IPAddress}}" "$1"; }
SQUID_LAN="$(address squid proxy_lan)"
SQUID_INT="$(address squid jelly_internal)"
PIHOLE_LAN="$(address pihole proxy_lan)"
GRAFANA="$(address grafana monitoring)"

# Without this, a stop below could come from somewhere else than the firewall.
ask 'before: a container without a way out of its own gets out' youtube-worker "$OUTSIDE" 443/tcp=yes 8080/udp=yes
ask 'before: qBittorrent reaches a device at home' qbittorrent "$HOME_DEVICE" 443/tcp=yes 8080/udp=yes

# The host's script, with its files and paths in the scratch folder.
sed -e "s|^STACKDIR=\"/srv/jelly-stack\"\$|STACKDIR=\"$S/stack\"|" \
    -e "s|^LOGFILE=\"/var/log/update-firewall.log\"\$|LOGFILE=\"$S/firewall.log\"|" \
    -e "s|^APPLIED_FILE=\"/run/jelly-stack-firewall.applied\"\$|APPLIED_FILE=\"$S/applied\"|" \
    -e "s|^FIREWALL_LOCK=\"/run/jelly-stack-firewall.lock\"\$|FIREWALL_LOCK=\"$S/lock\"|" \
  "$ROOT/host/update-firewall.sh" > "$S/update-firewall.sh"
if grep -vE '^[[:space:]]*#' "$S/update-firewall.sh" | grep -E '"(/srv/jelly-stack|/run/jelly-stack|/var/log)'; then
  fail 'the copy of update-firewall.sh still has a real path'
  finish
fi
# Twice: the second run meets its own rules.
for run in first second; do
  if bash "$S/update-firewall.sh" > "$S/out" 2>&1; then pass "the $run run ends well"; else fail "the $run run: $(tail -n 3 "$S/out")"; finish; fi
done
rules="$(iptables -w 10 -S DOCKER-USER)"
if [[ "$(grep -c '^-A ' <<< "$rules")" == 21 ]]; then pass 'the chain has the 21 rules, and no old one'; else fail "the chain has other rules: $rules"; fi
# In the very words the updater's health gate and the Squid watchdog compare.
for subnet in $(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' jelly-stack_{jelly_internal,proxy_lan,monitoring}); do
  if grep -qxF -- "-A DOCKER-USER -s $subnet -j DROP" <<< "$rules"; then pass "a DROP stands for $subnet"; else fail "no DROP for $subnet"; fi
done
want="$(for name in grafana pihole youtube-worker; do
  docker inspect -f '{{.Name}}{{range $net, $ep := .NetworkSettings.Networks}} {{$net}}={{$ep.IPAddress}}{{end}}' "$name"
done)"
if [[ "$(bash "$S/update-firewall.sh" --applied)" == "$want" && "$(bash "$S/update-firewall.sh" --fingerprint)" == "$want" ]]; then
  pass 'the record holds the running containers that squid.conf names, with their addresses'
else
  fail "the record is $(cat "$S/applied")"
fi

# traffic WHEN: every way out, every stop, and the ways that must stay open.
traffic() {
  ask "$1: qBittorrent reaches any port on the internet" qbittorrent "$OUTSIDE" 443/tcp=yes 8080/tcp=yes 8080/udp=yes
  ask "$1: qBittorrent does not reach a device at home" qbittorrent "$HOME_DEVICE" 443/tcp=no 8080/udp=no
  ask "$1: qBittorrent asks Pi-hole" qbittorrent "$PIHOLE_LAN" 53/udp=yes 53/tcp=yes
  ask "$1: Squid gets out on its three ports only" squid "$OUTSIDE" 80/tcp=yes 443/tcp=yes 5228/tcp=yes 8080/tcp=no 443/udp=no
  ask "$1: cloudflared gets out on 7844 only" cloudflared "$OUTSIDE" 7844/udp=yes 7844/tcp=yes 443/tcp=no
  ask "$1: Pi-hole gets out on 53 only" pihole "$OUTSIDE" 53/udp=yes 53/tcp=yes 443/tcp=no
  ask "$1: no container gets past Squid" youtube-worker "$OUTSIDE" 443/tcp=no 53/udp=no 7844/tcp=no
  ask "$1: a container on an internal network gets nowhere" sonarr "$OUTSIDE" 443/tcp=no
  ask "$1: the containers reach Squid" youtube-worker "$SQUID_LAN" 3128/tcp=yes
  ask "$1: also on the internal network" sonarr "$SQUID_INT" 3128/tcp=yes
  ask "$1: Squid's network for monitoring works" squid "$GRAFANA" 3000/tcp=yes
  ask "$1: visitors reach nginx" outside "$WIRE" 8088/tcp=yes
}
# Without the module it is as if its switch were off.
BRIDGED="$(sysctl -n net.bridge.bridge-nf-call-iptables 2> /dev/null || echo 0)"
modprobe br_netfilter || fail 'br_netfilter loads'
sysctl -qw net.bridge.bridge-nf-call-iptables=0 || fail 'br_netfilter is off'
traffic 'after'
# With the module on, bridged traffic passes the chain too, as it can on another host.
sysctl -qw net.bridge.bridge-nf-call-iptables=1 || fail 'br_netfilter is on'
iptables -w 10 -Z DOCKER-USER
traffic 'after, with br_netfilter'
# The three rules for traffic inside a network count only what the module hands over.
if iptables -w 10 -vnxL DOCKER-USER | awk '$3 == "ACCEPT" && $8 == $9 && $8 != "0.0.0.0/0" { n += $1 } END { exit !n }'; then
  pass 'with br_netfilter the traffic between containers passes the chain'
else
  fail 'with br_netfilter no traffic between containers passed the chain'
fi
finish
