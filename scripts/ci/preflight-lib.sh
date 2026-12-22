#!/bin/bash

# -------------------------------------------------------
# Test bed of the preflight and apply harnesses
#
# Sourced by preflight-test.sh and apply-test.sh. On top of update-release-lib.sh it gives the
# first release every file a preflight reads, a stub Docker, df, systemd-analyze, timeout and
# python3 driven by flag files in $F, and the helpers their cases call.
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
  printf 'acl localnet src 192.0.2.0/24\nacl tdarr src tdarr\nacl grafana src grafana\n' > "$WORK/squid/squid.conf"
  printf 'global: {}\n' > "$WORK/prometheus/prometheus.yml"
  printf 'modules: {}\n' > "$WORK/prometheus/blackbox_exporter.yml"
  printf 'server: {}\n' > "$WORK/loki/loki-config.yml"
  printf 'server: {}\n' > "$WORK/promtail/promtail-config.yml"
  for f in cloudflared/config.yml prometheus/targets/blackbox-external.yml \
           prometheus/targets/blackbox-internal-lan.yml squid/blackbox_targets.txt \
           squid/subtitle_domains.txt squid/torrent_domains.txt; do
    printf 'example\n' > "$WORK/$f.example"
  done
  # A stand-in for the firewall script an install runs: it logs the release it came with, keeps
  # the fingerprint it applied, and fails, hangs or leaves its record stale on a flag.
  cat > "$WORK/host/update-firewall.sh" <<EOF
#!/bin/bash
F=$(printf '%q' "$SCRATCH/pf")
EOF
  cat >> "$WORK/host/update-firewall.sh" <<'EOF'
case "${1:-}" in
  --fingerprint) cat "$F/fw-fingerprint" 2>/dev/null; exit 0 ;;
  --applied) cat "$F/fw-applied" 2>/dev/null; exit 0 ;;
