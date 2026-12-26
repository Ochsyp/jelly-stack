#!/bin/bash

# -------------------------------------------------------
# Container update on real Docker
#
# Runs host/update-containers.sh on a made-up stack of two small containers, whose image the
# Compose file pins by digest, on a host with an old pin, one in use, a tagged image of the same
# repository, another repository's pin and a local image. update-containers-test.sh covers the
# logic against a stub; this vouches for how the real Docker names, lists and refuses images. For
# CI: it prunes images, takes the names squid and jellyfin, and pulls five small images. Exits 1
# on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/update-containers-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it prunes images' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
LOG="$S/update-containers.log"
PIN=busybox:1.37.0@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028
OLD=busybox:1.36.1@sha256:73aaf090f3d85aa34ee199857f03fa3a95c8ede2ffd4cc2cdb5b94e566b11662
USED=busybox:1.35.0@sha256:98ad9d1a2be345201bb0709b0d38655eb1b370145c7d94ca1fe9c421f76e245a
TAGGED=busybox:1.34.1
OTHER=hello-world:latest@sha256:8c1bdbe92e92a6c632bd8ece95b3547a40c7607df1e44fd91f649a030a4abdd1
LOCAL=jelly-stack/youtube-manager:latest
USER_C="uc-used-$$"

FAILURES=0
CASE='setup'
CASE_OK=1
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }
begin() { CASE="$1"; CASE_OK=1; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; else sed 's/^/      log: /' "$LOG"; docker image ls --digests; fi; }
finish() {
  echo
  if (( FAILURES )); then echo "$FAILURES container update check(s) on real Docker failed."; exit 1; fi
  echo 'All container update checks on real Docker passed.'
  exit 0
}
cleanup() {
  docker rm -f squid jellyfin "$USER_C" > /dev/null 2>&1
  docker image rm "$LOCAL" > /dev/null 2>&1
  rm -rf -- "$S"
}
trap cleanup EXIT

mkdir -p "$S/stack/host"
printf '#!/bin/bash\necho run >> %q\n' "$S/firewall.log" > "$S/stack/host/update-firewall.sh"
printf 'JELLYFIN_URL=\nJELLYFIN_TOKEN=\n' > "$S/stack/.env"
cat > "$S/stack/docker-compose.yml" <<EOF
name: uc-ci
services:
  squid: &small
    container_name: squid
    image: $PIN
    init: true
    network_mode: none
    command: sleep infinity
  jellyfin:
    <<: *small
    container_name: jellyfin
EOF
# Jellyfin's question finds no curl here; it is asked twelve times, so without the wait between.
sed -e "s|\"/var/log/update-containers.log\"|\"$LOG\"|; s|^cd /srv/jelly-stack\$|cd \"$S/stack\"|; s|^  sleep 10\$|  sleep 0|" \
    -e "s|\"/var/lib/jelly-stack/transaction\"|\"$S/transaction\"|" "$ROOT/host/update-containers.sh" > "$S/update-containers.sh"
for line in "LOGFILE=\"$LOG\"" "cd \"$S/stack\"" "TRANSACTION=\"$S/transaction\"" '  sleep 0'; do
  grep -qxF -- "$line" "$S/update-containers.sh" || fail "host/update-containers.sh has no line to point at the scratch folder: $line"
done
# The updater removed two of them if this ran before.
bash "$ROOT/scripts/ci/pull-images.sh" "$PIN" "$OLD" "$USED" "$TAGGED" "$OTHER" || fail 'the images are here'
docker tag "$TAGGED" "$LOCAL" || fail 'docker tag'
docker run -d --init --name "$USER_C" --network none "$USED" sleep infinity > /dev/null || fail 'docker run'
echo "      image store: $(docker info -f '{{.Driver}} {{.DriverStatus}}')"
(( FAILURES == 0 )) || finish

here() { docker image inspect "$1" > /dev/null 2>&1; }
update() {
  : > "$LOG"
  timeout 300 bash "$S/update-containers.sh" > /dev/null 2>&1
  RC=$?
  [[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
  [[ "$(tail -n 1 "$LOG")" == *'Jelly Stack update complete.' ]] || fail 'the log does not end with the completion line'
  ! grep -q '^\[ERROR\]' "$LOG" || fail 'an [ERROR] line'
  [[ "$(docker inspect -f '{{.Config.Image}} {{.State.Running}}' squid 2>&1)" == "$PIN true" ]] || fail 'squid does not run on the pinned image'
  for image in "$PIN" "$TAGGED" "$OTHER" "$LOCAL"; do here "$image" || fail "$image is gone"; done
}

begin 'the old pin goes, and the one a container uses stays with a [WARN]'
update
! here "$OLD" || fail 'the old pin is still here'
here "$USED" || fail 'the image in use is gone'
grep -q "^\[WARN\].*${USED#*@}" "$LOG" || fail 'no [WARN] line about the image in use'
end

begin 'once no container uses it, the next night removes it'
docker rm -f "$USER_C" > /dev/null || fail 'docker rm'
update
! here "$USED" || fail 'the old pin is still here'
end
finish
