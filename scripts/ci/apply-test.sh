#!/bin/bash

# -------------------------------------------------------
# Install harness
#
# Runs the install, the health gate and the rollback of host/update-release.sh against a
# throwaway release repository and the stub Docker, systemd, iptables and firewall of
# preflight-lib.sh. It proves the order of the steps, what each failure undoes, and the state
# files; a stub accepts any command, so it proves nothing about the real tools. Needs no root,
# no network and no Docker. Exits 1 on a failed check.
#
#   bash scripts/ci/apply-test.sh
# -------------------------------------------------------

# A failed install runs the health gate twice, each up to 60 rounds against the stub Docker;
# that takes this harness about a minute each on a slow machine.
RUN_UR_LIMIT=300
# shellcheck source=scripts/ci/preflight-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/preflight-lib.sh"

# =======================================================
#                       HELPERS
# =======================================================

# The commit of release V in this case's remote.
commit_of() { g -C "$REMOTE" rev-parse "v$1^{commit}"; }

# Give the release a Compose model in which SERVICE's config differs, so the install recreates it.
change_service() {
  sed "s|\"container_name\": \"$1\", |\"container_name\": \"$1\", \"labels\": {\"changed\": \"1\"}, |" \
    "$F/model.json" > "$F/model-changed-$1.json"
  printf '# model: changed-%s\n' "$1" >> "$WORK/docker-compose.yml"
}

# Give the release a Compose model in which SERVICE has image IMAGE, which the host lacks.
change_image() {
  sed "s|^\( \"$1\": .*\"image\": \"\)[^\"]*|\1$2|" "$F/model.json" > "$F/model-image-$1.json"
  ! cmp -s "$F/model.json" "$F/model-image-$1.json" || fail "the model has no image of $1 to change"
  printf '# model: image-%s\n' "$1" >> "$WORK/docker-compose.yml"
  lacks "$2"
}

# Give the release a Compose model without SERVICE.
drop_service() {
  "$REAL_PYTHON" -c 'import json, sys
m = json.load(open(sys.argv[1])); del m["services"][sys.argv[2]]; json.dump(m, open(sys.argv[3], "w"))' \
    "$F/model.json" "$1" "$F/model-without-$1.json"
  printf '# model: without-%s\n' "$1" >> "$WORK/docker-compose.yml"
}

# The cron and unit files as the host has them from v1.0.0.
install_host_files() {
  cp "$WORK/host/cron.d/jelly-stack" "$R/etc/cron.d/jelly-stack"
  cp "$WORK/host/demo.service" "$R/etc/systemd/system/demo.service"
}

# The checks every install that passed must leave true.
expect_installed() {
  local v="${1:-1.1.0}" was="${2:-1.0.0}"
  expect_rc 0
  expect_log "jelly-stack: v$v installed (was v$was)"
  expect_log "Release check complete: jelly-stack v$v installed."
  expect_no_error
  [[ "$(state_value version)" == "$v" ]] || fail "the state records v$(state_value version)"
  [[ "$(state_value previous_version)" == "$was" ]] || fail "the state's previous version is '$(state_value previous_version)'"
  [[ "$(state_value commit)" == "$(commit_of "$v")" ]] || fail 'the state records another commit'
  [[ "$(g -C "$STACK" rev-parse HEAD)" == "$(commit_of "$v")" ]] || fail "HEAD is not v$v"
  grep -q "jelly-stack installed v$v (was v$was" "$STATE/history" 2>/dev/null || fail 'history lacks the install'
  [[ ! -e "$STATE/transaction" ]] || fail 'the transaction was left behind'
  cmp -s "$INSTALLED" "$STACK/host/update-release.sh" || fail "the installed updater is not v$v's"
  expect_clean
  expect_no_secret
}

