#!/bin/bash

# -------------------------------------------------------
# Preflight harness
#
# Runs the preflight of host/update-release.sh against a throwaway release repository and a
# stub Docker. It proves the logic: the order of the checks, every refusal, the waits, what stays
# out of the log, and the clean-up. A stub accepts any command, so scripts/ci/preflight-real.sh
# proves the same commands against the real tools in CI. Needs no root, no network and no Docker.
# Exits 1 on a failed check.
#
#   bash scripts/ci/preflight-test.sh
# -------------------------------------------------------

JSU_EXTRA_TOOLS='python3 env df mktemp cp wc basename dirname tail head'

# The first release as a real one: every file a preflight reads, and a mask checker that looks
# at the scratch root's media disk.
fixture_extra() {
  local f
  mkdir -p "$WORK"/host/cron.d "$WORK"/scripts/ci "$WORK"/nginx/conf.d "$WORK"/squid \
    "$WORK"/prometheus/targets "$WORK"/loki "$WORK"/promtail "$WORK"/cloudflared
  printf 'DOCKERCONFDIR=/srv/jelly-stack\nDOCKERSTORAGEDIR=/mnt\nGRAFANA_HOST=grafana.example.invalid\nTUNNEL_TOKEN=\n' \
    > "$WORK/.env.example"
  cat > "$WORK/.gitignore" <<'EOF'
.env
/cloudflared/config.yml
/prometheus/targets/*.yml
/squid/blackbox_targets.txt
/squid/subtitle_domains.txt
/squid/torrent_domains.txt
/nginx/certs/
*.log
EOF
  printf '.gitignore export-ignore\n' > "$WORK/.gitattributes"
  printf 'services: {}\n' > "$WORK/docker-compose.yml"
  printf '# What a release needs on the host.\n${DOCKERSTORAGEDIR}/media/.image-backup\n' > "$WORK/host/required-paths"
  printf '0 3 * * * root /srv/jelly-stack/host/job.sh\n' > "$WORK/host/cron.d/jelly-stack"
  printf '#!/bin/bash\necho job\n' > "$WORK/host/job.sh"
  printf '[Service]\nType=oneshot\nExecStart=/srv/jelly-stack/host/job.sh\n' > "$WORK/host/demo.service"
  sed "s|^FOLDER = .*|FOLDER = \"$R/mnt/media/.image-backup\"|" "$ROOT/scripts/ci/check-image-mask.py" \
    > "$WORK/scripts/ci/check-image-mask.py"
  printf 'stream {\n  upstream t {\n    server tdarr:8266;\n  }\n}\n' > "$WORK/nginx/nginx.conf"
  printf '# a vhost\n' > "$WORK/nginx/conf.d/a.conf"
  printf 'acl localnet src 172.20.0.0/16\nacl tdarr src tdarr\nacl grafana src grafana\n' > "$WORK/squid/squid.conf"
  printf 'global: {}\n' > "$WORK/prometheus/prometheus.yml"
  printf 'modules: {}\n' > "$WORK/prometheus/blackbox_exporter.yml"
  printf 'server: {}\n' > "$WORK/loki/loki-config.yml"
  printf 'server: {}\n' > "$WORK/promtail/promtail-config.yml"
  for f in cloudflared/config.yml prometheus/targets/blackbox-external.yml \
           prometheus/targets/blackbox-internal-lan.yml squid/blackbox_targets.txt \
           squid/subtitle_domains.txt squid/torrent_domains.txt; do
    printf 'example\n' > "$WORK/$f.example"
  done
  chmod +x "$WORK/host/job.sh"
  g -C "$WORK" add -A
  g -C "$WORK" update-index --chmod=+x host/job.sh
}

# shellcheck source=scripts/ci/update-release-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/update-release-lib.sh"

F="$SCRATCH/pf"
SECRET=planted-secret-value
MODEL_SECRET=planted-model-secret
HOST_ONLY=(cloudflared/config.yml prometheus/targets/blackbox-external.yml
           prometheus/targets/blackbox-internal-lan.yml squid/blackbox_targets.txt
           squid/subtitle_domains.txt squid/torrent_domains.txt)

# =======================================================
#                        STUBS
# =======================================================

REAL_TIMEOUT="$(command -v timeout)"
REAL_PYTHON="$(command -v python3)"

# docker. Its behaviour comes from flag files in $F. The preflight starts it with an empty
# environment, so its own paths are written into the stub.
{
  printf '#!/bin/bash\nF=%q\nSTACK=%q\nDOCKER_ROOT=%q\n' "$F" "$STACK" "$SCRATCH/docker-root"
  cat <<'EOF'
printf '%s\n' "$*" >> "$F/docker.log"
case "$1" in
  version) [[ ! -e "$F/docker-down" ]] || { echo 'Cannot connect to the Docker daemon' >&2; exit 1; } ;;
  info)
    [[ ! -e "$F/docker-down" ]] || { echo 'Cannot connect to the Docker daemon' >&2; exit 1; }
    printf '%s\n' "$DOCKER_ROOT"
    ;;
  compose)
    if [[ "$2" == version ]]; then cat "$F/compose-version"; exit 0; fi
    dir=''; prev=''
    for a in "$@"; do
      if [[ "$prev" == --project-directory ]]; then dir="$a"; fi
      prev="$a"
    done
    env > "$F/compose-env"
    if [[ -e "$dir/.gitignore" ]]; then touch "$F/saw-gitignore"; fi
    which=new
    if [[ "$dir" == "$STACK" ]]; then which=current; fi
    echo "$which" >> "$F/compose-dirs"
    if [[ -e "$F/compose-fail-$which" ]]; then
      echo 'invalid interpolation near planted-secret-value' >&2
      exit 1
    fi
    if [[ "$*" == *'--format json'* ]]; then
      n=$(( $(cat "$F/json-calls" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$F/json-calls"
      if [[ -e "$F/compose-hang-json-$n" ]]; then printf '{"services":'; exit 124; fi
      cat "$F/model.json"
    fi
    ;;
  inspect)
    name="$4"
    if [[ "$name" == jsu-check-* ]]; then
      if grep -qxF -- "$name" "$F/containers" 2>/dev/null; then echo true; exit 0; fi
      echo "No such object: $name" >&2
      exit 1
    fi
    if [[ -e "$F/inspect-fail-$name" ]]; then echo 'Error response from daemon: i/o timeout' >&2; exit 1; fi
    if [[ -e "$F/absent-$name" ]]; then echo "Error: No such object: $name" >&2; exit 1; fi
    case "$3" in
      '{{.State.Running}}')
        if [[ -e "$F/stopped-$name" ]]; then echo false; else echo true; fi ;;
      '{{.Config.Image}}')
        if [[ -e "$F/changed-$name" ]]; then echo old/image:1; else awk -v n="$name" '$1 == n { print $2 }' "$F/images"; fi ;;
      '{{.Image}}') echo "sha256:running-$name" ;;
    esac
    ;;
  image) [[ ! -e "$F/no-image" ]] || exit 1 ;;
  pull)
    if [[ -e "$F/pull-hang" ]]; then exec "$(cat "$F/real-sleep")" 60; fi
    if [[ -e "$F/pull-slow" ]]; then "$(cat "$F/real-sleep")" 2; fi
    [[ ! -e "$F/pull-fail" ]] || { echo 'pull failed' >&2; exit 1; }
    ;;
  ps) cat "$F/containers" 2>/dev/null || true ;;
  rm)
    for a in "$@"; do
      if [[ -f "$F/containers" ]]; then
        grep -vxF -- "$a" "$F/containers" > "$F/containers.new" || true
        mv -f "$F/containers.new" "$F/containers"
      fi
    done
    ;;
  run)
    name=''; prev=''; tool=''
    for a in "$@"; do
      if [[ "$prev" == --name ]]; then name="$a"; fi
      if [[ "$prev" == --entrypoint ]]; then tool="$a"; fi
      case "$a" in
        -verify-config) tool=loki ;;
        --config.check) tool=blackbox ;;
        -dry-run) tool=promtail ;;
      esac
      prev="$a"
    done
    if [[ "$tool" == promtool ]]; then
      for a in "$@"; do
        case "$a" in
          type=bind,source=*,target=/etc/prometheus/prometheus.yml,readonly)
            a="${a#type=bind,source=}"
            cat "${a%%,target=*}" > "$F/promtool-config" ;;
        esac
      done
    fi
    if [[ "$tool" == promtail && -e "$F/promtail-never-starts" ]]; then exit 124; fi
    # A container that TERM ended, as a restart of Docker ends every container.
    if [[ -e "$F/term-$tool" ]]; then exit 143; fi
    printf '%s\n' "$name" >> "$F/containers"
    # A client that forwards TERM to a PID 1 that ignores it: only KILL ends it.
    if [[ -e "$F/deaf-$tool" ]]; then
      touch "$F/started"
      trap '' TERM
      exec "$(cat "$F/real-sleep")" 25
    fi
    if [[ -e "$F/hang-$tool" ]]; then
      touch "$F/started"
      exec "$(cat "$F/real-sleep")" 60
    fi
    if [[ -e "$F/fail-$tool" ]]; then
      echo 'config error near planted-secret-value'
      exit 1
    fi
    # A promtail dry run that works keeps running until the timeout ends it.
    if [[ "$tool" == promtail ]]; then exit 124; fi
    grep -vxF -- "$name" "$F/containers" > "$F/containers.new" || true
    mv -f "$F/containers.new" "$F/containers"
    ;;
  *) echo "docker stub: unexpected: $*" >&2; exit 1 ;;
esac
exit 0
EOF
} > "$BIN/docker"
# df: free kilobytes from a flag file, by the disk asked for.
{
  printf '#!/bin/bash\nF=%q\n' "$F"
  cat <<'EOF'
kb=99999999
if [[ "${!#}" == *docker-root* ]]; then
  if [[ -f "$F/df-docker" ]]; then kb="$(cat "$F/df-docker")"; fi
elif [[ -f "$F/df-stack" ]]; then
  kb="$(cat "$F/df-stack")"
fi
echo 'Filesystem 1024-blocks Used Available Capacity Mounted'
echo "/dev/stub 100000000 1 $kb 1% /"
EOF
} > "$BIN/df"
# systemd-analyze: keeps the unit it was given, fails on a flag.
{
  printf '#!/bin/bash\nF=%q\n' "$F"
  cat <<'EOF'
cat "${!#}" >> "$F/verified-units"
if [[ -e "$F/fail-systemd" ]]; then echo 'unit error'; exit 1; fi
exit 0
EOF
} > "$BIN/systemd-analyze"
# timeout: the real one, ended sooner for Docker calls in the cases about a hung tool.
{
  printf '#!/bin/bash\nF=%q\nREAL=%q\n' "$F" "$REAL_TIMEOUT"
  cat <<'EOF'
if [[ " $* " == *' docker pull '* ]]; then
  if [[ "$1" == -k ]]; then echo "$3" >> "$F/pull-limits"; else echo "$1" >> "$F/pull-limits"; fi
fi
if [[ -e "$F/short-timeout" && ( " $* " == *' docker run '* || " $* " == *' docker pull '* ) ]]; then
  if [[ "$1" == -k ]]; then shift 3; set -- -k 1 2 "$@"; else shift; set -- 2 "$@"; fi
fi
exec "$REAL" "$@"
EOF
} > "$BIN/timeout"
# python3: the real one unless a case says this host has none.
{
  printf '#!/bin/bash\nF=%q\nREAL=%q\n' "$F" "$REAL_PYTHON"
  cat <<'EOF'
if [[ -e "$F/no-python" ]]; then exit 127; fi
exec "$REAL" "$@"
EOF
} > "$BIN/python3"
chmod +x "$BIN/docker" "$BIN/df" "$BIN/systemd-analyze" "$BIN/timeout" "$BIN/python3"

# =======================================================
#                       FIXTURE
# =======================================================

# Compose's model for this case's root. MODEL_EXTRA adds a service; the secret proves the model
# never reaches a file or the log.
write_model() {
  local c="$STACK"
  cat > "$F/model.json" <<EOF
{"name": "jelly-stack", "services": {
 "nginx": {"container_name": "nginx", "image": "nginx:alpine", "environment": {"T": "$MODEL_SECRET"}, "volumes": [
  {"type": "bind", "source": "$c/nginx/nginx.conf", "target": "/etc/nginx/nginx.conf", "read_only": true},
  {"type": "bind", "source": "$c/nginx/conf.d", "target": "/etc/nginx/conf.d", "read_only": true},
  {"type": "bind", "source": "$c/nginx/certs", "target": "/etc/nginx/certs", "read_only": true}]},
 "squid": {"container_name": "squid", "image": "ubuntu/squid:latest", "volumes": [
  {"type": "bind", "source": "$c/squid/squid.conf", "target": "/etc/squid/squid.conf", "read_only": true},
  {"type": "bind", "source": "$c/squid/blackbox_targets.txt", "target": "/etc/squid/blackbox_targets.txt", "read_only": true},
  {"type": "bind", "source": "$c/squid/subtitle_domains.txt", "target": "/etc/squid/subtitle_domains.txt", "read_only": true},
  {"type": "bind", "source": "$c/squid/torrent_domains.txt", "target": "/etc/squid/torrent_domains.txt", "read_only": true},
  {"type": "bind", "source": "$c/squid/log", "target": "/var/log/squid"}]},
 "prometheus": {"container_name": "prometheus", "image": "prom/prometheus:latest", "volumes": [
  {"type": "bind", "source": "$c/prometheus/prometheus.yml", "target": "/etc/prometheus/prometheus.yml", "read_only": true},
  {"type": "bind", "source": "$c/prometheus/targets/blackbox-external.yml", "target": "/etc/prometheus/targets/blackbox-external.yml", "read_only": true},
  {"type": "bind", "source": "$c/prometheus/targets/blackbox-internal-lan.yml", "target": "/etc/prometheus/targets/blackbox-internal-lan.yml", "read_only": true}]},
 "loki": {"container_name": "loki", "image": "grafana/loki:latest", "volumes": [
  {"type": "bind", "source": "$c/loki/loki-config.yml", "target": "/etc/loki/loki-config.yml", "read_only": true}]},
 "promtail": {"container_name": "promtail", "image": "grafana/promtail:latest", "volumes": [
  {"type": "bind", "source": "$c/promtail/promtail-config.yml", "target": "/etc/promtail/promtail-config.yml", "read_only": true},
  {"type": "bind", "source": "$R/var/log", "target": "/host-logs", "read_only": true}]},
 "blackbox-exporter": {"container_name": "blackbox-exporter", "image": "prom/blackbox-exporter:latest", "volumes": [
  {"type": "bind", "source": "$c/prometheus/blackbox_exporter.yml", "target": "/etc/blackbox-exporter/config.yml", "read_only": true}]},
 "tdarr": {"container_name": "tdarr", "image": "ghcr.io/haveagitgat/tdarr:latest", "volumes": [
  {"type": "bind", "source": "$R/mnt/media", "target": "/media"},
  {"type": "tmpfs", "target": "/media/.image-backup", "read_only": true}]},
 "grafana": {"container_name": "grafana", "image": "grafana/grafana:latest"}${MODEL_EXTRA:-}
}}
EOF
  awk -F'"' '/"container_name"/ { for (i = 1; i <= NF; i++) { if ($i == "container_name") c = $(i + 2); if ($i == "image") print c, $(i + 2) } }' \
    "$F/model.json" > "$F/images"
}

# A case on a healthy host: the live .env, the host-only files, the required folder and an
# installed v1.0.0.
pf_begin() {
  local f
  begin "$1"
  rm -f -- "$BIN/git"
  g -C "$WORK" clean -fdxq
  rm -rf -- "$F" "$SCRATCH/docker-root"
  mkdir -p "$F" "$SCRATCH/docker-root" "$R/mnt/media/.image-backup" "$STACK/nginx/certs" "$STACK/squid/log"
  command -v sleep > "$F/real-sleep"
  echo 2.29.7 > "$F/compose-version"
  printf 'DOCKERCONFDIR=%s\nDOCKERSTORAGEDIR=%s\nGRAFANA_HOST=%s\nTUNNEL_TOKEN=%s\n' \
    "$STACK" "$R/mnt" grafana.example.invalid "$SECRET" > "$STACK/.env"
  for f in "${HOST_ONLY[@]}"; do printf 'live\n' > "$STACK/$f"; done
  MODEL_EXTRA=''
  write_model
  seed_installed
}

# A sealed v1.1.0 from what the case changed in $WORK.
pf_release() {
  g -C "$WORK" add -A
  release "${1:-1.1.0}"
  push_case
}

# The checks every preflight run must leave true.
expect_clean() {
  local left
  [[ ! -s "$F/containers" ]] || fail "throwaway containers are left: $(tr '\n' ' ' < "$F/containers")"
  left="$(find "$STATE" -maxdepth 1 -name '.preflight*' 2>/dev/null)"
  [[ -z "$left" ]] || fail "a scratch folder is left: $left"
}
expect_no_secret() {
  local s
  for s in "$SECRET" "$MODEL_SECRET"; do
    ! grep -qF -- "$s" "$LOG" 2>/dev/null || fail "the log holds a secret: $s"
    ! grep -qF -- "$s" "$SCRATCH/out" 2>/dev/null || fail "the output holds a secret: $s"
  done
  ! grep -rqF -- "$MODEL_SECRET" "$STATE" 2>/dev/null || fail 'the Compose model reached a file'
}
result() { cut -d' ' -f1,2 "$STATE/preflight-result" 2>/dev/null; }
expect_passed() {
  expect_rc 0
  expect_log 'jelly-stack: v1.1.0 passed the preflight'
  expect_no_error
  [[ "$(result)" == 'v1.1.0 passed' ]] || fail "the result file says '$(result)'"
  expect_clean
  expect_no_secret
}
# Refused: a named reason, an [ERROR], nothing on the failed list.
expect_refused() {
  expect_rc 1
  expect_error "preflight refused v1\.1\.0: .*$1"
  expect_no_log 'passed the preflight'
  expect_no_install
  expect_incomplete
  [[ ! -e "$STATE/failed" ]] || fail 'a refused release went on the failed list'
  [[ "$(result)" == 'v1.1.0 refused' ]] || fail "the result file says '$(result)'"
  expect_clean
  expect_no_secret
}
# Waiting: a [WARN], no [ERROR], no completion line, nothing on the failed list.
expect_waits() {
  expect_rc 75
  expect_warn "preflight of v1\.1\.0 waits: .*$1"
  expect_no_error
  expect_no_log 'passed the preflight'
  expect_no_install
  expect_incomplete
  [[ ! -e "$STATE/failed" ]] || fail 'a waiting release went on the failed list'
  [[ "$(result)" == 'v1.1.0 waits' ]] || fail "the result file says '$(result)'"
  expect_clean
  expect_no_secret
}
# Put a git in front of the real one that fails with status 128 for each subcommand named.
git_fails() {
  local sub
  {
    printf '#!/bin/bash\nF=%q\nREAL=%q\n' "$F" "$(command -v git)"
    cat <<'EOF'
for a in "$@"; do
  if [[ -e "$F/git-fail-$a" ]]; then echo "fatal: a planted failure of $a" >&2; exit 128; fi
done
exec "$REAL" "$@"
EOF
  } > "$BIN/git"
  chmod +x "$BIN/git"
  for sub in "$@"; do touch "$F/git-fail-$sub"; done
}
# Start a preflight by hand, then send it TERM once a hung check has started.
stop_when_started() {
  local pid
  bash "$COPY" --preflight v1.1.0 > "$SCRATCH/out" 2>&1 &
  pid=$!
  for _ in $(seq 150); do
    [[ -e "$F/started" ]] && break
    sleep 0.2
  done
  [[ -e "$F/started" ]] || fail 'the hung check never started'
  kill -TERM "$pid" 2>/dev/null
  for _ in $(seq 100); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.2
  done
  if kill -0 "$pid" 2>/dev/null; then
    fail 'the run did not stop within 20s of the signal'
    kill -KILL "$pid" 2>/dev/null
  fi
  wait "$pid" 2>/dev/null
}
docker_log_has() { grep -qF -- "$1" "$F/docker.log" 2>/dev/null; }
no_docker_run() { ! grep -q '^run ' "$F/docker.log" 2>/dev/null || fail 'a throwaway container ran'; }

# =======================================================
#                        PASSING
# =======================================================

pf_begin 'passes: a good release, by hand'
pf_release
run_ur --preflight v1.1.0
expect_passed
[[ -e "$F/saw-gitignore" ]] || fail 'the candidate lost .gitignore to its export-ignore attribute'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'the preflight moved HEAD'
[[ "$(state_value version)" == 1.0.0 ]] || fail 'the preflight changed the state'
grep -q "$SCRATCH.*job.sh" "$F/verified-units" || fail 'the unit was not pointed at the candidate'
end

pf_begin 'passes: the nightly run calls it ready'
pf_release
run_ur
expect_passed
expect_would 1.1.0
expect_log 'Release check complete: jelly-stack v1.0.0 installed, v1.1.0 ready.'
end

pf_begin 'passes: --status shows the last result'
pf_release
run_ur --preflight v1.1.0
run_ur --status
expect_rc 0
expect_out 'preflight: v1.1.0 passed'
end

pf_begin 'passes: the bootstrap, with no state and old untracked copies on the host'
pf_release
rm -f "$STATE/jelly-stack.state" "$STATE/seen-tags"
printf 'other tracked content\n' >> "$STACK/README.md"
printf 'an old copy\n' > "$STACK/old-untracked.conf"
g -C "$STACK" checkout -q --detach "$V100"
run_ur --preflight v1.1.0
expect_passed
! grep -qx current "$F/compose-dirs" || fail 'the bootstrap checked the installed Compose files'
end

pf_begin 'refused: the bootstrap without one host-only file'
pf_release
rm -f "$STATE/jelly-stack.state" "$STATE/seen-tags" "$STACK/squid/torrent_domains.txt"
run_ur --preflight v1.1.0
expect_refused 'squid/torrent_domains.txt'
end

pf_begin 'passes: an empty .env value warns only'
pf_release
sed -i 's/^TUNNEL_TOKEN=.*/TUNNEL_TOKEN=/' "$STACK/.env"
run_ur --preflight v1.1.0
expect_passed
expect_warn '.env has an empty value for TUNNEL_TOKEN'
end

pf_begin 'passes: the running image is used, and nothing is pulled'
pf_release
run_ur --preflight v1.1.0
expect_passed
docker_log_has 'sha256:running-nginx' || fail 'the nginx check did not use the running image'
! grep -q '^pull ' "$F/docker.log" || fail 'an unchanged image was pulled'
end

pf_begin 'passes: a service whose image changed gets it pulled'
pf_release
touch "$F/changed-nginx" "$F/no-image"
run_ur --preflight v1.1.0
expect_passed
grep -q '^pull nginx:alpine' "$F/docker.log" || fail 'the changed image was not pulled'
end

pf_begin 'passes: Squid names a service this release adds'
pf_release
MODEL_EXTRA=', "newsvc": {"container_name": "newsvc", "image": "example/new:1"}'
write_model
printf 'acl newsvc src newsvc\n' >> "$WORK/squid/squid.conf"
touch "$F/absent-newsvc"
g -C "$WORK" add -A; release 1.1.1; push_case
run_ur --preflight v1.1.1
expect_rc 0
expect_log 'v1.1.1 passed the preflight'
docker_log_has '--add-host newsvc:127.0.0.1' || fail 'Squid got no address for the new service'
end

pf_begin 'passes: Squid gets its three lists and every container name'
pf_release
run_ur --preflight v1.1.0
expect_passed
for f in blackbox_targets subtitle_domains torrent_domains; do
  docker_log_has "target=/etc/squid/$f.txt,readonly" || fail "Squid did not get $f.txt"
done
docker_log_has '--add-host tdarr:127.0.0.1' || fail 'Squid got no address for tdarr'
docker_log_has '--add-host grafana:127.0.0.1' || fail 'Squid got no address for grafana'
! docker_log_has '--add-host localnet' || fail 'a subnet ACL became a host'
end

pf_begin 'passes: the throwaway containers have no network and no log'
pf_release
run_ur --preflight v1.1.0
expect_passed
n="$(grep -c '^run ' "$F/docker.log")"
[[ "$n" == 6 ]] || fail "$n throwaway containers ran, not 6"
[[ "$(grep -c '^run .*--name jsu-check-.*--network none' "$F/docker.log")" == 6 ]] || fail 'a container ran with a network or another name'
[[ "$(grep -c '^run .*--log-driver none' "$F/docker.log")" == 6 ]] || fail 'a container logged to Docker, which Promtail ships'
[[ "$(grep -c '^run .*--pull never' "$F/docker.log")" == 6 ]] || fail 'a container could pull'
! grep '^run ' "$F/docker.log" | grep -qE 'docker\.sock|/host-logs|source=[^,]*/squid/log' || fail 'a container got a live data mount'
end

pf_begin 'passes: a config file comes from the candidate, not the live tree'
printf 'server: {changed: 1}\n' > "$WORK/loki/loki-config.yml"
pf_release
run_ur --preflight v1.1.0
expect_passed
grep -E '^run .*-verify-config' "$F/docker.log" | grep -qF "source=$STATE/" || fail 'Loki was not given the scratch copy'
end

# =======================================================
#                 THE RELEASE'S OWN FILES
# =======================================================

pf_begin 'refused 1: a symlink in the release'
ln -s README.md "$WORK/link" 2>/dev/null
g -C "$WORK" add -A
blob="$(printf 'README.md' | g -C "$WORK" hash-object -w --stdin)"
g -C "$WORK" update-index --add --cacheinfo "120000,$blob,link"
release 1.1.0; push_case
run_ur --preflight v1.1.0
expect_refused 'link is a symlink'
no_docker_run
end

pf_begin 'refused 1: a submodule in the release'
g -C "$WORK" update-index --add --cacheinfo "160000,$V100,sub"
release 1.1.0; push_case
run_ur --preflight v1.1.0
expect_refused 'sub is a submodule'
end

pf_begin 'refused 2: a script with a syntax error'
printf 'if then\n' > "$WORK/host/job.sh"
pf_release
run_ur --preflight v1.1.0
expect_refused 'host/job.sh fails bash -n'
no_docker_run
end

pf_begin 'refused 3: a cron file with a bad schedule'
printf '99 3 * * * root /bin/true\n' > "$WORK/host/cron.d/jelly-stack"
pf_release
run_ur --preflight v1.1.0
expect_refused 'a schedule cron rejects'
end

pf_begin 'refused 3: a cron job that runs a missing script'
printf '0 3 * * * root /srv/jelly-stack/host/gone.sh\n' > "$WORK/host/cron.d/jelly-stack"
pf_release
run_ur --preflight v1.1.0
expect_refused 'host/gone.sh, which is not tracked'
end

pf_begin 'refused 3: a release without a cron file'
g -C "$WORK" rm -q host/cron.d/jelly-stack
pf_release
run_ur --preflight v1.1.0
expect_refused 'no cron file'
end

pf_begin 'refused 4: systemd-analyze fails'
pf_release
touch "$F/fail-systemd"
run_ur --preflight v1.1.0
expect_refused 'demo.service'
end

# =======================================================
#                 WHAT THE HOST MUST HAVE
# =======================================================

pf_begin 'refused 5: a key the release needs is missing, named without any value'
printf 'NEW_KEY=default-value\n' >> "$WORK/.env.example"
pf_release
run_ur --preflight v1.1.0
expect_refused '.env has no key NEW_KEY'
expect_no_log 'default-value'
end

pf_begin 'refused 5: no .env'
pf_release
rm -f "$STACK/.env"
run_ur --preflight v1.1.0
expect_refused '.env is missing'
end

pf_begin 'refused 5: .env points Compose at another tree'
pf_release
sed -i "s|^DOCKERCONFDIR=.*|DOCKERCONFDIR=$R/elsewhere|" "$STACK/.env"
run_ur --preflight v1.1.0
expect_refused 'DOCKERCONFDIR'
expect_no_log "$R/elsewhere"
end

for host_file in "${HOST_ONLY[@]}"; do
  pf_begin "refused 6: no $host_file"
  pf_release
  rm -f "$STACK/$host_file"
  run_ur --preflight v1.1.0
  expect_refused "$host_file"
  no_docker_run
  end
done

pf_begin 'refused 7: a required path is missing'
pf_release
rm -rf "$R/mnt/media/.image-backup"
run_ur --preflight v1.1.0
expect_refused 'required path .*image-backup'
end

pf_begin 'refused 7: a required-paths line that is no absolute path'
printf 'relative/path\n' >> "$WORK/host/required-paths"
pf_release
run_ur --preflight v1.1.0
expect_refused 'required-paths'
end

pf_begin 'refused 8: too little space on the stack disk'
pf_release
echo 1000 > "$F/df-stack"
run_ur --preflight v1.1.0
expect_refused 'free on the stack'
end

pf_begin "refused 8: too little space on Docker's disk"
pf_release
echo 1000 > "$F/df-docker"
run_ur --preflight v1.1.0
expect_refused "free on Docker"
end

pf_begin 'refused 9: Compose older than 2.8.0'
pf_release
echo 2.7.9 > "$F/compose-version"
run_ur --preflight v1.1.0
expect_refused 'Compose 2.7.9 is older than 2.8.0'
no_docker_run
end

pf_begin 'refused 9: no python3'
pf_release
touch "$F/no-python"
run_ur --preflight v1.1.0
expect_refused 'python3'
end

# =======================================================
#                   THE INSTALLED STATE
# =======================================================

pf_begin 'refused 10: the installed updater differs'
pf_release
printf '# edited by hand\n' >> "$INSTALLED"
run_ur --preflight v1.1.0
expect_refused 'installed updater'
end

pf_begin 'refused 11: HEAD is not the recorded commit'
printf 'more\n' >> "$WORK/README.md"
g -C "$WORK" commit -q -am 'after the release'
other="$(g -C "$WORK" rev-parse HEAD)"
pf_release
g -C "$STACK" fetch -q "$REMOTE" "$other" 2>/dev/null || g -C "$STACK" fetch -q "$REMOTE" main
g -C "$STACK" checkout -q --detach "$other"
cp "$COPY" "$INSTALLED"
run_ur --preflight v1.1.0
expect_refused 'HEAD'
end

pf_begin 'refused 12: a tracked file was changed on the host'
pf_release
printf 'edited\n' >> "$STACK/README.md"
run_ur --preflight v1.1.0
expect_refused 'changed on the host: README.md'
end

pf_begin 'refused 13: the release adds a file the host already has, which stays untouched'
printf 'from the release\n' > "$WORK/new.conf"
pf_release
printf 'kept on the host\n' > "$STACK/new.conf"
run_ur --preflight v1.1.0
expect_refused 'new.conf'
[[ "$(cat "$STACK/new.conf")" == 'kept on the host' ]] || fail 'the file on the host changed'
end

pf_begin 'refused 13: the release adds a file under a path that is a file on the host'
mkdir -p "$WORK/newdir"
printf 'x\n' > "$WORK/newdir/file"
pf_release
printf 'a file\n' > "$STACK/newdir"
run_ur --preflight v1.1.0
expect_refused 'newdir/file'
end

pf_begin 'refused 14: a tracked file would become ignored'
g -C "$WORK" rm -q --cached README.md
printf '/README.md\n' >> "$WORK/.gitignore"
pf_release
run_ur --preflight v1.1.0
expect_refused 'README.md would become ignored'
end

# =======================================================
#                        COMPOSE
# =======================================================

pf_begin 'refused 15: Compose cannot load the release, and its message stays out of the log'
pf_release
touch "$F/compose-fail-new"
run_ur --preflight v1.1.0
expect_refused 'Compose cannot load'
grep -qF -- "$SECRET" "$STATE/preflight-detail" || fail 'the root-only detail file lacks the tool output'
no_docker_run
end

pf_begin 'refused 16: Compose cannot load the installed files'
pf_release
touch "$F/compose-fail-current"
run_ur --preflight v1.1.0
expect_refused 'installed Compose files'
end

pf_begin 'refused 17: a mount that exists neither on the host nor in the release'
pf_release
MODEL_EXTRA=', "x": {"container_name": "x", "image": "example/x:1", "volumes": [{"type": "bind", "source": "'"$STACK"'/gone/data", "target": "/data"}]}'
write_model
run_ur --preflight v1.1.0
expect_refused 'x mounts .*gone/data'
no_docker_run
end

pf_begin 'passes 17: a mount the release itself brings'
mkdir -p "$WORK/newconf"
printf 'x\n' > "$WORK/newconf/a.yml"
pf_release
MODEL_EXTRA=', "x": {"container_name": "x", "image": "example/x:1", "volumes": [{"type": "bind", "source": "'"$STACK"'/newconf/a.yml", "target": "/a.yml"}]}'
write_model
run_ur --preflight v1.1.0
expect_passed
end

pf_begin 'refused 18: a service reaches the backup image unmasked'
pf_release
MODEL_EXTRA=', "x": {"container_name": "x", "image": "example/x:1", "volumes": [{"type": "bind", "source": "'"$R"'/mnt/media", "target": "/m"}]}'
write_model
run_ur --preflight v1.1.0
expect_refused 'backup image'
no_docker_run
end

pf_begin "refused 18: a release cannot weaken the mask check with its own checker"
printf 'import sys\nsys.exit(0)\n' > "$WORK/scripts/ci/check-image-mask.py"
pf_release
MODEL_EXTRA=', "x": {"container_name": "x", "image": "example/x:1", "volumes": [{"type": "bind", "source": "'"$R"'/mnt/media", "target": "/m"}]}'
write_model
run_ur --preflight v1.1.0
expect_refused 'backup image'
end

pf_begin 'refused: a Compose model with no services'
pf_release
printf '{"name": "jelly-stack", "services": {}}\n' > "$F/model.json"
run_ur --preflight v1.1.0
expect_refused 'no services or no mounts'
no_docker_run
end

pf_begin 'refused: a Compose model with no mounts'
pf_release
printf '{"services": {"nginx": {"image": "nginx:alpine"}}}\n' > "$F/model.json"
run_ur --preflight v1.1.0
expect_refused 'no services or no mounts'
end

pf_begin 'refused: a Compose model that is not JSON'
pf_release
printf 'not json\n' > "$F/model.json"
run_ur --preflight v1.1.0
expect_refused 'no services or no mounts'
end

pf_begin 'refused: an image name that could pass for a Docker option'
pf_release
sed -i 's|"image": "nginx:alpine"|"image": "--privileged"|' "$F/model.json"
run_ur --preflight v1.1.0
expect_refused 'image'
! docker_log_has '--privileged' || fail 'the bad image name reached Docker'
end

# =======================================================
#                         CONFIGS
# =======================================================

for tool in nginx squid promtool loki blackbox promtail; do
  pf_begin "refused 19-24: $tool rejects its config"
  pf_release
  touch "$F/fail-$tool"
  run_ur --preflight v1.1.0
  expect_refused "$tool"
  grep -qF -- "$SECRET" "$STATE/preflight-detail" || fail 'the detail file lacks the tool output'
  end
done

pf_begin 'refused: Squid names a container no service provides'
printf 'acl ghost src ghost\n' >> "$WORK/squid/squid.conf"
pf_release
touch "$F/absent-ghost"
run_ur --preflight v1.1.0
expect_refused 'ghost'
end

# =======================================================
#                         WAITING
# =======================================================

pf_begin 'waits: a container Squid names is not running'
pf_release
touch "$F/stopped-grafana"
run_ur --preflight v1.1.0
expect_waits 'container grafana is not running'
end

pf_begin 'waits: tdarr is not running'
pf_release
touch "$F/stopped-tdarr"
run_ur --preflight v1.1.0
expect_waits 'container tdarr is not running'
end

pf_begin 'waits: a changed image cannot be pulled'
pf_release
touch "$F/changed-nginx" "$F/no-image" "$F/pull-fail"
run_ur --preflight v1.1.0
expect_waits 'could not pull nginx:alpine'
end

pf_begin 'waits: Docker does not answer'
pf_release
touch "$F/docker-down"
run_ur --preflight v1.1.0
expect_waits 'Docker does not answer'
end

pf_begin 'waits: a hung tool is stopped and its container removed'
pf_release
touch "$F/hang-nginx" "$F/short-timeout"
run_ur --preflight v1.1.0
expect_waits 'nginx check did not finish'
end

pf_begin 'waits: in the nightly run, with no completion line'
pf_release
touch "$F/stopped-tdarr"
run_ur
expect_waits 'container tdarr is not running'
end

pf_begin 'a refusal outweighs a wait'
printf 'NEW_KEY=x\n' >> "$WORK/.env.example"
pf_release
touch "$F/docker-down"
run_ur --preflight v1.1.0
expect_rc 1
expect_error '.env has no key NEW_KEY'
expect_warn 'Docker does not answer'
[[ "$(result)" == 'v1.1.0 refused' ]] || fail "the result file says '$(result)'"
end

# =======================================================
#                    CLEAN-UP AND RETRIES
# =======================================================

pf_begin 'clean-up: a stop signal ends a hung check and removes its container'
pf_release
touch "$F/hang-squid"
stop_when_started
expect_clean
expect_no_secret
end

pf_begin 'clean-up: containers left by a run that died are removed'
pf_release
printf 'jsu-check-1-nginx\n' > "$F/containers"
mkdir -p "$STATE/.preflight.dead"
run_ur --preflight v1.1.0
expect_passed
end

pf_begin 'a refused release is checked again, and passes once the host is fixed'
pf_release
rm -f "$STACK/squid/torrent_domains.txt"
run_ur
expect_refused 'squid/torrent_domains.txt'
printf 'live\n' > "$STACK/squid/torrent_domains.txt"
: > "$LOG"
run_ur
expect_passed
expect_log 'Release check complete: jelly-stack v1.0.0 installed, v1.1.0 ready.'
end

pf_begin 'a pending major keeps its first night through a refused preflight'
pf_release
release 2.0.0; push_case
rm -f "$STACK/squid/torrent_domains.txt"
run_ur
expect_rc 1
grep -qF 'major jelly-stack v2.0.0' "$STATE/notices" 2>/dev/null || fail 'the notice of the pending major was lost'
end

# =======================================================
#                        ISOLATION
# =======================================================

pf_begin "isolation: the caller's variables never reach Compose"
pf_release
GRAFANA_HOST=from-the-shell COMPOSE_FILE=/evil DOCKER_HOST=tcp://evil.invalid:1 run_ur --preflight v1.1.0
expect_passed
! grep -qE 'from-the-shell|COMPOSE_FILE|DOCKER_HOST' "$F/compose-env" || fail 'a caller variable reached Compose'
end

pf_begin 'isolation: only the newest minor gets a preflight, never a major'
pf_release
release 2.0.0; push_case
run_ur
expect_rc 0
expect_log 'v1.1.0 passed the preflight'
expect_no_log 'preflight of v2.0.0'
expect_no_log 'v2.0.0 passed'
end

pf_begin 'isolation: the hold file means no preflight'
pf_release
run_ur
expect_log 'v1.1.0 passed the preflight'
: > "$LOG"; : > "$F/docker.log"
touch "$ETC/hold"
run_ur
expect_rc 0
expect_no_log 'preflight'
no_docker_run
end

pf_begin 'isolation: a skipped release gets no preflight'
pf_release
run_ur
expect_log 'v1.1.0 passed the preflight'
: > "$LOG"; : > "$F/docker.log"
printf 'jelly-stack v1.1.0\n' > "$ETC/skip"
run_ur
expect_rc 0
expect_no_log 'preflight'
no_docker_run
end

pf_begin 'isolation: a release with no seal cannot be preflighted'
g -C "$WORK" add -A
release_commit 1.1.0
push_case
run_ur --preflight v1.1.0
expect_rc 1
expect_error 'no sealed release v1.1.0'
[[ -e "$STATE/preflight-result" ]] && fail 'an unsealed release got a result'
grep -q '' "$F/docker.log" 2>/dev/null && fail 'an unsealed release reached Docker'
grep -q 'Usage\|--preflight' "$SCRATCH/out" && fail 'the mode is not known'
end

pf_begin 'usage: --preflight needs exactly one version'
run_ur --help
expect_rc 0
expect_out '--preflight vX.Y.Z'
for args in '--preflight' '--preflight 1.1.0' '--preflight main' '--preflight v1.1.0 extra'; do
  # shellcheck disable=SC2086  # Each string is a list of arguments.
  run_ur $args
  expect_rc 64
done
end

# =======================================================
#              HUNG CHECKS AND FALSE PASSES
# =======================================================

pf_begin 'a check whose client ignores TERM is killed, and the run ends'
pf_release
touch "$F/deaf-nginx" "$F/short-timeout"
started=$SECONDS
run_ur --preflight v1.1.0
(( SECONDS - started < 20 )) || fail "the run took $(( SECONDS - started ))s, so it waited for a client that ignored TERM"
expect_waits 'nginx check did not finish'
end

pf_begin 'a stop never goes through the client to a PID 1 that can ignore it'
pf_release
run_ur --preflight v1.1.0
expect_passed
[[ "$(grep -c '^run .*--sig-proxy=false' "$F/docker.log")" == 6 ]] || fail 'a check runs with the signal proxy on'
end

for tool_conf in nginx:nginx/nginx.conf squid:squid/squid.conf; do
  pf_begin "refused: ${tool_conf%%:*}'s main config is on the host but not in the release"
  pf_release
  printf 'a file only the host has\n' > "$STACK/${tool_conf#*:}.host"
  sed -i "s|\"$STACK/${tool_conf#*:}\"|\"$STACK/${tool_conf#*:}.host\"|" "$F/model.json"
  run_ur --preflight v1.1.0
  expect_refused "${tool_conf%%:*} .*not mounted from the release"
  end
done

pf_begin "a config folder only the host has is mounted, so nginx never reads its image's default"
pf_release
mkdir -p "$STACK/nginx/conf.host"
printf '# a vhost\n' > "$STACK/nginx/conf.host/a.conf"
sed -i "s|\"$STACK/nginx/conf.d\"|\"$STACK/nginx/conf.host\"|" "$F/model.json"
run_ur --preflight v1.1.0
expect_passed
docker_log_has "source=$STACK/nginx/conf.host,target=/etc/nginx/conf.d,readonly" || fail 'the host-only config folder was not mounted'
docker_log_has "source=$STACK/nginx/certs,target=/etc/nginx/certs,readonly" || fail 'the certificates were not mounted'
end

pf_begin 'waits: a Promtail that never started is no pass'
pf_release
touch "$F/promtail-never-starts"
run_ur --preflight v1.1.0
expect_waits 'promtail check never started'
end

pf_begin 'every Compose call on the model enables every profile'
pf_release
run_ur --preflight v1.1.0
expect_passed
[[ "$(grep -c "^compose .*config --format json" "$F/docker.log")" == 2 ]] || fail 'Compose did not build the model twice'
! grep "^compose .*config" "$F/docker.log" | grep -qvF -- '--profile * config' || fail 'a Compose call left a profile out'
end

pf_begin 'passes: a file tracked with its own example is no host-only file'
printf 'tracked\n' > "$WORK/squid/new.conf"
printf 'example\n' > "$WORK/squid/new.conf.example"
pf_release
run_ur --preflight v1.1.0
expect_passed
end

pf_begin "the checks read the release's copy of a file tracked with its own example"
printf 'global: {from: the-release}\n' > "$WORK/prometheus/prometheus.yml"
printf 'example\n' > "$WORK/prometheus/prometheus.yml.example"
pf_release
run_ur --preflight v1.1.0
expect_passed
grep -qF 'the-release' "$F/promtool-config" 2>/dev/null || fail "promtool read the host's copy"
end

pf_begin 'waits: Compose hangs while it prints the model'
pf_release
touch "$F/compose-hang-json-1"
run_ur --preflight v1.1.0
expect_waits 'Compose did not answer'
end

pf_begin 'waits: Compose hangs while the mask check reads the model'
pf_release
touch "$F/compose-hang-json-2"
run_ur --preflight v1.1.0
expect_waits 'Compose did not answer'
end

pf_begin 'waits: after a pull that used up the time, no other image is tried'
pf_release
touch "$F/changed-nginx" "$F/changed-squid" "$F/no-image" "$F/pull-hang" "$F/short-timeout"
run_ur --preflight v1.1.0
expect_waits 'could not pull nginx:alpine'
expect_warn 'could not pull ubuntu/squid:latest'
[[ "$(grep -c '^pull ' "$F/docker.log")" == 1 ]] || fail "$(grep -c '^pull ' "$F/docker.log") pulls ran after the time was used up"
end

pf_begin 'the pull limit is one budget for the whole run'
pf_release
touch "$F/changed-nginx" "$F/changed-squid" "$F/no-image" "$F/pull-slow"
run_ur --preflight v1.1.0
expect_passed
mapfile -t limits < "$F/pull-limits"
[[ "${#limits[@]}" == 2 ]] || fail "${#limits[@]} pulls ran, not 2"
(( ${limits[1]:-900} < ${limits[0]:-0} )) || fail "the second pull got ${limits[1]:-none} seconds after the first got ${limits[0]:-none}"
end

# =======================================================
#              FAULTS THAT LOOK LIKE OTHERS
# =======================================================

pf_begin 'waits: Docker cannot say whether a container Squid names runs'
pf_release
touch "$F/inspect-fail-grafana"
run_ur --preflight v1.1.0
expect_waits 'Docker cannot say whether container grafana runs'
end

pf_begin 'waits, not refused: Docker cannot say whether a container no service provides exists'
printf 'acl ghost src ghost\n' >> "$WORK/squid/squid.conf"
pf_release
touch "$F/inspect-fail-ghost"
run_ur --preflight v1.1.0
expect_waits 'Docker cannot say whether container ghost runs'
end

pf_begin 'waits: a check that TERM ended is no rejected config'
pf_release
touch "$F/term-squid"
run_ur --preflight v1.1.0
expect_waits 'the squid check was stopped by a signal'
end

pf_begin 'refused: git cannot list what the release changes'
pf_release
git_fails diff
run_ur --preflight v1.1.0
expect_refused 'the files the release changes cannot be listed'
end

pf_begin 'refused: git cannot tell whether a deleted file would become ignored'
g -C "$WORK" rm -q README.md
pf_release
git_fails check-ignore
run_ur --preflight v1.1.0
expect_refused 'cannot tell whether the files the release deletes would become ignored'
end

pf_begin 'a stopped run leaves no old pass for --status to show'
pf_release
run_ur --preflight v1.1.0
[[ "$(result)" == 'v1.1.0 passed' ]] || fail "the first run's result file says '$(result)'"
touch "$F/hang-squid"
stop_when_started
[[ "$(result)" == 'v1.1.0 unfinished' ]] || fail "after a stopped run the result file says '$(result)'"
run_ur --status
expect_out 'preflight: v1.1.0 unfinished'
end

pf_begin 'no image is pulled for a check that waits for a container'
pf_release
touch "$F/stopped-grafana" "$F/changed-squid" "$F/no-image"
run_ur --preflight v1.1.0
expect_waits 'container grafana is not running'
! grep -q '^pull ubuntu/squid' "$F/docker.log" || fail 'an image was pulled for a check that cannot run'
end

echo
if (( FAILURES )); then
  echo "$FAILURES preflight check(s) failed."
  exit 1
fi
if (( SKIPS )); then
  echo "All preflight checks passed; $SKIPS skipped on this system."
else
  echo 'All preflight checks passed.'
fi
