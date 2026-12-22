#!/bin/bash

# -------------------------------------------------------
# Preflight with real Docker
#
# Runs the preflight of host/update-release.sh on this repository's own files with the real
# Compose, systemd-analyze and service images, which the stub in preflight-test.sh cannot
# vouch for. A good release must pass, and a broken config of each kind must be refused. For
# CI: it needs root, Docker and network access, and pulls seven images. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" bash scripts/ci/preflight-real.sh
# -------------------------------------------------------

JSU_EXTRA_TOOLS='python3 env df mktemp cp wc basename dirname tail head docker systemd-analyze openssl tar'
# The nightly run stops at "would install", as in preflight-test.sh: this harness tests the
# preflight, and apply-test.sh tests the install. The test bed's clock says 05:00, inside the
# install window, so without this the nightly case would install on the runner.
JSU_NIGHTLY_APPLY=0

# The first release is this repository. The cron line for the installed updater goes, because
# the fixture's updater names a scratch path, and the mask checker looks at the scratch disk.
# The recover unit runs the installed updater, which a real host always has before a preflight
# (the bootstrap installs it first); here it points at the test bed's installed copy, so that
# systemd-analyze finds the command it names. The preflight pulls every image the host lacks,
# so each service no check runs in gets the small blackbox image, which is here already; the
# locally built one keeps its name, which must not be looked for in a registry.
fixture_extra() {
  git -c safe.directory="$ROOT" -C "$ROOT" ls-files -z | tar -C "$ROOT" --null -T - -cf - | tar -C "$WORK" -xf -
  cp "$COPY" "$WORK/host/update-release.sh"
  sed -i '/update-release\.sh$/d' "$WORK/host/cron.d/jelly-stack"
  sed -i "s|/usr/local/lib/jelly-stack/update-release\.sh|$INSTALLED|" "$WORK/host/update-release-recover.service"
  sed -i "s|^FOLDER = .*|FOLDER = \"$R/mnt/media/.image-backup\"|" "$WORK/scripts/ci/check-image-mask.py"
  sed -i -E '/^ +image: (nginx:|ubuntu\/squid:|prom\/prometheus:|grafana\/(loki|promtail):|prom\/blackbox-exporter:|jelly-stack\/)/!s|^( +image: ).*|\1prom/blackbox-exporter:latest|' \
    "$WORK/docker-compose.yml"
  g -C "$WORK" add -A
}

# shellcheck source=scripts/ci/update-release-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/update-release-lib.sh"

SECRET=planted-secret-value

# The real sleep, as a host has it: the Promtail check waits its 15 s for Docker to start the
# check container. The test bed's sleep returns at once, so the check would look before Docker
# had created it.
printf '#!/bin/bash\nexec %q "$@"\n' "$(PATH=/usr/bin:/bin command -v sleep)" > "$BIN/sleep"

# A failed case also shows the preflight's tool output, which the log only points to, with the
# planted secret hidden.
eval "$(declare -f end | sed '1s/^end /lib_end /')"
end() {
  if (( ! CASE_OK )) && [[ -s "$STATE/preflight-detail" ]]; then
    sed -e "s/$SECRET/<secret>/g" -e 's/^/      detail: /' "$STATE/preflight-detail" | tail -n 20
  fi
  lib_end
}
if (( EUID != 0 )) || ! docker info > /dev/null 2>&1; then
  echo 'FAIL  setup: this harness needs root and a running Docker'
  exit 1
fi
if ! docker compose --env-file "$ROOT/.env.example" -f "$ROOT/docker-compose.yml" --project-directory "$ROOT" \
     pull -q nginx squid prometheus loki blackbox-exporter promtail; then
  echo 'FAIL  setup: could not pull the images the checks run in'
  exit 1
fi