esac
tag='firewall v1'
echo "$tag" >> "$F/firewall-runs"
if [[ -e "$F/firewall-hang" ]]; then touch "$F/started"; exec "$(cat "$F/real-sleep")" "$(cat "$F/firewall-hang")"; fi
# hang-firewall-v1 hangs only the release this script came with, as in the rollback's run.
if [[ -e "$F/hang-${tag// /-}" ]]; then touch "$F/started"; exec "$(cat "$F/real-sleep")" "$(cat "$F/hang-${tag// /-}")"; fi
if [[ -e "$F/firewall-fails-always" ]]; then exit 1; fi
if [[ -e "$F/firewall-fails" ]]; then rm -f "$F/firewall-fails"; exit 1; fi
if [[ -e "$F/firewall-stale" ]]; then rm -f "$F/firewall-stale"; exit 0; fi
cp "$F/fw-fingerprint" "$F/fw-applied" 2>/dev/null
exit 0
EOF
  cat > "$WORK/scripts/fetch-community-dashboards.sh" <<EOF
#!/bin/bash
F=$(printf '%q' "$SCRATCH/pf")
echo fetched >> "\$F/dashboards-runs"
[[ ! -e "\$F/dashboards-fail" ]]
EOF
  chmod +x "$WORK/host/job.sh" "$WORK/host/update-firewall.sh" "$WORK/scripts/fetch-community-dashboards.sh"
  g -C "$WORK" add -A
  g -C "$WORK" update-index --chmod=+x host/job.sh host/update-firewall.sh scripts/fetch-community-dashboards.sh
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
# A container an install recreates or restarts. $F/ps holds one line per stack container: name,
# running, health, restart count, mode and the health it returns to. break-NAME holds what goes
# wrong on its next start (stopped, unhealthy or flapping), healed on the start after that;
# with always- in front it never heals.
touch_container() {
  local n="$1" kind='' b="$F/break-$1"
  echo "$n" >> "$F/touched"
  grep -q "^$n " "$F/ps" || echo "$n true none 0 normal none" >> "$F/ps"
  if [[ -e "$b" ]]; then
    kind="$(cat "$b")"
    if [[ "$kind" == always-* ]]; then kind="${kind#always-}"; else mv -f "$b" "$F/broken-$n"; fi
  else
    rm -f "$F/broken-$n"
  fi
  awk -v n="$n" -v k="$kind" '$1 == n {
      if (k == "stopped") { $2 = "false" } else { $2 = "true" }
      $3 = (k == "unhealthy") ? "unhealthy" : $6
      $5 = (k == "flapping") ? "flapping" : "normal"
    } { print }' "$F/ps" > "$F/ps.new" && mv -f "$F/ps.new" "$F/ps"
}
prev2=''
case "$1" in
  version) [[ ! -e "$F/docker-down" ]] || { echo 'Cannot connect to the Docker daemon' >&2; exit 1; } ;;
  info)
    [[ ! -e "$F/docker-down" ]] || { echo 'Cannot connect to the Docker daemon' >&2; exit 1; }
    # Docker away for one question only, as during a restart of the daemon.
    if [[ -e "$F/docker-down-once" ]]; then
      rm -f "$F/docker-down-once"
      echo 'Cannot connect to the Docker daemon' >&2
      exit 1
    fi
    printf '%s\n' "$DOCKER_ROOT"
    ;;
  compose)
    if [[ "$2" == version ]]; then cat "$F/compose-version"; exit 0; fi
    # What the container update asks, in the stack's folder.
    if [[ "$*" == *' config --images' ]]; then
      marker="$(sed -n 's/^# model: //p' "$STACK/docker-compose.yml" | head -n 1)"
      sed -n 's/.*"image": "\([^"]*\)".*/\1/p' "$F/model${marker:+-$marker}.json"
      exit 0
    fi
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
      # A line "# model: NAME" in the folder's Compose file picks the model model-NAME.json.
      marker="$(sed -n 's/^# model: //p' "$dir/docker-compose.yml" 2>/dev/null | head -n 1)"
      if [[ -n "$marker" ]]; then cat "$F/model-$marker.json"; else cat "$F/model.json"; fi
    fi
    if [[ " $* " == *' up '* ]]; then
      # Fails once: the rollback's up after it works.
      if [[ -e "$F/up-fails" ]]; then rm -f "$F/up-fails"; echo 'up failed' >&2; exit 1; fi
      marker="$(sed -n 's/^# model: //p' "$dir/docker-compose.yml" 2>/dev/null | head -n 1)"
      after=''
      for a in "$@"; do
        if [[ -n "$after" ]]; then
          # --pull never: a service whose image the host lacks is not recreated.
          image="$(sed -n "s/^ \"$a\": .*\"image\": \"\([^\"]*\)\".*/\1/p" "$F/model${marker:+-$marker}.json")"
          if [[ -n "$image" ]] && grep -qxF -- "$image" "$F/lacking" 2>/dev/null; then
            echo "No such image: $image" >&2
            exit 1
          fi
          touch_container "$a"
        fi
        if [[ "$prev2" == --pull && "$a" == never ]]; then after=1; fi
        prev2="$a"
      done
    fi
    ;;
  restart)
    [[ ! -e "$F/restart-fails-$2" ]] || { echo 'restart failed' >&2; exit 1; }
    touch_container "$2"
    ;;
  # Both fail once: the rollback after them finds the old state.
  exec)
    if [[ "$2 $3 $4" == 'nginx nginx -t' && -e "$F/nginx-t-fails" ]]; then
      rm -f "$F/nginx-t-fails"
      echo 'nginx: [emerg] test failed' >&2
      exit 1
    fi
    ;;
  # With logs-fails, docker logs prints the log and then fails, as at a timeout.
  logs)
    cat "$F/grafana-log" 2>/dev/null || true
    rm -f "$F/grafana-log"
    if [[ -e "$F/logs-fails" ]]; then rm -f "$F/logs-fails"; exit 1; fi
    ;;
  network) echo 192.0.2.128/26 ;;
  inspect)
    if [[ "$2" == --format ]]; then
      shift 2
      for name in "$@"; do
        awk -v n="$name" '$1 == n { print "/" $1, $2, $3, $4 }' "$F/ps"
        if awk -v n="$name" '$1 == n && $5 == "flapping" { f = 1 } END { exit !f }' "$F/ps"; then
          awk -v n="$name" '$1 == n { $4 = $4 + 1 } { print }' "$F/ps" > "$F/ps.new" && mv -f "$F/ps.new" "$F/ps"
        fi
      done
      exit 0
    fi
    name="$4"
    # Answers at once, as Docker does: a check container its client has not created yet is no
    # such object.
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
  # The host has every image but those $F/lacking lists; a pull that works adds one. $F/pins names
  # the ones it holds by digest, which image ls lists and image rm removes.
  image)
    if [[ "$2" == ls ]]; then
      while IFS= read -r pin; do
        repo="${pin%@*}"
        if [[ "${repo%:*}" == "${!#}" ]]; then echo "<none> ${pin#*@}"; fi
      done < "$F/pins"
      exit 0
    fi
    if [[ "$2" == rm ]]; then
      grep -F -- "@${3#*@}" "$F/pins" >> "$F/lacking" || { echo "No such image: $3" >&2; exit 1; }
      grep -vF -- "@${3#*@}" "$F/pins" > "$F/pins.new" || true
      mv -f "$F/pins.new" "$F/pins"
      exit 0
    fi
    if [[ -e "$F/image-inspect-fail" ]]; then echo 'Error response from daemon: i/o timeout' >&2; exit 1; fi
    if grep -qxF -- "$3" "$F/lacking" 2>/dev/null; then echo "No such image: $3" >&2; exit 1; fi
    ;;
  pull)
    if [[ -e "$F/pull-hang" ]]; then exec "$(cat "$F/real-sleep")" 60; fi
    if [[ -e "$F/pull-slow" ]]; then "$(cat "$F/real-sleep")" 2; fi
    [[ ! -e "$F/pull-fail" ]] || { echo 'pull failed' >&2; exit 1; }
    if [[ "$2" == *@sha256:* ]]; then echo "$2" >> "$F/pins"; fi
    if [[ -e "$F/lacking" ]]; then
      grep -vxF -- "$2" "$F/lacking" > "$F/lacking.new" || true
      mv -f "$F/lacking.new" "$F/lacking"
    fi
    ;;
  ps)
    if [[ " $* " == *' --filter label=com.docker.compose.project=jelly-stack '* ]]; then
      awk '{ print $1 }' "$F/ps"
    else
      cat "$F/containers" 2>/dev/null || true
    fi
    ;;
  rm)
    for a in "$@"; do
      if [[ -f "$F/containers" ]]; then
        grep -vxF -- "$a" "$F/containers" > "$F/containers.new" || true
        mv -f "$F/containers.new" "$F/containers"
      fi
      awk -v n="$a" '$1 != n' "$F/ps" > "$F/ps.new" && mv -f "$F/ps.new" "$F/ps"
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
    # A tool that rejects its config ends at once, so its container never counts as running.
    if [[ -e "$F/fail-$tool" ]]; then
      echo 'config error near planted-secret-value'
      exit 1
    fi
    # Docker takes a moment to create and start a container; the Promtail check, which looks at
    # its container while the client runs, must give it that time.
    if [[ "$tool" == promtail ]]; then "$(cat "$F/real-sleep")" 0.5; fi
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
    # A promtail dry run that works keeps running. Its client, started with --sig-proxy=false,
    # ignores TERM as Docker's does, and ends only when its container is removed.
    if [[ "$tool" == promtail ]]; then
      trap '' TERM
      while grep -qxF -- "$name" "$F/containers" 2>/dev/null; do "$(cat "$F/real-sleep")" 0.1; done
      exit 137
    fi
    grep -vxF -- "$name" "$F/containers" > "$F/containers.new" || true
    mv -f "$F/containers.new" "$F/containers"
    ;;
  *) echo "docker stub: unexpected: $*" >&2; exit 1 ;;
