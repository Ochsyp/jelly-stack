#!/bin/bash

# -------------------------------------------------------
# cAdvisor on real Docker
#
# Starts cAdvisor as docker-compose.yml defines it, from its pinned image, beside two small
# containers whose health checks pass and fail. It proves that a new pin still serves what the
# alert rules and dashboards of this repository read: each container metric they name, and the
# health of both containers by name. For CI: it needs root and Docker, takes cAdvisor's real name
# and network, and pulls two images. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/cadvisor-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it takes the name of the real container' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE=busybox:1.37.0@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
stack() { docker compose -p cadvisor-ci --project-directory "$ROOT" -f "$ROOT/docker-compose.yml" --env-file "$ROOT/.env.example" "$@"; }
cleanup() {
  docker rm -f health-good-ci health-bad-ci > /dev/null 2>&1
  stack down -t 5 > /dev/null 2>&1
}
trap cleanup EXIT
finish() {
  echo
  if (( FAILURES )); then
    docker logs cadvisor 2>&1 | tail -n 30
    echo "$FAILURES check(s) of cAdvisor on real Docker failed."
    exit 1
  fi
  echo 'All checks of cAdvisor on real Docker passed.'
  exit 0
}

mapfile -t METRICS < <(grep -rhoE '\bcontainer_[a-z_]+' "$ROOT/grafana/provisioning/alerting/rules.yaml" \
  "$ROOT/grafana/provisioning/dashboards/jelly-stack" | sort -u)
[[ " ${METRICS[*]} " == *' container_health_state '* ]] || { fail 'no rule or dashboard names container_health_state'; finish; }

for want in 'good true' 'bad false'; do
  docker run -d --init --name "health-${want% *}-ci" --network none --health-cmd "${want#* }" --health-interval 1s \
    --health-retries 1 "$IMAGE" sleep infinity > /dev/null || fail "the ${want% *} container starts"
done
echo "      image store: $(docker info -f '{{.Driver}} {{.DriverStatus}}')"
if ! stack pull -q --policy missing cadvisor || ! stack up -d --no-deps --pull never cadvisor; then
  fail 'cAdvisor starts from the image docker-compose.yml names'
  finish
fi

# True once cAdvisor reports the health $2 for container $1. A sample ends in its value and time.
health_is() { grep -qE "^container_health_state\{.*name=\"$1\".*\} $2( |\$)" <<< "$PAGE"; }
PAGE=''
for _ in $(seq 60); do
  PAGE="$(docker exec cadvisor wget -qO- http://localhost:8080/metrics 2>/dev/null)"
  health_is health-good-ci 1 && health_is health-bad-ci 0 && break
  sleep 2
done
if health_is health-good-ci 1; then pass 'a healthy container is 1'; else fail 'a healthy container is not 1'; fi
if health_is health-bad-ci 0; then pass 'an unhealthy container is 0'; else fail 'an unhealthy container is not 0'; fi
for metric in "${METRICS[@]}"; do
  if grep -qE "^$metric\{.*name=\"health-good-ci\"" <<< "$PAGE"; then pass "$metric"; else fail "$metric has no series for a container"; fi
done
finish
