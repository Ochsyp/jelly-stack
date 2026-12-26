#!/bin/bash

# -------------------------------------------------------
# Alloy on real Docker
#
# Starts Alloy and Loki as docker-compose.yml defines them, beside made-up containers and log files
# whose lines are in alloy-lines.py. It proves what `alloy validate` cannot: each line reaches Loki
# with the level and the redactions the file says, a restart sends no file twice, and the counter
# the dropped-lines alert reads exists. For CI: it needs root and Docker, takes the names of real
# containers, and pulls three images. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/alloy-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it takes the names of real containers' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
IMAGE=busybox:1.37.0@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
lines() { python3 -I "$ROOT/scripts/ci/alloy-lines.py" "$@"; }
mapfile -t NAMES < <(lines names)
stack() { docker compose -p alloy-ci --project-directory "$ROOT" -f "$ROOT/docker-compose.yml" -f "$S/ci.yml" --env-file "$S/env" "$@"; }
cleanup() {
  docker rm -f "${NAMES[@]}" > /dev/null 2>&1
  stack down -v -t 5 > /dev/null 2>&1
  rm -rf -- "$S"
}
trap cleanup EXIT
finish() {
  echo
  if (( FAILURES )); then
    docker logs alloy 2>&1 | tail -n 40
    echo "$FAILURES check(s) of Alloy on real Docker failed."
    exit 1
  fi
  echo 'All checks of Alloy on real Docker passed.'
  exit 0
}

lines write "$S" || { fail 'the made-up lines are written'; finish; }
mkdir -p "$S/stack/alloy/data" "$S/stack/promtail/positions" "$S/stack/loki/data"
cp "$ROOT/alloy/config.alloy" "$S/stack/alloy/"
cp "$ROOT/loki/loki-config.yml" "$S/stack/loki/"
# docker-compose.yml runs Loki as PUID:PGID.
chown "$(sed -n 's/^PUID=//p' "$ROOT/.env.example"):$(sed -n 's/^PGID=//p' "$ROOT/.env.example")" "$S/stack/loki/data"
sed -e "s|^DOCKERCONFDIR=.*|DOCKERCONFDIR=$S/stack|" -e "s|^DOCKERSTORAGEDIR=.*|DOCKERSTORAGEDIR=$S/mnt|" \
  "$ROOT/.env.example" > "$S/env"
# Loki keeps its address on the network but gives its container name to the made-up one. Its version
# is the one ci/test checks the LogQL with, and the host's logs are the made-up ones.
cat > "$S/ci.yml" <<EOF
services:
  loki:
    container_name: loki-ci
    image: grafana/loki:3.7.9@sha256:0db216b630ae1f348a1584c67f3cead8b4c1fc839169a39501db664744158e28
  alloy:
    volumes:
      - $S/host-logs:/host-logs:ro
EOF

if ! stack pull -q --policy missing loki alloy || ! stack up -d --no-deps --pull never loki; then
  fail 'Loki starts from the image docker-compose.yml names'
  finish
fi
for name in "${NAMES[@]}"; do
  docker run -d --init --name "$name" --network none -v "$S/containers/$name:/lines:ro" "$IMAGE" \
    sh -c 'cat /lines; sleep 3600' > /dev/null || fail "the made-up container $name starts"
done

# The networks are internal, so the host asks at the containers' addresses.
address() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1"; }
# True once $1 answers, within a minute.
answers() {
  for _ in $(seq 30); do
    curl -fsS --noproxy '*' -o /dev/null -m 5 "$1" 2> /dev/null && return 0
    sleep 2
  done
  return 1
}
LOKI="http://$(address loki-ci):3100"
if ! answers "$LOKI/ready"; then docker logs loki-ci 2>&1 | tail -n 20; fail 'Loki is ready'; finish; fi

# start CASE: (re)start Alloy; it must answer the probe in prometheus.yml.
start() {
  if ! stack up -d --no-deps --pull never alloy; then fail "$1: Compose starts Alloy"; finish; fi
  ALLOY="http://$(address alloy):12345"
  if answers "$ALLOY/-/ready"; then pass "$1: Alloy is ready"; else fail "$1: Alloy is not ready"; finish; fi
}
# compare CASE [files]: Loki must hold exactly the expected entries, all or those from files.
compare() {
  local got
  if got="$(NO_PROXY='*' lines check "$LOKI" "${@:2}")"; then pass "$1: Loki holds every line as expected"; else fail "$1: Loki differs"; fi
  grep -v '^PASS' <<< "$got"
}

start 'first start'
compare 'first start'

metric="$(curl -fsS --noproxy '*' "$ALLOY/metrics" | grep '^loki_write_dropped_entries_total{')"
if [[ -n "$metric" ]] && ! grep -qv ' 0$' <<< "$metric"; then pass 'the dropped-lines counter is there, at 0'; else fail "the dropped-lines counter: '$metric'"; fi

# Lines read again from a file get a new time, so Loki would hold them twice. A container's last
# second is always read again, with its old times, so only the files are compared.
stack stop alloy > /dev/null 2>&1 || fail 'Alloy stops'
start 'after a restart'
sleep 15
compare 'after a restart' files

# Alloy finds a container's position again only under the same labels, so none may change with a
# restart of the container, as its address does.
positions="$(cat "$S/stack/alloy/data/loki.source.docker.containers/positions.yml" 2>&1)"
if grep -qF 'container="jellyfin"' <<< "$positions" && ! grep -q '__meta_docker_network' <<< "$positions"; then
  pass "a container's position has no address in it"
else
  fail "the containers' positions: $positions"
fi
finish