esac
exit 0
EOF
} > "$BIN/docker"
# sleep: returns at once, as in update-release-lib.sh, except for the preflight's wait for its
# Promtail check: on a host those seconds give Docker the time to create and start the check
# container, so here it returns once that container is listed (or after 3 s).
{
  printf '#!/bin/bash\nF=%q\nPROMTAIL_WAIT=%q\n' "$F" "$(sed -n 's/^PF_PROMTAIL_SECONDS=//p' "$SCRIPT")"
  cat <<'EOF'
echo "$*" >> "$JSU_T/sleep.log"
if [[ "${1:-}" == "$PROMTAIL_WAIT" ]]; then
  for _ in $(seq 30); do
    grep -q -- '-promtail$' "$F/containers" 2>/dev/null && exit 0
    "$(cat "$F/real-sleep")" 0.1
  done
fi
exit 0
EOF
} > "$BIN/sleep"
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
  printf '#!/bin/bash\nF=%q\nREAL=%q\nCALLER_PATH=%q\n' "$F" "$REAL_PYTHON" "$CALLER_PATH"
  cat <<'EOF'
if [[ -e "$F/no-python" ]]; then exit 127; fi
PATH="$CALLER_PATH" exec "$REAL" "$@"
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
  echo "$SCRATCH/real-sleep" > "$F/real-sleep"
  echo 2.29.7 > "$F/compose-version"
  printf 'DOCKERCONFDIR=%s\nDOCKERSTORAGEDIR=%s\nGRAFANA_HOST=%s\nTUNNEL_TOKEN=%s\n' \
    "$STACK" "$R/mnt" grafana.example.invalid "$SECRET" > "$STACK/.env"
  printf 'SUBNET_SERVICES=192.0.2.0/26\nSUBNET_LAN=192.0.2.64/26\n' >> "$STACK/.env"
  for f in "${HOST_ONLY[@]}"; do printf 'live\n' > "$STACK/$f"; done
  MODEL_EXTRA=''
  write_model
  # Every container runs; Squid and nginx have a health check and are healthy.
  awk '{ h = ($1 == "squid" || $1 == "nginx") ? "healthy" : "none"; print $1, "true", h, 0, "normal", h }' \
    "$F/images" > "$F/ps"
  printf 'squid=192.0.2.5\n' > "$F/fw-fingerprint"
  cp "$F/fw-fingerprint" "$F/fw-applied"
  seed_installed
}

