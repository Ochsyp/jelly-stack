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

# The nightly run stops at "would install"; apply-test.sh tests the install.
JSU_NIGHTLY_APPLY=0
# shellcheck source=scripts/ci/preflight-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/preflight-lib.sh"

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

pf_begin 'passes: no release recorded, and old untracked copies on the host'
pf_release
rm -f "$STATE/jelly-stack.state" "$STATE/seen-tags"
printf 'other tracked content\n' >> "$STACK/README.md"
printf 'an old copy\n' > "$STACK/old-untracked.conf"
g -C "$STACK" checkout -q --detach "$V100"
run_ur --preflight v1.1.0
expect_passed
! grep -qx current "$F/compose-dirs" || fail 'the preflight checked the installed Compose files'
end

pf_begin 'refused: no release recorded, and one host-only file missing'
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
lacks nginx:alpine
touch "$F/changed-nginx"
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
! grep '^run ' "$F/docker.log" | grep -E 'docker\.sock|/host-logs|source=[^,]*/squid/log' > /dev/null || fail 'a container got a live data mount'
end

pf_begin 'passes: a config file comes from the candidate, not the live tree'
printf 'server: {changed: 1}\n' > "$WORK/loki/loki-config.yml"
pf_release
run_ur --preflight v1.1.0
expect_passed
grep -E '^run .*-verify-config' "$F/docker.log" | grep -F "source=$STATE/" > /dev/null || fail 'Loki was not given the scratch copy'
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
lacks nginx:alpine
touch "$F/changed-nginx" "$F/pull-fail"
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

# A Docker client started with --sig-proxy=false ignores TERM, so the check must not rely on a
# signal to end it: the dry run passes, and its container is removed.
pf_begin 'a Promtail dry run whose client ignores TERM passes, and its container goes'
pf_release
run_ur --preflight v1.1.0
expect_passed
grep -qE '^rm -f jsu-check-[0-9]+-promtail$' "$F/docker.log" || fail 'the Promtail check container was not removed'
end

pf_begin 'waits: a Promtail that never started is no pass'
pf_release
touch "$F/promtail-never-starts"
run_ur --preflight v1.1.0
expect_waits 'promtail check did not keep running for 15 seconds'
end

pf_begin 'passes: the release has no service promtail, so nothing of it is checked'
"$REAL_PYTHON" -c 'import json, sys
m = json.load(open(sys.argv[1])); del m["services"]["promtail"]; json.dump(m, open(sys.argv[1], "w"))' "$F/model.json"
g -C "$WORK" rm -rq promtail
pf_release
run_ur --preflight v1.1.0
expect_passed
expect_log 'v1.1.0 has no service promtail; its config check is left out'
! docker_log_has 'promtail' || fail 'Docker was asked about Promtail'
[[ "$(grep -c '^run ' "$F/docker.log")" == 5 ]] || fail 'the other five config checks did not run'
end

pf_begin 'every Compose call on the model enables every profile'
pf_release
run_ur --preflight v1.1.0
expect_passed
[[ "$(grep -c "^compose .*config --format json" "$F/docker.log")" == 2 ]] || fail 'Compose did not build the model twice'
! grep "^compose .*config" "$F/docker.log" | grep -vF -- '--profile * config' > /dev/null || fail 'a Compose call left a profile out'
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
lacks nginx:alpine ubuntu/squid:latest
touch "$F/changed-nginx" "$F/changed-squid" "$F/pull-hang" "$F/short-timeout"
run_ur --preflight v1.1.0
expect_waits 'could not pull nginx:alpine'
expect_warn 'could not pull ubuntu/squid:latest'
[[ "$(grep -c '^pull ' "$F/docker.log")" == 1 ]] || fail "$(grep -c '^pull ' "$F/docker.log") pulls ran after the time was used up"
end

pf_begin 'the pull limit is one budget for the whole run'
pf_release
lacks nginx:alpine ubuntu/squid:latest
touch "$F/changed-nginx" "$F/changed-squid" "$F/pull-slow"
run_ur --preflight v1.1.0
expect_passed
mapfile -t limits < "$F/pull-limits"
[[ "${#limits[@]}" == 2 ]] || fail "${#limits[@]} pulls ran, not 2"
(( ${limits[1]:-900} < ${limits[0]:-0} )) || fail "the second pull got ${limits[1]:-none} seconds after the first got ${limits[0]:-none}"
end

# =======================================================
#              IMAGES NO CONFIG CHECK RUNS IN
# =======================================================
# The install recreates with --pull never, so the preflight pulls what the host lacks.