# A host for this case: .env, the host-only files from their examples, throwaway certificates,
# and every folder Compose binds.
real_begin() {
  local f src
  begin "$1"
  # The bootstrap installs the updater with mode 0755; systemd-analyze checks that bit.
  chmod 755 "$INSTALLED"
  g -C "$WORK" clean -fdxq
  sed -e "s|^DOCKERCONFDIR=.*|DOCKERCONFDIR=$STACK|" -e "s|^DOCKERSTORAGEDIR=.*|DOCKERSTORAGEDIR=$R/mnt|" \
    -e "s|^TUNNEL_TOKEN=.*|TUNNEL_TOKEN=$SECRET|" "$STACK/.env.example" > "$STACK/.env"
  for f in cloudflared/config.yml prometheus/targets/blackbox-external.yml \
           prometheus/targets/blackbox-internal-lan.yml squid/blackbox_targets.txt \
           squid/subtitle_domains.txt squid/torrent_domains.txt; do
    cp "$STACK/$f.example" "$STACK/$f"
  done
  mkdir -p "$R/mnt/media/.image-backup" "$STACK/nginx/certs" "$STACK/youtube-manager"
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=ci \
    -keyout "$STACK/nginx/certs/jellyfin.key" -out "$STACK/nginx/certs/jellyfin.crt" 2>/dev/null
  while IFS= read -r src; do
    [[ "$src" == "$R"/* && ! -e "$src" ]] || continue
    if [[ "$src" == *.json ]]; then
      mkdir -p "$(dirname "$src")"
      : > "$src"
    else
      mkdir -p "$src"
    fi
  done < <(docker compose -p jelly-stack --project-directory "$STACK" -f "$STACK/docker-compose.yml" \
             --env-file "$STACK/.env" --profile '*' config --format json |
           python3 -I -c 'import json, sys
for s in json.load(sys.stdin)["services"].values():
    for v in s.get("volumes") or []:
        if v.get("type") == "bind":
            print(v["source"])')
  seed_installed
}

real_release() {
  g -C "$WORK" add -A
  release 1.1.0
  push_case
}

expect_clean() {
  local left
  left="$(docker ps -a --filter name=jsu-check- --format '{{.Names}}')"
  [[ -z "$left" ]] || fail "throwaway containers are left: $left"
  ! grep -qF -- "$SECRET" "$LOG" 2>/dev/null || fail 'the log holds a secret'
  ! grep -qF -- "$SECRET" "$SCRATCH/out" 2>/dev/null || fail 'the output holds a secret'
}

expect_refused() {
  expect_rc 1
  expect_error "preflight refused v1\.1\.0: .*$1"
  expect_no_log 'passed the preflight'
  expect_clean
}

real_begin 'a good release passes with the real tools'
real_release
run_ur --preflight v1.1.0
expect_rc 0
expect_log 'jelly-stack: v1.1.0 passed the preflight'
expect_no_error
expect_clean
end

# hello-world, which no service uses and nothing here pulled before.
PINNED=hello-world:latest@sha256:8c1bdbe92e92a6c632bd8ece95b3547a40c7607df1e44fd91f649a030a4abdd1
with_pinned() {
  sed -i "0,/^services:\$/s//services:\n  pinned:\n    image: $1/" "$WORK/docker-compose.yml"
}

real_begin 'an image pinned by digest is pulled, and found again afterwards'
with_pinned "$PINNED"
real_release
docker image rm "$PINNED" > /dev/null 2>&1
! docker image inspect "$PINNED" > /dev/null 2>&1 || fail 'the image is here before the preflight'
run_ur --preflight v1.1.0
expect_rc 0
expect_log 'jelly-stack: v1.1.0 passed the preflight'
docker image inspect "$PINNED" > /dev/null 2>&1 || fail 'the pinned image is not here after the preflight'
grep -q '^Status: ' "$STATE/preflight-detail" || fail 'the first run shows no pull in its detail file'
run_ur --preflight v1.1.0
expect_rc 0
! grep -q '^Status: ' "$STATE/preflight-detail" || fail 'the second run pulled the image again'
expect_clean
docker image rm "$PINNED" > /dev/null 2>&1
end

real_begin 'a digest the registry does not have waits'
with_pinned "hello-world:latest@sha256:$(printf '0%.0s' {1..64})"
real_release
run_ur --preflight v1.1.0
expect_rc 75
expect_warn 'preflight of v1\.1\.0 waits: could not pull hello-world:latest@sha256:0'
expect_clean
end

real_begin 'the nightly run calls it ready'
real_release
run_ur
expect_rc 0
expect_log 'Release check complete: jelly-stack v1.0.0 installed, v1.1.0 ready.'
expect_clean
end

real_begin 'nginx refuses a bad directive'
printf 'not_a_directive;\n' >> "$WORK/nginx/nginx.conf"
real_release
run_ur --preflight v1.1.0
expect_refused nginx
end

real_begin 'Squid refuses an unknown ACL'
printf 'http_access allow no_such_acl\n' >> "$WORK/squid/squid.conf"
real_release
run_ur --preflight v1.1.0
expect_refused squid
end

real_begin 'promtool refuses a bad duration'
printf 'global:\n  scrape_interval: nonsense\n' > "$WORK/prometheus/prometheus.yml"
real_release
run_ur --preflight v1.1.0
expect_refused promtool
end

real_begin 'Loki refuses an unknown field'
printf 'not_a_field: 1\n' >> "$WORK/loki/loki-config.yml"
real_release
run_ur --preflight v1.1.0
expect_refused loki
end

real_begin 'blackbox refuses an unknown field'
printf 'not_a_field: 1\n' >> "$WORK/prometheus/blackbox_exporter.yml"
real_release
run_ur --preflight v1.1.0
expect_refused blackbox
end

real_begin 'Promtail refuses an unknown field'
printf 'not_a_field: 1\n' >> "$WORK/promtail/promtail-config.yml"
real_release
run_ur --preflight v1.1.0
expect_refused promtail
end

real_begin 'Compose refuses a broken file'
printf 'not: [valid\n' >> "$WORK/docker-compose.yml"
real_release
run_ur --preflight v1.1.0
expect_refused 'Compose cannot load'
end

real_begin 'the parser finds a mount that exists nowhere'
sed -i '0,/^services:$/s//services:\n  leak:\n    image: busybox:1\n    volumes:\n      - ${DOCKERCONFDIR}\/gone\/data:\/data/' "$WORK/docker-compose.yml"
real_release
run_ur --preflight v1.1.0
expect_refused 'leak mounts gone/data'
end

real_begin 'the mask check finds an unmasked media mount'
sed -i '0,/^services:$/s//services:\n  leak:\n    image: busybox:1\n    volumes:\n      - ${DOCKERSTORAGEDIR}\/media:\/leak/' "$WORK/docker-compose.yml"
real_release
run_ur --preflight v1.1.0
expect_refused 'backup image'
end

echo
if (( FAILURES )); then
  echo "$FAILURES real preflight check(s) failed."
  exit 1
fi
echo 'All real preflight checks passed.'