# A sealed v1.1.0 from what the case changed in $WORK.
pf_release() {
  g -C "$WORK" add -A
  release "${1:-1.1.0}"
  push_case
}

# The host does not have these images.
lacks() { printf '%s\n' "$@" >> "$F/lacking"; }
# How many times IMAGE was pulled, and how many pulls ran in all.
pulls_of() { grep -cxF -- "pull $1" "$F/docker.log"; }
pulls() { grep -c '^pull ' "$F/docker.log"; }

# The checks every preflight run must leave true.
expect_clean() {
  local left
  [[ ! -s "$F/containers" ]] || fail "throwaway containers are left: $(tr '\n' ' ' < "$F/containers")"
  left="$(find "$STATE" -maxdepth 1 \( -name '.preflight*' -o -name '.apply*' \) 2>/dev/null)"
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
# Put a git in front of the real one that fails for each subcommand named: with the status its
# file git-fail-SUB holds, 128 when empty. A file holding "partial" first changes README.md, as a
# checkout that stopped halfway leaves it, and fails only once.
git_fails() {
  local sub
  {
    printf '#!/bin/bash\nF=%q\nREAL=%q\nSTACK=%q\n' "$F" "$(command -v git)" "$STACK"
    cat <<'EOF'
for a in "$@"; do
  if [[ -e "$F/git-fail-$a" ]]; then
    code="$(cat "$F/git-fail-$a")"
    # A checkout that stops halfway does so once; the rollback's checkout after it works, unless
    # the file says partial-always.
    if [[ "$code" == partial* ]]; then
      echo 'half written' >> "$STACK/README.md"
      if [[ "$code" == partial ]]; then rm -f "$F/git-fail-$a"; fi
      code=128
    fi
    echo "fatal: a planted failure of $a" >&2
    exit "${code:-128}"
  fi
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
