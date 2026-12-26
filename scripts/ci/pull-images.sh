#!/bin/bash
# Pulls the images a CI stage needs before its first test, each one once.
#   pull-images.sh IMAGE...
# Docker Hub limits the pulls of an address, and a hosted runner shares its address with others.
# So the runner's Docker asks Google's public mirror of Docker Hub first and Docker Hub second,
# for every pull after this too, those of a script under test included. A digest makes the source
# irrelevant for safety: Docker refuses content that does not match it. Only the images that
# docker-compose.yml follows by a tag have none here; the mirror can be some hours behind there.
# An image that cannot be had is tried again over some minutes. Then one line names it and the
# stage ends, because every test would fail for the same reason.
# Exit: 0 when every image is here, 1 when one is not, 2 outside GitHub Actions, 64 usage.
set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'pull-images.sh: runs on a GitHub runner only; it changes the settings of Docker' >&2
  exit 2
fi
(( $# )) || { echo 'usage: pull-images.sh IMAGE...' >&2; exit 64; }

MIRROR=https://mirror.gcr.io
DAEMON=/etc/docker/daemon.json
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$tmp"' EXIT

mirrored() { [[ "$(docker info -f '{{range .RegistryConfig.Mirrors}}{{.}} {{end}}' 2> /dev/null)" == *"$MIRROR"* ]]; }
use_mirror() {
  python3 -I - "$DAEMON" "$MIRROR" <<'EOF' && systemctl reload docker
import json
import os
import sys

path, mirror = sys.argv[1:]
settings = {}
if os.path.exists(path):
    with open(path) as f:
        settings = json.load(f)
settings["registry-mirrors"] = [mirror]
with open(path, "w") as f:
    json.dump(settings, f)
EOF
  for _ in 1 2 3 4 5; do mirrored && return; sleep 1; done
  return 1
}
mirrored || use_mirror || echo "::warning::pull-images: Docker does not use $MIRROR; it asks Docker Hub alone"

mapfile -t missing < <(printf '%s\n' "$@" | sort -u)
for wait in 0 30 60 120; do
  if (( wait )); then
    echo "pull-images: ${#missing[@]} image(s) refused, next try in $wait s"
    sleep "$wait"
  fi
  pids=()
  for i in "${!missing[@]}"; do
    docker image inspect "${missing[i]}" > /dev/null 2>&1 ||
      timeout 180 docker pull -q "${missing[i]}" > /dev/null 2> "$tmp/$i" &
    pids[i]=$!
  done
  left=() reason=''
  for i in "${!missing[@]}"; do
    wait "${pids[i]}" && continue
    left+=("${missing[i]}")
    reason="$(tail -n 1 "$tmp/$i" 2> /dev/null)"
  done
  missing=("${left[@]}")
  if (( ${#missing[@]} == 0 )); then
    echo 'pull-images: every image is here'
    exit 0
  fi
done
echo "::error::pull-images: could not get ${missing[*]} in four tries over some minutes, so no test runs. The last answer: ${reason:-none within 180 s}"
exit 1