PINNED="example.invalid/new:1@sha256:$(printf '0%.0s' {1..64})"

# The next release adds service newsvc, with image $1 and the JSON fields $2.
with_newsvc() {
  MODEL_EXTRA=", \"newsvc\": {\"container_name\": \"newsvc\", \"image\": \"$1\"${2:-}}"
  write_model
  touch "$F/absent-newsvc"
}

pf_begin 'passes: an image the host lacks is pulled, and only it'
with_newsvc "$PINNED"
pf_release
lacks "$PINNED"
run_ur --preflight v1.1.0
expect_passed
[[ "$(pulls_of "$PINNED")" == 1 && "$(pulls)" == 1 ]] || fail "the pulls were: $(grep '^pull ' "$F/docker.log" | tr '\n' ' ')"
end

pf_begin 'passes: an image two services share is pulled once'
MODEL_EXTRA=", \"new1\": {\"image\": \"$PINNED\"}, \"new2\": {\"image\": \"$PINNED\"}"
write_model
pf_release
lacks "$PINNED"
run_ur --preflight v1.1.0
expect_passed
[[ "$(pulls)" == 1 ]] || fail "$(pulls) pulls ran, not 1"
end

pf_begin 'passes: an image built on the host is never looked for in a registry'
with_newsvc jelly-stack/new:latest ', "build": {"context": "/new"}'
MODEL_EXTRA+=', "newworker": {"image": "jelly-stack/new:latest"}'
write_model
pf_release
lacks jelly-stack/new:latest
run_ur --preflight v1.1.0
expect_passed
[[ "$(pulls)" == 0 ]] || fail 'an image built on the host was pulled'
end

pf_begin 'refused: a release that a config check rejects pulls nothing more'
with_newsvc "$PINNED"
pf_release
lacks "$PINNED"
touch "$F/fail-loki"
run_ur --preflight v1.1.0
expect_refused loki
[[ "$(pulls)" == 0 ]] || fail 'a refused release pulled an image'
end

pf_begin 'refused: an image name that Docker would read as an option'
with_newsvc --all-tags
pf_release
lacks --all-tags
run_ur --preflight v1.1.0
expect_refused 'service newsvc has no usable image name'
[[ "$(pulls)" == 0 ]] || fail 'the name reached docker pull'
end

pf_begin 'waits: an image the host lacks cannot be pulled, and the next run pulls it'
with_newsvc "$PINNED"
pf_release
lacks "$PINNED"
touch "$F/pull-fail"
run_ur --preflight v1.1.0
expect_waits 'could not pull example.invalid/new:1'
rm -f "$F/pull-fail"
: > "$LOG"
run_ur --preflight v1.1.0
expect_passed
end

pf_begin 'waits: Docker cannot say whether it has an image, and nothing is pulled'
pf_release
touch "$F/image-inspect-fail"
run_ur --preflight v1.1.0
expect_waits 'Docker cannot say whether image nginx:alpine is here'
[[ "$(pulls)" == 0 ]] || fail 'an image the host may have was pulled again'
end

pf_begin 'waits: once a pull used up the time, the other missing images are not tried'
with_newsvc "$PINNED"
pf_release
lacks "$PINNED" ghcr.io/haveagitgat/tdarr:latest grafana/grafana:latest
touch "$F/pull-hang" "$F/short-timeout"
run_ur --preflight v1.1.0
expect_waits 'could not pull'
[[ "$(pulls)" == 1 ]] || fail "$(pulls) pulls ran after the time was used up, not 1"
[[ "$(grep -c 'could not pull' "$LOG")" == 1 ]] || fail "$(grep -c 'could not pull' "$LOG") warnings, not 1"
end

pf_begin 'the pull limit covers the config checks and the other images together'
with_newsvc "$PINNED"
pf_release
lacks nginx:alpine "$PINNED"
touch "$F/changed-nginx" "$F/pull-slow"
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

for sub in diff check-ignore; do
  pf_begin "waits: git's $sub in checks 13 and 14 runs out of time"
  g -C "$WORK" rm -q README.md
  pf_release
  git_fails "$sub"
  echo 124 > "$F/git-fail-$sub"
  run_ur --preflight v1.1.0
  expect_waits 'git did not answer in time'
  end
done

pf_begin 'waits: Docker cannot say which image a container runs'
pf_release
touch "$F/inspect-fail-nginx"
run_ur --preflight v1.1.0
expect_waits 'Docker cannot say which image container nginx runs'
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
lacks ubuntu/squid:latest
touch "$F/stopped-grafana" "$F/changed-squid"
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
