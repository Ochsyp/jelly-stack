#!/bin/bash

# -------------------------------------------------------
# Jellyfin's user on real Docker
#
# Follows docs/setup.md, Jellyfin's user, with Jellyfin as docker-compose.yml defines it: started as
# root on empty folders, moved to a normal user, and back. After each change Jellyfin must answer,
# run as the user .env names, and leave no file that user does not own. For CI: it needs root and
# Docker, takes Jellyfin's real name and network, and pulls its image. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/jellyfin-user-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it takes the name of the real container' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
OWNER=1000:1000

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
stack() { docker compose -p jellyfin-ci --project-directory "$ROOT" -f "$ROOT/docker-compose.yml" -f "$S/networks.yml" --env-file "$S/env" "$@"; }
# -v: the image keeps /cache in a volume without a name.
cleanup() {
  stack down -v -t 5 > /dev/null 2>&1
  rm -rf -- "$S"
}
trap cleanup EXIT
finish() {
  echo
  if (( FAILURES )); then
    docker logs jellyfin 2>&1 | tail -n 40
    echo "$FAILURES check(s) of Jellyfin's user on real Docker failed."
    exit 1
  fi
  echo "All checks of Jellyfin's user on real Docker passed."
  exit 0
}

mkdir -p "$S/mnt/jellyfin-config" "$S/mnt/media" "$S/stack/jellyfin/jellyfin-cert"
sed -e "s|^DOCKERCONFDIR=.*|DOCKERCONFDIR=$S/stack|" -e "s|^DOCKERSTORAGEDIR=.*|DOCKERSTORAGEDIR=$S/mnt|" \
  "$ROOT/.env.example" > "$S/env"
# Compose makes the networks in any order. Without a subnet of its own, monitoring can be given
# proxy_lan's before proxy_lan is made, and Docker then refuses proxy_lan.
printf 'networks: {monitoring: {ipam: {config: [{subnet: 192.0.2.0/24}]}}}\n' > "$S/networks.yml"

# start CASE UID: (re)create Jellyfin from $S/env. Within two minutes it must be healthy, as UID.
start() {
  local health='' uid
  if ! stack up -d --no-deps --pull never jellyfin; then fail "$1: Compose starts Jellyfin"; finish; fi
  for _ in $(seq 60); do
    health="$(docker exec jellyfin curl -fsS --noproxy '*' http://localhost:8096/health 2>/dev/null)"
    [[ "$health" == Healthy ]] && break
    sleep 2
  done
  if [[ "$health" == Healthy ]]; then pass "$1: Jellyfin is healthy"; else fail "$1: Jellyfin is not healthy: '$health'"; finish; fi
  uid="$(docker exec jellyfin id -u)"
  if [[ "$uid" == "$2" ]]; then pass "$1: it runs as $2"; else fail "$1: it runs as '$uid', not $2"; fi
}
# Every file in /config and /cache that is not UID's.
others() { docker exec -u 0 jellyfin find /config /cache ! -user "$1" 2>&1; }

if ! stack pull -q --policy missing jellyfin; then fail "Jellyfin's image is pulled"; finish; fi
# runs_as USER: write JELLYFIN_USER into .env; an empty USER takes the line out.
runs_as() {
  sed -i '/^JELLYFIN_USER=/d' "$S/env"
  [[ -z "$1" ]] || echo "JELLYFIN_USER=$1" >> "$S/env"
}
runs_as ''
if [[ "$(stack config -q 2>&1)" == *'JELLYFIN_USER is missing from .env'* ]]; then pass 'Compose refuses to start without JELLYFIN_USER'; else fail 'Compose does not ask for JELLYFIN_USER'; fi
runs_as 0:0
start 'as root' 0
if [[ -n "$(docker exec -u 0 jellyfin find /config -type f -user 0)" ]]; then pass "root's files are in /config"; else fail 'root wrote no file into /config, so the move proves nothing'; fi

runs_as "$OWNER"
docker exec -u 0 jellyfin chown -R "$OWNER" /config /cache || fail 'the chown of step 2'
start 'as a normal user' "${OWNER%:*}"
left="$(others "${OWNER%:*}")"
# Root's Jellyfin runs on during the chown and can write a file after it. Step 4 then says to repeat
# step 2 and restart. Jellyfin is no longer root by now, so one more time must do.
if [[ -n "$left" ]]; then
  echo "      written by root during step 2: $left"
  docker exec -u 0 jellyfin chown -R "$OWNER" /config /cache || fail 'the repeated chown'
  docker restart jellyfin > /dev/null || fail 'Jellyfin restarts'
  start 'after the repeated step 2' "${OWNER%:*}"
  left="$(others "${OWNER%:*}")"
fi
if [[ -z "$left" ]]; then pass "every file is the normal user's"; else fail "files of another user: $left"; fi
if docker exec jellyfin touch /config/written-ci /cache/written-ci; then pass 'it writes /config and /cache'; else fail 'it cannot write /config or /cache'; fi

runs_as 0:0
start 'the way back' 0
finish