# The checks every automatic rollback that passed must leave true. STEP is where it failed.
expect_rolled_back() {
  expect_rc 1
  expect_error "jelly-stack: v1\.1\.0 failed during $1; rolled back to v1\.0\.0"
  expect_no_log 'jelly-stack: v1.1.0 installed'
  expect_incomplete
  [[ "$(state_value version)" == 1.0.0 ]] || fail "the state records v$(state_value version)"
  [[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD is not back at v1.0.0'
  [[ -z "$(g -C "$STACK" status --porcelain --untracked-files=no)" ]] || fail 'tracked files differ from v1.0.0'
  grep -q 'jelly-stack rolled back v1.1.0 to v1.0.0' "$STATE/history" 2>/dev/null || fail 'history lacks the rollback'
  [[ ! -e "$STATE/transaction" ]] || fail 'the transaction was left behind'
  cmp -s "$INSTALLED" "$COPY" || fail 'the installed updater changed'
  expect_clean
  expect_no_secret
}
expect_failed_listed() {
  grep -q "^jelly-stack v1.1.0 .* $1$" "$STATE/failed" 2>/dev/null || fail "the failed list lacks v1.1.0 at $1"
}
# How many times SERVICE was recreated.
ups_of() { grep -c "^compose .* up -d --no-deps --no-build --pull never .*\b$1\b" "$F/docker.log" 2>/dev/null; }

# Start the nightly run and kill it with SIGKILL, as a power cut would, once file MARK exists.
kill_install() {
  local mark="$1" pid
  bash "$COPY" > "$SCRATCH/out" 2>&1 &
  pid=$!
  for _ in $(seq 300); do [[ -e "$mark" ]] && break; sleep 0.2; done
  [[ -e "$mark" ]] || fail "the install never reached ${mark##*/}"
  kill -KILL "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
}

# An install of v1.1.0 that recreates grafana, killed while its firewall script runs.
killed_at_firewall() {
  change_service grafana
  pf_release
  echo 20 > "$F/firewall-hang"
  kill_install "$F/started"
  rm -f "$F/firewall-hang"
  [[ -e "$STATE/transaction" ]] || fail 'the killed install left no transaction'
  : > "$LOG"
}

# =======================================================
#                       INSTALLS
# =======================================================

pf_begin 'installs: a release that changes nothing the stack runs'
printf 'more text\n' >> "$WORK/README.md"
pf_release
run_ur
expect_installed
! grep -qE '^(restart|compose .* up )' "$F/docker.log" || fail 'a container was recreated or restarted'
[[ ! -e "$F/firewall-runs" ]] || fail 'the firewall ran for a release that changes no container'
[[ ! -e "$F/dashboards-runs" ]] || fail 'the dashboards were fetched though their script did not change'
end

pf_begin 'installs: each step is on the disk before the transaction names the next one'
printf 'more text\n' >> "$WORK/README.md"
pf_release
{
  printf '#!/bin/bash\n'
  printf 'printf "%%s|%%s|%%s\\n" "$*" "$(git -C %q rev-parse HEAD)" "$(tail -n 1 %q)" >> %q\n' "$STACK" "$STATE/transaction" "$F/syncs"
} > "$BIN/sync"
chmod +x "$BIN/sync"
run_ur
rm -f "$BIN/sync"
expect_installed
[[ "$(head -n 1 "$F/syncs" 2>/dev/null)" == "-f -- $STATE $STACK|$V100|dir="* ]] \
  || fail "the first sync was: $(head -n 1 "$F/syncs" 2>/dev/null)"
# Twice per line of the transaction: after it is written, and before the next one is.
for x in step=CHECKOUT step=GATE gate=passed updater=installed; do
  [[ "$(grep -c "|$x\$" "$F/syncs" 2>/dev/null)" == 2 ]] || fail "$x was not synced twice"
done
grep -q '|recorded=1$' "$F/syncs" 2>/dev/null || fail 'recorded=1 was not synced'
end

pf_begin 'rollback: a stop during the first sync leaves no unfinished install'
printf 'more text\n' >> "$WORK/README.md"
pf_release
printf '#!/bin/bash\n[[ -e %q ]] || { touch %q; kill -TERM "$PPID"; }\n' "$F/stopped" "$F/stopped" > "$BIN/sync"
chmod +x "$BIN/sync"
run_ur
rm -f "$BIN/sync"
[[ -e "$F/stopped" ]] || fail 'the updater was never stopped'
[[ ! -e "$STATE/transaction" ]] || fail 'the transaction was left behind'
[[ "$(state_value version)" == 1.0.0 && "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'v1.0.0 is not back'
end

pf_begin 'installs: a changed service is recreated, and only it, then Squid and the new firewall'
change_service grafana
sed -i 's/firewall v1/firewall v2/' "$WORK/host/update-firewall.sh"
pf_release
run_ur
expect_installed
grep -q '^compose .* up -d --no-deps --no-build --pull never grafana$' "$F/docker.log" \
  || fail 'grafana was not recreated alone, without a pull or a build'
[[ "$(grep -E '^(restart|compose .* up )' "$F/docker.log" | tail -n 1)" == 'restart squid' ]] \
  || fail 'Squid was not restarted last'
[[ "$(cat "$F/firewall-runs" 2>/dev/null)" == 'firewall v2' ]] || fail "the firewall runs were: $(tr '\n' ' ' < "$F/firewall-runs" 2>/dev/null)"
end

pf_begin 'installs: an image the release changes is pulled before the service is recreated'
change_image grafana example.invalid/grafana:2
pf_release
run_ur
expect_installed
[[ "$(grep -E '^(pull |compose .* up )' "$F/docker.log" | sed 's/^compose .* up .* /up /')" == \
   $'pull example.invalid/grafana:2\nup grafana' ]] || fail 'the image was not pulled once, before the recreate'
end

pf_begin 'waits: an image that cannot be pulled leaves the stack as it is, and the next night installs'
change_image grafana example.invalid/grafana:2
pf_release
touch "$F/pull-fail"
run_ur
expect_waits 'could not pull example.invalid/grafana:2'
[[ "$(state_value version)" == 1.0.0 && "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'the failed pull changed the checkout or the state'
! grep -qE '^(restart|compose .* up )' "$F/docker.log" || fail 'a container was recreated or restarted'
rm -f "$F/pull-fail"
: > "$LOG"
run_ur
expect_installed
end

pf_begin 'installs: a service whose config file changed is restarted, not recreated'
printf 'global: {scrape_interval: 1m}\n' > "$WORK/prometheus/prometheus.yml"
pf_release
run_ur
expect_installed
grep -qx 'restart prometheus' "$F/docker.log" || fail 'prometheus was not restarted'
! grep -q '^compose .* up ' "$F/docker.log" || fail 'a service was recreated'
end

pf_begin 'installs: a changed cron file goes in by rename, and an unchanged unit stays'
install_host_files
printf '# a new comment\n' >> "$WORK/host/cron.d/jelly-stack"
pf_release
run_ur
expect_installed
cmp -s "$R/etc/cron.d/jelly-stack" "$STACK/host/cron.d/jelly-stack" || fail 'the new cron file was not installed'
! grep -q 'daemon-reload' "$SCRATCH/systemctl.log" 2>/dev/null || fail 'systemd was reloaded for an unchanged unit'
[[ -z "$(find "$R/etc" -name '.*.new')" ]] || fail 'a .new file was left behind'
end

pf_begin 'installs: a changed unit gets a daemon-reload and is enabled'
install_host_files
printf 'Description=demo\n' >> "$WORK/host/demo.service"
pf_release
run_ur
expect_installed
cmp -s "$R/etc/systemd/system/demo.service" "$STACK/host/demo.service" || fail 'the new unit was not installed'
grep -qx 'daemon-reload' "$SCRATCH/systemctl.log" 2>/dev/null || fail 'systemd was not reloaded'
grep -qx 'enable demo.service' "$SCRATCH/systemctl.log" 2>/dev/null || fail 'the unit was not enabled'
end

pf_begin "installs: the release's updater replaces the installed one"
printf '# v1.1.0\n' >> "$WORK/host/update-release.sh"
pf_release
run_ur
expect_installed
end

pf_begin 'installs: the dashboards are fetched when their script changed, and a failed fetch only warns'
printf '# pinned anew\n' >> "$WORK/scripts/fetch-community-dashboards.sh"
pf_release
touch "$F/dashboards-fail"
run_ur
expect_installed
[[ -e "$F/dashboards-runs" ]] || fail 'the dashboards were not fetched'
expect_warn 'the dashboard fetch failed'
end

pf_begin 'installs: a service the release drops is left running, with a warning'
drop_service grafana
pf_release
run_ur
expect_installed
expect_warn 'service grafana is not in v1\.1\.0; it is left running'
! grep -q '^rm .*grafana' "$F/docker.log" || fail 'the dropped service was removed'
end

pf_begin 'installs: a container that was unhealthy before does not fail the gate'
sed -i 's/^tdarr true none/tdarr true unhealthy/' "$F/ps"
change_service grafana
pf_release
run_ur
expect_installed
end

# =======================================================
#                 NOTHING CHANGES WHEN
# =======================================================

pf_begin 'not now: a run by hand before 04:55 installs nothing'
pf_release
echo 0100 > "$SCRATCH/clock"
run_ur --check
expect_rc 75
expect_warn 'outside the install window 04:55-06:15'
expect_no_error
[[ "$(state_value version)" == 1.0.0 ]] || fail 'the state changed'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
end

pf_begin 'not tonight: the window closed while the run waited for the lock'
pf_release
printf 'echo 0616 > %q\n' "$SCRATCH/clock" > "$SCRATCH/on-docker-lock"
run_ur
expect_rc 75
expect_warn 'outside the install window 04:55-06:15'
expect_no_error
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
[[ ! -e "$STATE/transaction" ]] || fail 'a transaction was written'
end

pf_begin 'rollback: a changed unit the install enabled is enabled again as the old file says'
install_host_files
change_service grafana
printf 'Description=demo\n' >> "$WORK/host/demo.service"
pf_release
echo stopped > "$F/break-grafana"
run_ur
expect_rolled_back GATE
cmp -s "$R/etc/systemd/system/demo.service" "$STACK/host/demo.service" || fail 'the old unit was not put back'
grep -qx 'reenable demo.service' "$SCRATCH/systemctl.log" 2>/dev/null || fail 'the restored unit was not enabled again'
end

pf_begin 'not tonight: after 06:15 nothing is installed'
pf_release
echo 0616 > "$SCRATCH/clock"
run_ur
expect_rc 75
expect_warn 'outside the install window 04:55-06:15'
expect_no_error
expect_incomplete
[[ "$(state_value version)" == 1.0.0 ]] || fail 'the state changed'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
end

pf_begin 'not tonight: the update lock stays held'
pf_release
touch "$SCRATCH/docker-lock-held"
run_ur
expect_rc 75
expect_warn 'update lock'
expect_no_error
grep -qx -- '-w 600 8' "$SCRATCH/flock.log" || fail 'the update lock was not waited for 600 s'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
end

pf_begin 'not tonight: a pulled image was removed while the run waited for the lock'
change_image grafana example.invalid/grafana:2
pf_release
printf 'echo example.invalid/grafana:2 >> %q\n' "$F/lacking" > "$SCRATCH/on-docker-lock"
run_ur
expect_rc 75
expect_warn 'image example.invalid/grafana:2 is gone, or Docker does not answer; v1\.1\.0 is not installed'
expect_no_error
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
[[ ! -e "$STATE/transaction" ]] || fail 'a transaction was written'
[[ ! -e "$STATE/failed" ]] || fail 'the release went on the failed list'
rm -f "$SCRATCH/on-docker-lock"
: > "$LOG"
run_ur
expect_installed
end

# host/update-containers.sh itself runs while the install waits, and takes the new pin for an old one.
pf_begin 'not tonight: the container update removed a new pin; the next night pulls it again'
old_pin="example.invalid/app:1.0.0@sha256:$(printf 'a%.0s' {1..64})"
new_pin="example.invalid/app:1.1.0@sha256:$(printf 'b%.0s' {1..64})"
sed -i "s|^\( \"grafana\": .*\"image\": \"\)[^\"]*|\1$old_pin|" "$F/model.json"
echo "$old_pin" > "$F/pins"
change_image grafana "$new_pin"
pf_release
sed -e "s|\"/var/log/|\"$R/var/log/|; s|^cd /srv/jelly-stack\$|cd \"$STACK\"|; s|\"/var/lib/jelly-stack/|\"$STATE/|" \
  -e "s|^PATH=/usr/local/sbin:|PATH=$BIN:/usr/local/sbin:|" "$ROOT/host/update-containers.sh" > "$SCRATCH/update-containers.sh"
printf 'bash %q > /dev/null\n' "$SCRATCH/update-containers.sh" > "$SCRATCH/on-docker-lock"
run_ur
expect_rc 75
expect_warn "image ${new_pin%%bbb*}b+\.\.\. is gone, or Docker does not answer; v1\.1\.0 is not installed"
expect_no_error
grep -q 'Jelly Stack update complete' "$R/var/log/update-containers.log" 2>/dev/null || fail 'the container update did not run to its end'
[[ "$(cat "$F/pins")" == "$old_pin" ]] || fail "the host keeps the pins: $(tr '\n' ' ' < "$F/pins")"
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
[[ ! -e "$STATE/failed" ]] || fail 'the release went on the failed list'
rm -f "$SCRATCH/on-docker-lock"
: > "$LOG"
run_ur
expect_installed
[[ "$(pulls_of "$new_pin")" == 2 ]] || fail "the new pin was pulled $(pulls_of "$new_pin") times, expected 2"
end

pf_begin 'not tonight: image-backup is running'
pf_release
touch "$SCRATCH/backup-lock-held"
run_ur
expect_rc 75
expect_warn 'image-backup'
expect_no_error
grep -qx -- '-n 7' "$SCRATCH/flock.log" || fail "image-backup's lock was waited for"
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
end

pf_begin 'refused: a tracked file changed while the run waited for the lock'
pf_release
printf 'printf "edited\\n" >> %q\n' "$STACK/README.md" > "$SCRATCH/on-docker-lock"
run_ur
expect_rc 1
expect_error 'changed on the host'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
[[ ! -e "$STATE/transaction" ]] || fail 'a transaction was written'
[[ ! -e "$STATE/failed" ]] || fail 'the release went on the failed list'
end

pf_begin 'refused: git refuses the checkout, so nothing changed'
pf_release
git_fails checkout
run_ur
expect_rc 1
expect_error 'git refused to check out v1\.1\.0; nothing changed'
expect_no_log 'rolled back'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD moved'
[[ ! -e "$STATE/transaction" ]] || fail 'the transaction was left behind'
end

# =======================================================
#                 THE GATE AND ROLLBACK
# =======================================================

pf_begin 'rollback: a checkout that stops halfway'
pf_release
git_fails checkout
echo partial > "$F/git-fail-checkout"
run_ur
rm -f "$BIN/git"
expect_rolled_back CHECKOUT
expect_failed_listed CHECKOUT
end

pf_begin "rollback fails at its own checkout, and the repair line says so"
pf_release
git_fails checkout
echo partial-always > "$F/git-fail-checkout"
run_ur
rm -f "$BIN/git"
expect_rc 1
expect_error 'rollback to v1\.0\.0 failed during ROLLBACK CHECKOUT; the stack needs manual repair'
end

pf_begin 'rollback: a recreated container does not run again; host files and the firewall go back'
install_host_files
change_service grafana
sed -i 's/firewall v1/firewall v2/' "$WORK/host/update-firewall.sh"
printf '# changed\n' >> "$WORK/host/cron.d/jelly-stack"
printf '0 4 * * * root /srv/jelly-stack/host/job.sh\n' > "$WORK/host/cron.d/extra"
printf '# v1.1.0\n' >> "$WORK/host/update-release.sh"
pf_release
echo stopped > "$F/break-grafana"
run_ur
expect_rolled_back GATE
expect_failed_listed GATE
expect_warn 'container grafana is not running'
[[ "$(ups_of grafana)" == 2 ]] || fail "grafana was recreated $(ups_of grafana) times, not twice"
[[ "$(tr '\n' ' ' < "$F/firewall-runs" 2>/dev/null)" == 'firewall v2 firewall v1 ' ]] \
  || fail "the firewall runs were: $(tr '\n' ' ' < "$F/firewall-runs" 2>/dev/null)"
cmp -s "$R/etc/cron.d/jelly-stack" "$STACK/host/cron.d/jelly-stack" || fail 'the old cron file was not put back'
[[ ! -e "$R/etc/cron.d/extra" ]] || fail 'a cron file only the release added was left'
end

for flaw in 'unhealthy:nginx:is not healthy' 'flapping:grafana:restarted during the soak'; do
  kind="${flaw%%:*}"; rest="${flaw#*:}"; svc="${rest%%:*}"; why="${rest#*:}"
  pf_begin "rollback: a recreated container is $kind"
  change_service "$svc"
  pf_release
  echo "$kind" > "$F/break-$svc"
  run_ur
  expect_rolled_back GATE
  expect_warn "container $svc $why"
  end
done

pf_begin "rollback: Squid did not read the containers' addresses"
change_service grafana
pf_release
printf 'squid=192.0.2.9\n' > "$F/fw-fingerprint"
touch "$F/firewall-stale"
run_ur
expect_rolled_back GATE
expect_warn 'Squid did not read the current container addresses'
end

pf_begin 'rollback: a catch-all DROP is missing'
change_service grafana
pf_release
touch "$SCRATCH/drop-missing"
run_ur
expect_rolled_back GATE
expect_warn 'no catch-all DROP for 192\.0\.2\.64/26'
end

pf_begin 'rollback: nginx -t fails'
change_service grafana
pf_release
touch "$F/nginx-t-fails"
run_ur
expect_rolled_back GATE
expect_warn 'nginx -t fails'
end

pf_begin "rollback: Grafana's provisioning logs an error"
change_service grafana
pf_release
printf 'logger=provisioning level=error msg="bad rule"\n' > "$F/grafana-log"
run_ur
expect_rolled_back GATE
expect_warn "Grafana's provisioning logged an error"
end

# The error line comes first, before a long log. A reader that stops at the first match ends the
# pipe early, and under pipefail the grep that writes into it then dies of SIGPIPE.
pf_begin "rollback: Grafana's provisioning logs an error before a long log"
change_service grafana
pf_release
{ printf 'logger=provisioning level=error msg="bad rule"\n'
  awk 'BEGIN { for (i = 0; i < 200000; i++) print "logger=provisioning level=info msg=\"loaded\"" }'
} > "$F/grafana-log"
run_ur
expect_rolled_back GATE
expect_warn "Grafana's provisioning logged an error"
end

pf_begin "rollback: Grafana's provisioning logs an error, and docker logs then fails"
change_service grafana
pf_release
printf 'logger=provisioning level=crit msg="bad rule"\n' > "$F/grafana-log"
touch "$F/logs-fails"
run_ur
expect_rolled_back GATE
expect_warn "Grafana's provisioning logged an error"
# The error decides; the unread rest of the log is not worth a second line.
expect_no_log "Grafana's log could not be read"
end

# A slow Docker must not cost a rollback, but the gate says that it could not look.
pf_begin "installed with a warning: docker logs fails before it prints a line"
change_service grafana
pf_release
touch "$F/logs-fails"
run_ur
expect_installed
expect_warn "health gate: Grafana's log could not be read, so its provisioning was not checked"
end

pf_begin "installed: Grafana's log is clean, and the gate warns of nothing"
change_service grafana
pf_release
printf 'logger=provisioning level=info msg="loaded"\n' > "$F/grafana-log"
run_ur
expect_installed
expect_no_log "Grafana's log could not be read"
end

pf_begin 'rollback: the firewall script fails'
change_service grafana
pf_release
touch "$F/firewall-fails"
run_ur
expect_rolled_back FIREWALL
expect_failed_listed FIREWALL
end

pf_begin 'rollback: Docker stops answering before any container changed, and the release is not failed'
change_service grafana
pf_release
printf 'touch %q %q\n' "$F/up-fails" "$F/docker-down-once" > "$SCRATCH/on-docker-lock"
run_ur
expect_rolled_back CONTAINERS
expect_warn 'Compose could not recreate grafana$'
[[ ! -e "$STATE/failed" ]] || fail 'a release Docker could not start went on the failed list'
[[ "$(cat "$F/firewall-runs" 2>/dev/null)" == 'firewall v1' ]] || fail 'the firewall did not run after containers were recreated'
end

pf_begin 'rollback fails: the stack needs manual repair, and later runs touch nothing'
change_service grafana
pf_release
echo always-stopped > "$F/break-grafana"
run_ur
expect_rc 1
expect_error 'rollback to v1\.0\.0 failed during GATE; the stack needs manual repair'
grep -qx 'rollback=failed' "$STATE/transaction" 2>/dev/null || fail 'the transaction does not say the rollback failed'
[[ -d "$(find "$STATE" -maxdepth 1 -name '.apply.*' | head -n 1)" ]] || fail 'the copies for the repair were removed'
kept="$(sed -n 's/^dir=//p' "$STATE/transaction" 2>/dev/null)"
[[ -n "$kept" && -d "$kept" ]] || fail 'the transaction does not name the folder with the copies for the repair'
lines="$(wc -l < "$F/docker.log")"
: > "$LOG"
run_ur
expect_rc 1
expect_error 'the stack needs manual repair'
[[ "$(wc -l < "$F/docker.log")" == "$lines" ]] || fail 'a later run called Docker'
run_ur --health
[[ -d "$(find "$STATE" -maxdepth 1 -name '.apply.*' | head -n 1)" ]] || fail '--health removed the copies for the repair'
lines="$(wc -l < "$F/docker.log")"
run_ur --recover
expect_rc 1
expect_error 'the stack needs manual repair'
[[ "$(wc -l < "$F/docker.log")" == "$lines" ]] || fail '--recover tried again after a failed rollback'
end

pf_begin 'rollback: two recreated services both go back'
change_service grafana
sed "s|\"container_name\": \"loki\", |\"container_name\": \"loki\", \"labels\": {\"changed\": \"1\"}, |" \
  "$F/model-changed-grafana.json" > "$F/model-changed-two.json"
sed -i 's/^# model: changed-grafana$/# model: changed-two/' "$WORK/docker-compose.yml"
pf_release
echo stopped > "$F/break-grafana"
run_ur
expect_rolled_back GATE
[[ "$(ups_of grafana)" == 2 ]] || fail "grafana was recreated $(ups_of grafana) times, not twice"
[[ "$(ups_of loki)" == 2 ]] || fail "loki was recreated $(ups_of loki) times, not twice"
end

pf_begin 'rollback: a unit only the release added is disabled before it goes'
change_service grafana
printf '[Service]\nType=oneshot\nExecStart=/srv/jelly-stack/host/job.sh\n' > "$WORK/host/new.service"
pf_release
echo stopped > "$F/break-grafana"
run_ur
expect_rolled_back GATE
grep -qx 'disable new.service' "$SCRATCH/systemctl.log" 2>/dev/null || fail 'the added unit was not disabled'
[[ ! -e "$R/etc/systemd/system/new.service" ]] || fail 'the added unit was left'
end

pf_begin '--rollback whose gate fails keeps the current release, and fails nothing'
change_service grafana
pf_release
run_ur
[[ "$(state_value version)" == 1.1.0 ]] || fail 'the first install failed'
echo stopped > "$F/break-grafana"
: > "$LOG"
run_ur --rollback
expect_rc 1
expect_error 'going back to v1\.0\.0 failed during GATE; v1\.1\.0 stays installed'
[[ "$(state_value version)" == 1.1.0 ]] || fail "the state records v$(state_value version)"
! grep -q '^jelly-stack v1.0.0 ' "$STATE/failed" 2>/dev/null || fail 'v1.0.0 went on the failed list'
end

pf_begin 'signals: TERM during an install rolls back'
change_service grafana
pf_release
echo 30 > "$F/firewall-hang"
bash "$COPY" > "$SCRATCH/out" 2>&1 &
pid=$!
for _ in $(seq 300); do [[ -e "$F/started" ]] && break; sleep 0.2; done
[[ -e "$F/started" ]] || fail 'the install never reached the firewall'
rm -f "$F/firewall-hang"
kill -TERM "$pid" 2>/dev/null
for _ in $(seq 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
if kill -0 "$pid" 2>/dev/null; then fail 'the run did not end within 30 s of TERM'; kill -KILL "$pid"; fi
wait "$pid"
RC=$?
expect_rolled_back FIREWALL
end

# Only HUP: bash starts a background job with INT ignored, and then handles INT unlike cron's or
# systemd's child, so this harness cannot send INT the way the host would.
pf_begin 'signals: HUP during an install changes nothing'
change_service grafana
pf_release
echo 4 > "$F/firewall-hang"
bash "$COPY" > "$SCRATCH/out" 2>&1 &
pid=$!
for _ in $(seq 300); do [[ -e "$F/started" ]] && break; sleep 0.2; done
kill -HUP "$pid" 2>/dev/null
for _ in $(seq 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
wait "$pid"
RC=$?
expect_installed
end

# =======================================================
#                     MANUAL MODES
# =======================================================

pf_begin '--apply runs as a transient unit and installs'
pf_release
run_ur --apply v1.1.0
expect_rc 0
expect_log 'jelly-stack: v1.1.0 installed (was v1.0.0)'
grep -q -- '--wait' "$SCRATCH/systemd-run.log" 2>/dev/null || fail '--apply did not run under systemd-run'
[[ "$(state_value version)" == 1.1.0 ]] || fail 'the state was not written'
end

# A shell inside some other unit, such as a CI runner's step or a root shell a service started,
# already has an INVOCATION_ID. The install must still start its own transient unit.
pf_begin '--apply and --rollback from inside another unit still start their own'
pf_release
export INVOCATION_ID=some-other-unit
run_ur --apply v1.1.0
expect_rc 0
[[ "$(grep -c -- '--wait' "$SCRATCH/systemd-run.log" 2>/dev/null)" == 1 ]] || fail '--apply did not start its own unit'
[[ "$(state_value version)" == 1.1.0 ]] || fail 'the state was not written'
run_ur --rollback
expect_rc 0
[[ "$(grep -c -- '--wait' "$SCRATCH/systemd-run.log" 2>/dev/null)" == 2 ]] || fail '--rollback did not start its own unit'
[[ "$(state_value version)" == 1.0.0 ]] || fail '--rollback did not go back'
unset INVOCATION_ID
end

pf_begin '--apply works under the hold file, the nightly run does not install'
pf_release
touch "$ETC/hold"
run_ur
expect_rc 0
[[ "$(state_value version)" == 1.0.0 ]] || fail 'the nightly run installed under the hold file'
run_ur --apply v1.1.0
expect_rc 0
[[ "$(state_value version)" == 1.1.0 ]] || fail '--apply did not install under the hold file'
end

pf_begin '--apply refuses a version that is not newer'
run_ur --apply v1.0.0
expect_rc 1
expect_error 'v1\.0\.0 is not newer than the installed v1\.0\.0'
end

pf_begin '--apply of a major sets the floor, and --rollback never goes below it'
pf_release 2.0.0
run_ur --apply v2.0.0
expect_rc 0
[[ "$(state_value floor)" == 2.0.0 ]] || fail "the floor is '$(state_value floor)'"
run_ur --rollback
expect_rc 1
expect_error 'below the floor v2\.0\.0'
[[ "$(state_value version)" == 2.0.0 ]] || fail 'the rollback went below the floor'
end

pf_begin '--rollback below a major whose floor was lowered by hand, to a release without Alloy'
drop_service alloy
pf_release
run_ur
expect_installed
sed -i '/^# model: /d' "$WORK/docker-compose.yml"
# As Promtail in 4.0.0: the major drops a service, and its container is removed by hand.
drop_service grafana
pf_release 2.0.0
run_ur --apply v2.0.0
expect_rc 0
sed -i '/^grafana /d' "$F/ps"
# A patch the nightly run installs makes 2.0.0 the previous release.
pf_release 2.0.1
run_ur
[[ "$(state_value version)" == 2.0.1 ]] || fail 'the patch was not installed'
# The command of docs/repair.md, "The way back to 3.1.0".
sed -i -E 's/^(floor|previous_version)=.*/\1=1.1.0/' "$STATE/jelly-stack.state"
: > "$LOG"
: > "$F/docker.log"
run_ur --rollback
expect_rc 0
[[ "$(state_value version)" == 1.1.0 ]] || fail "the state records v$(state_value version)"
expect_log 'service alloy is not in v1.1.0; it is left running'
[[ "$(ups_of grafana)" == 1 ]] || fail 'the removed container was not created again'
expect_log 'jelly-stack: rolled back to v1.1.0 (was v2.0.1)'
end

pf_begin '--rollback returns to the previous release and fails the current one'
printf '# v1.1.0\n' >> "$WORK/host/update-release.sh"
pf_release
run_ur
[[ "$(state_value version)" == 1.1.0 ]] || fail 'the first install failed'
: > "$LOG"
run_ur --rollback
expect_rc 0
[[ "$(state_value version)" == 1.0.0 ]] || fail "the state records v$(state_value version)"
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'HEAD is not v1.0.0'
cmp -s "$INSTALLED" "$COPY" || fail "the installed updater is not v1.0.0's"
grep -q '^jelly-stack v1.1.0 .* ROLLBACK$' "$STATE/failed" 2>/dev/null || fail 'v1.1.0 is not on the failed list'
expect_log 'jelly-stack: rolled back to v1.0.0 (was v1.1.0)'
end

pf_begin '--rollback pulls the older image when the host no longer has it'
change_image grafana example.invalid/grafana:2
pf_release
run_ur
expect_installed
lacks grafana/grafana:latest
: > "$F/docker.log"
: > "$LOG"
run_ur --rollback
expect_rc 0
expect_log 'jelly-stack: rolled back to v1.0.0 (was v1.1.0)'
[[ "$(pulls_of grafana/grafana:latest)" == 1 ]] || fail 'the older image was not pulled once'
[[ "$(ups_of grafana)" == 1 ]] || fail 'grafana was not recreated once'
end

pf_begin '--health checks the stack and changes nothing'
run_ur --health
expect_rc 0
expect_log 'the health gate passed'
! grep -qE '^(restart|compose .* up )' "$F/docker.log" || fail '--health recreated or restarted a container'
[[ ! -e "$STATE/transaction" ]] || fail '--health wrote a transaction'
end

pf_begin '--health fails on a container that does not run'
sed -i 's/^grafana true/grafana false/' "$F/ps"
run_ur --health
expect_rc 1
expect_error 'the health gate failed'
end

pf_begin '--health fails when Docker lists no container of the stack'
: > "$F/ps"
run_ur --health
expect_rc 1
expect_warn 'Docker lists no container of the stack'
end

# =======================================================
#                       RECOVERY
# =======================================================

pf_begin '--recover without a transaction does nothing'
run_ur --recover
expect_rc 0
[[ ! -s "$LOG" ]] || fail "--recover logged: $(head -n 1 "$LOG")"
! grep -qE '^(restart|compose .* up )' "$F/docker.log" 2>/dev/null || fail '--recover touched a container'
end

pf_begin '--recover undoes an install that was killed before its gate'
killed_at_firewall
run_ur --recover
expect_rolled_back FIREWALL
expect_warn 'the install of v1\.1\.0 stopped during FIREWALL'
expect_failed_listed FIREWALL
expect_no_log 'update-release stopped during RECOVER'
! grep -q '^restart .*stopped' "$F/docker.log" || fail 'a log line was taken for a container to restart'
[[ "$(ups_of grafana)" == 2 ]] || fail "grafana was recreated $(ups_of grafana) times, not twice"
end

# The boot unit ran the new release's firewall script, while HEAD was still on it.
pf_begin '--recover runs the old firewall script when the install was killed before its own'
change_service grafana
sed -i 's/firewall v1/firewall v2/' "$WORK/host/update-firewall.sh"
pf_release
echo 20 > "$F/up-hangs"
kill_install "$F/started"
rm -f "$F/up-hangs"
[[ ! -e "$F/firewall-runs" ]] || fail 'the kill came after the firewall script'
: > "$LOG"
run_ur --recover
expect_rolled_back CONTAINERS
[[ "$(cat "$F/firewall-runs" 2>/dev/null)" == 'firewall v1' ]] || fail 'the old firewall script did not run'
end

pf_begin 'the nightly run undoes a killed install first, and installs nothing that night'
killed_at_firewall
run_ur
expect_rolled_back FIREWALL
[[ "$(ups_of grafana)" == 2 ]] || fail "grafana was recreated $(ups_of grafana) times, not twice"
end

pf_begin '--recover finishes an install that was killed after its gate'
change_service grafana
printf '# v1.1.0\n' >> "$WORK/host/update-release.sh"
pf_release
touch "$SCRATCH/hang-at-finish"
kill_install "$SCRATCH/finish-reached"
rm -f "$SCRATCH/hang-at-finish"
: > "$LOG"
run_ur --recover
expect_rc 0
expect_warn 'the install of v1\.1\.0 stopped after its gate; finishing it'
expect_log 'jelly-stack: v1.1.0 installed (was v1.0.0)'
expect_no_error
[[ "$(state_value version)" == 1.1.0 ]] || fail "the state records v$(state_value version)"
[[ "$(state_value seal)" == "$(g -C "$REMOTE" rev-parse refs/tags/seal/v1.1.0)" ]] || fail 'the state lost the seal'
cmp -s "$INSTALLED" "$STACK/host/update-release.sh" || fail "the installed updater is not v1.1.0's"
[[ ! -e "$STATE/transaction" ]] || fail 'the transaction was left behind'
[[ "$(ups_of grafana)" == 1 ]] || fail 'a finished install was undone'
end

pf_begin 'recovery waits while image-backup runs, then undoes the install'
killed_at_firewall
touch "$SCRATCH/backup-lock-held"
run_ur
expect_rc 75
expect_warn 'image-backup is running'
[[ -e "$STATE/transaction" ]] || fail 'the transaction went while image-backup ran'
[[ "$(ups_of grafana)" == 1 ]] || fail 'a container was recreated while image-backup ran'
rm -f "$SCRATCH/backup-lock-held"
: > "$LOG"
run_ur --recover
expect_rolled_back FIREWALL
end

pf_begin '--recover after a kill at the very end writes history once'
change_service grafana
pf_release
touch "$SCRATCH/hang-at-rm-transaction"
kill_install "$SCRATCH/rm-reached"
rm -f "$SCRATCH/hang-at-rm-transaction"
[[ "$(state_value version)" == 1.1.0 ]] || fail 'the state was not written before the kill'
: > "$LOG"
run_ur --recover
expect_rc 0
[[ "$(grep -c 'installed v1.1.0' "$STATE/history")" == 1 ]] || fail "history has $(grep -c 'installed v1.1.0' "$STATE/history") install lines"
[[ ! -e "$STATE/transaction" ]] || fail 'the transaction was left behind'
end

pf_begin '--recover after a kill during the rollback rolls back again'
change_service grafana
sed -i 's/firewall v1/firewall v2/' "$WORK/host/update-firewall.sh"
pf_release
echo stopped > "$F/break-grafana"
echo 20 > "$F/hang-firewall-v1"
kill_install "$F/started"
rm -f "$F/hang-firewall-v1"
grep -qx 'rollback=started' "$STATE/transaction" 2>/dev/null || fail 'the kill did not come during the rollback'
: > "$LOG"
run_ur --recover
expect_rolled_back GATE
end

pf_begin '--status: an install killed before its first step'
seed_installed
mkdir -p "$STATE/.apply.x"
printf 'version=1.1.0\nwas=1.0.0\ndir=%s\n' "$STATE/.apply.x" > "$STATE/transaction"
run_ur --status
expect_out 'install: v1.1.0 over v1.0.0 did not finish (before its checkout); run update-release.sh --recover'
end

pf_begin '--recover removes a stale git lock when no git process runs'
killed_at_firewall
touch "$STACK/.git/index.lock"
run_ur --recover
expect_rolled_back FIREWALL
[[ ! -e "$STACK/.git/index.lock" ]] || fail 'the stale lock is still there'
expect_warn 'removed a stale \.git/index\.lock'
end

pf_begin '--recover leaves a git lock while git runs, and changes nothing'
killed_at_firewall
touch "$STACK/.git/index.lock" "$SCRATCH/git-running"
run_ur --recover
expect_rc 1
expect_error 'a git process holds'
[[ -e "$STACK/.git/index.lock" ]] || fail 'the lock of a running git was removed'
[[ -e "$STATE/transaction" ]] || fail 'the transaction went although nothing was undone'
end

pf_begin 'an unfinished install: other modes point to --recover, and --status shows it'
killed_at_firewall
run_ur --apply v1.1.0
expect_rc 1
expect_error 'run update-release\.sh --recover'
run_ur --status
expect_out 'install: v1.1.0 over v1.0.0 did not finish (step FIREWALL); run update-release.sh --recover'
end

pf_begin 'rollback: a unit the install replaced but never enabled is not enabled again'
install_host_files
printf 'Description=demo\n' >> "$WORK/host/demo.service"
pf_release
touch "$SCRATCH/systemctl-fail-once-daemon-reload"
run_ur
expect_rolled_back HOSTFILES
! grep -q '^reenable' "$SCRATCH/systemctl.log" || fail 'a unit the install never enabled was enabled'
end

pf_begin 'rollback: a unit that cannot be enabled again only warns'
install_host_files
change_service grafana
printf 'Description=demo\n' >> "$WORK/host/demo.service"
pf_release
echo stopped > "$F/break-grafana"
touch "$SCRATCH/systemctl-fail-once-reenable"
run_ur
expect_rolled_back GATE
expect_warn 'could not enable demo\.service again'
end

# =======================================================
#              A FILE THAT BECOMES HOST-ONLY
# =======================================================

# The release stops tracking README.md and ignores it, and README.md.example stands for it.
host_only_readme() {
  cp "$WORK/README.md" "$WORK/README.md.example"
  g -C "$WORK" rm -q --cached README.md
  printf '/README.md\n' >> "$WORK/.gitignore"
}

pf_begin "host-only: the host's file survives the install"
host_only_readme
pf_release
chmod 600 "$STACK/README.md"
mode="$(stat -c %a "$STACK/README.md")"
run_ur
expect_installed
[[ "$(cat "$STACK/README.md" 2>/dev/null)" == 'jelly-stack test fixture' ]] || fail "the host's README.md was lost"
[[ "$(stat -c %a "$STACK/README.md" 2>/dev/null)" == "$mode" ]] || fail "the host's README.md lost its mode"
end

pf_begin 'host-only: a rollback puts the tracked file back'
host_only_readme
change_service grafana
pf_release
echo stopped > "$F/break-grafana"
run_ur
expect_rolled_back GATE
[[ "$(cat "$STACK/README.md" 2>/dev/null)" == 'jelly-stack test fixture' ]] || fail 'README.md is not the tracked one'
end

pf_begin "host-only: --rollback keeps the host's edited copy aside"
host_only_readme
pf_release
run_ur
[[ "$(state_value version)" == 1.1.0 ]] || fail 'the install failed'
printf 'edited on the host\n' > "$STACK/README.md"
: > "$LOG"
run_ur --rollback
expect_rc 0
[[ "$(cat "$STACK/README.md" 2>/dev/null)" == 'jelly-stack test fixture' ]] || fail 'README.md is not the tracked one'
[[ "$(cat "$STATE/kept/README.md" 2>/dev/null)" == 'edited on the host' ]] || fail "the host's copy was not kept"
expect_warn 'README\.md'
end

echo
if (( FAILURES )); then
  echo "$FAILURES install check(s) failed."
  exit 1
fi
echo 'All install checks passed.'
