#!/bin/bash

# -------------------------------------------------------
# youtube-manager on real Docker
#
# Starts the web page, the worker and the token provider as docker-compose.yml defines them, from
# their pinned images, on empty folders. It proves what no stub can: both containers turn healthy,
# the page answers under the name .env gives it and under no other, the provider is the release of
# the worker's plugin, and the worker files nothing without the marker of the media disk. It downloads no video. For CI: it needs root and Docker, takes
# the containers' real names and two networks, and pulls two images. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/youtube-image-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it takes the names of the real containers' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
SERVICES=(youtube-manager youtube-worker bgutil-provider)

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
stack() { docker compose -p ytm-ci --project-directory "$S/stack" -f "$ROOT/docker-compose.yml" --env-file "$S/stack/.env" "$@"; }
cleanup() {
  stack down -t 5 > /dev/null 2>&1
  rm -rf -- "$S"
}
trap cleanup EXIT
finish() {
  local c
  echo
  if (( FAILURES )); then
    for c in "${SERVICES[@]}"; do echo "--- log of $c"; docker logs "$c" 2>&1 | tail -n 20; done
    echo "$FAILURES check(s) of youtube-manager on real Docker failed."
    exit 1
  fi
  echo 'All checks of youtube-manager on real Docker passed.'
  exit 0
}

mkdir -p "$S/stack/youtube-manager/data" "$S/mnt/media/Videos" "$S/mnt/downloads/youtube"
chmod 755 "$S"
sed -e "s|^DOCKERCONFDIR=.*|DOCKERCONFDIR=$S/stack|; s|^DOCKERSTORAGEDIR=.*|DOCKERSTORAGEDIR=$S/mnt|" \
  "$ROOT/.env.example" > "$S/stack/.env"
value() { sed -n "s/^$1=//p" "$S/stack/.env"; }
: > "$S/mnt/media/Videos/.library-mounted"
chown -R "$(value PUID):$(value PGID)" "$S/mnt"

# As an install recreates them: nothing is built.
if ! stack pull -q --policy missing "${SERVICES[@]}" || ! stack up -d --no-deps --no-build --pull never "${SERVICES[@]}"; then
  fail 'the three containers start from the images docker-compose.yml names'
  finish
fi
pass 'the three containers start from the images docker-compose.yml names'

# The worker's check runs once a minute, so its first answer takes that long.
health() { docker inspect -f '{{.State.Health.Status}}' "$1" 2>&1; }
for c in youtube-manager youtube-worker; do
  for _ in $(seq 120); do
    [[ "$(health "$c")" == healthy ]] && break
    sleep 2
  done
  if [[ "$(health "$c")" == healthy ]]; then pass "$c is healthy"; else fail "$c is $(health "$c") after 4 minutes"; fi
done

# The status the page answers with to a request for host $1.
page() {
  docker exec youtube-manager curl -sS --noproxy '*' -o /dev/null -w '%{http_code}' -H "Host: $1" http://127.0.0.1:8080/ 2>&1
}
name="$(value YTM_ALLOWED_HOSTS)"
for want in "200 ${name:-no-name-in-env}" '200 youtube-manager' '400 other.example.invalid'; do
  got="$(page "${want#* }")"
  if [[ "$got" == "${want%% *}" ]]; then pass "the page answers $got to ${want#* }"; else fail "the page answers $got to ${want#* }, expected ${want%% *}"; fi
done

# The provider answers over the containers' network, and is the release the worker's plugin is.
components="$(docker logs youtube-worker 2>&1 | grep -m 1 'Components: ')"
echo "      ${components:-no Components line}"
plugin="$(sed -nE 's/.*bgutil[a-z-]* ([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' <<< "$components")"
provider="$(docker exec youtube-worker curl -fsS --noproxy '*' http://bgutil-provider:4416/ping 2>&1 | sed -nE 's/.*"version": *"([^"]+)".*/\1/p')"
if [[ -n "$plugin" && "$plugin" == "$provider" ]]; then
  pass "the provider and the worker's plugin are both $plugin"
else
  fail "the provider is '$provider', the worker's plugin '$plugin'"
fi
if [[ -n "$components" && ! "$components" =~ not\ installed|unknown|not\ found ]]; then pass 'the worker finds its components'; else fail 'the worker misses a component'; fi
version="$(sed -nE 's|^ +image: ghcr\.io/ochsyp/youtube-manager:([0-9.]+)@.*|\1|p' "$ROOT/docker-compose.yml" | head -n 1)"
if [[ -n "$version" && "$components" == *"youtube-manager $version,"* ]]; then pass "the worker runs release $version"; else fail "the worker does not run release '$version'"; fi

# Whether the worker would file a video, asked with the environment docker-compose.yml gives it.
ready() {
  docker exec -u "$(value PUID):$(value PGID)" youtube-worker python -c 'from youtube_manager import organizer; print(organizer.library_ready())' 2>/dev/null | tail -n 1
}
got="$(ready)"
if [[ "$got" == True ]]; then pass 'the worker files videos while the marker is on the media disk'; else fail "the worker with the marker: '$got'"; fi
rm -f -- "$S/mnt/media/Videos/.library-mounted"
got="$(ready)"
if [[ "$got" == False ]]; then pass 'without the marker it files nothing'; else fail "the worker without the marker: '$got'"; fi

owner="$(stat -c '%u:%g' "$S/stack/youtube-manager/data/youtube.db" 2>&1)"
if [[ "$owner" == "$(value PUID):$(value PGID)" ]]; then pass "the database belongs to $owner"; else fail "the database: $owner"; fi
finish
