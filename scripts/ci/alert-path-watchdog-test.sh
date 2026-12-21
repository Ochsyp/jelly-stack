#!/bin/bash

# -------------------------------------------------------
# Alert path watchdog harness
#
# Runs host/alert-path-watchdog.sh from a copy whose fixed paths point into a scratch folder,
# against stubs for docker, curl, date, stat and flock, with an uptime the cases move. A part of the
# alert path (Grafana, Prometheus, Loki, or Docker under them) that stays down for 20 minutes is
# posted once, again every 6 hours, and one all-clear follows; Grafana's failed sends are posted
# when they rise; the webhook never reaches a log or a command line; .env's owner and mode are
# checked once a day; --test-post sends one TEST line and touches nothing else. Also checks the
# cron line. Needs no root, no Docker and no network; as root it runs one case as nobody.
# Exits 1 on a failed check.
#
#   bash scripts/ci/alert-path-watchdog-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT

FAILURES=0
CASE='setup'
CASE_OK=1
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }
begin() { CASE="$1"; CASE_OK=1; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; fi; }

SCRIPT="$ROOT/host/alert-path-watchdog.sh"
CRON="$ROOT/host/cron.d/jelly-stack"
# A made-up webhook: the harness looks for it wherever it must not be.
WEBHOOK='https://discord.example/api/webhooks/123/secret-token-xyz'
REAL_DATE="$(command -v date)"

# The copy: log, .env, state folder and lock in the scratch folder. Each fixed line is matched
# whole, so a changed one fails here instead of reaching the host.
mkdir -p "$S/bin" "$S/log" "$S/run" "$S/state" "$S/srv" "$S/down" "$S/ip"
if [[ -f "$SCRIPT" ]]; then
  sed -e "s|^LOGFILE=\"/var/log/|LOGFILE=\"$S/log/|" \
      -e "s|^ENV_FILE=\"/srv/jelly-stack/.env\"\$|ENV_FILE=\"$S/srv/.env\"|" \
      -e "s|^STATEDIR=\"/var/lib/jelly-stack/|STATEDIR=\"$S/state/|" \
      -e "s|^LOCKFILE=\"/run/|LOCKFILE=\"$S/run/|" \
      -e "s|^RUNDIR=\"/run/|RUNDIR=\"$S/run/|" \
      -e "s|^UPTIME=\"/proc/uptime\"\$|UPTIME=\"$S/uptime\"|" \
      -e "s|^DOCKER_TIMEOUT=20\$|DOCKER_TIMEOUT=1|" \
      -e "s|^PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\\\$PATH\$|PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH|" \
      "$SCRIPT" > "$S/watchdog.sh"
  # The stubs come first also where /usr/sbin is /usr/bin, as on systems with merged sbin.
  for line in "LOGFILE=\"$S/log/alert-path-watchdog.log\"" "ENV_FILE=\"$S/srv/.env\"" \
              "STATEDIR=\"$S/state/alert-path-watchdog\"" "LOCKFILE=\"$S/run/alert-path-watchdog.lock\"" \
              "RUNDIR=\"$S/run/alert-path-watchdog\"" "UPTIME=\"$S/uptime\"" "DOCKER_TIMEOUT=1" \
              "PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH"; do
    grep -qxF -- "$line" "$S/watchdog.sh" || fail "host/alert-path-watchdog.sh has no line to point at the scratch folder: ${line%%=*}"
  done
else
  fail 'host/alert-path-watchdog.sh does not exist'
fi
LOG="$S/log/alert-path-watchdog.log"

# docker: logs every call. info fails while $S/docker-down exists and hangs while
# $S/docker-hang exists; inspect prints the address in $S/ip/NAME, or nothing for a container
# without one.
cat > "$S/bin/docker" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$S/docker.log"
case "\$1" in
  info) [[ ! -e "$S/docker-hang" ]] || exec sleep 30; [[ ! -e "$S/docker-down" ]] ;;
  inspect) name="\${!#}"; [[ -f "$S/ip/\$name" ]] && cat "$S/ip/\$name"; exit 0 ;;
  *) exit 1 ;;
esac
EOF
# curl: logs its arguments, one call a line, and what it reads on stdin. A probe of a part whose
# address is in $S/ip answers unless $S/down/NAME exists; /metrics prints $S/metrics; a call with
# --data-binary is a post, kept in $S/posts, and exits with $S/post-rc (0 when absent).
cat > "$S/bin/curl" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$S/curl.log"
url="" post=0
for a in "\$@"; do
  case "\$a" in http://*) url="\$a" ;; --data-binary) post=1 ;; esac
done
if (( post )); then
  cat >> "$S/curl.stdin"
  data="" next=0
  for a in "\$@"; do (( next )) && data="\$a"; next=0; [[ "\$a" == --data-binary ]] && next=1; done
  printf '%s\n' "\$data" >> "$S/posts"
  exit "\$(cat "$S/post-rc" 2>/dev/null || echo 0)"
fi
for name in grafana prometheus loki; do
  ip="\$(cat "$S/ip/\$name" 2>/dev/null)"
  [[ -n "\$ip" && "\$url" == "http://\$ip:"* ]] || continue
  [[ ! -e "$S/down/\$name" ]] || exit 7
  [[ "\$url" == */metrics ]] && cat "$S/metrics" 2>/dev/null
  exit 0
done
exit 7
EOF
# date: +%s and -u +%F read the made-up wall clock in $S/clock; anything else goes to the real
# date. The script measures time down on the uptime, so a jump of this clock must not count.
cat > "$S/bin/date" <<EOF
#!/bin/bash
case "\$*" in
  '+%s') cat "$S/clock" ;;
  '-u +%F') exec "$REAL_DATE" -u -d "@\$(cat "$S/clock")" +%F ;;
  *) exec "$REAL_DATE" "\$@" ;;
esac
EOF
# stat: prints the owner, group and mode in $S/env-mode for .env.
cat > "$S/bin/stat" <<EOF
#!/bin/bash
cat "$S/env-mode"
EOF
# flock: exits with $S/flock-rc, 0 when absent.
cat > "$S/bin/flock" <<EOF
#!/bin/bash
exit "\$(cat "$S/flock-rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$S/bin/docker" "$S/bin/curl" "$S/bin/date" "$S/bin/stat" "$S/bin/flock"

# 2026-01-05 10:00:00 UTC.
T0=1767607200

# A fresh scene: all three parts answer, Docker answers, .env is root:root 600 with the webhook,
# no state, no failed sends, the host up for 5000 seconds at minute 0, the wall clock at T0.
scene() {
  UP0=5000 JUMP=0
  rm -rf -- "${S:?}/state"/* "${S:?}/log"/* "${S:?}/run"/* "${S:?}/down"/* "$S/docker-down" "$S/docker-hang" \
    "$S/docker.log" "$S/curl.log" "$S/curl.stdin" "$S/posts" "$S/post-rc" "$S/metrics" "$S/flock-rc"
  printf '192.0.2.2\n' > "$S/ip/grafana"
  printf '192.0.2.3\n' > "$S/ip/prometheus"
  printf '192.0.2.4\n' > "$S/ip/loki"
  printf 'TZ=Etc/UTC\nDISCORD_WEBHOOK_URL=%s\nOTHER=1\n' "$WEBHOOK" > "$S/srv/.env"
  echo 'root:root 600' > "$S/env-mode"
  echo "$T0" > "$S/clock"
}

# Run the copy once at the given minute: the uptime moves on from UP0, the wall clock from T0
# plus JUMP seconds. RC gets its exit status.
at() {
  echo $(( T0 + JUMP + $1 * 60 )) > "$S/clock"
  echo "$(( UP0 + $1 * 60 )).37 12345.00" > "$S/uptime"
  PATH="$S/bin:$PATH" timeout 60 bash "$S/watchdog.sh" > "$S/out" 2>&1
  RC=$?
}

# A reboot at the given minute: /run is empty and the uptime starts again.
reboot_at() {
  rm -rf -- "${S:?}/run"/*
  UP0=$(( 30 - $1 * 60 ))
}

posts() { if [[ -f "$S/posts" ]]; then wc -l < "$S/posts" | tr -d ' '; else echo 0; fi; }
last_post() { tail -n 1 "$S/posts" 2>/dev/null; }
errors() { grep -c '^\[ERROR\]' "$LOG" 2>/dev/null || true; }

begin 'everything answers: silent, no post'
scene
at 0
[[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
[[ ! -s "$LOG" ]] || fail "it logged: $(head -n 1 "$LOG")"
[[ "$(posts)" == 0 ]] || fail "it posted: $(last_post)"
grep -q '/api/health' "$S/curl.log" 2>/dev/null || fail 'it never probed Grafana'
grep -q '/-/ready' "$S/curl.log" 2>/dev/null || fail 'it never probed Prometheus'
grep -q '192.0.2.4:3100/ready' "$S/curl.log" 2>/dev/null || fail 'it never probed Loki'
end

begin 'Grafana down 15 minutes: one [WARN], no post'
scene
touch "$S/down/grafana"
at 0; at 5; at 10; at 15
[[ "$(posts)" == 0 ]] || fail "it posted: $(last_post)"
[[ "$(grep -c '^\[WARN\]' "$LOG" 2>/dev/null)" == 1 ]] || fail "expected one [WARN] line, log: $(cat "$LOG" 2>/dev/null)"
[[ "$(errors)" == 0 ]] || fail 'it logged an [ERROR]'
end

begin 'Grafana down 20 minutes: one post with @here that names Grafana'
scene
touch "$S/down/grafana"
at 0; at 5; at 10; at 15; at 20
[[ "$(posts)" == 1 ]] || fail "expected one post, got $(posts)"
[[ "$(last_post)" == '{"content":"@here '* ]] || fail "the post does not start with a plain @here: $(last_post)"
[[ "$(last_post)" == *Grafana* ]] || fail "the post does not name Grafana: $(last_post)"
[[ "$(last_post)" != *Prometheus* && "$(last_post)" != *Loki* ]] || fail "the post names a part that answers: $(last_post)"
at 25; at 30
[[ "$(posts)" == 1 ]] || fail "it posted again within 6 hours: $(last_post)"
grep -q '@here' "$LOG" && fail 'the log quotes @here, which jelly-stack-cron-error would pass on'
end

begin 'the post goes straight out: no proxy, the webhook only on stdin'
[[ "$(grep -c -- '--data-binary' "$S/curl.log")" == 1 ]] || fail 'no post call in the curl log'
post_call="$(grep -- '--data-binary' "$S/curl.log")"
[[ "$post_call" == *'--noproxy *'* ]] || fail 'the post does not pass --noproxy *'
grep -q -- '-K -' "$S/curl.log" || fail 'the post does not read its config from stdin'
grep -qF "$WEBHOOK" "$S/curl.log" && fail 'the webhook is on curl'\''s command line'
grep -qF "url = \"$WEBHOOK\"" "$S/curl.stdin" 2>/dev/null || fail 'curl did not get the webhook on stdin'
grep -qF 'secret-token-xyz' "$LOG" "$S/out" && fail 'the webhook is in the log or the output'
end

begin 'still down after 6 hours: posted again, with @here'
at 380
[[ "$(posts)" == 2 ]] || fail "expected a second post, got $(posts)"
[[ "$(last_post)" == '{"content":"@here '*Grafana* ]] || fail "the repeat is no @here post naming Grafana: $(last_post)"
at 385
[[ "$(posts)" == 2 ]] || fail 'it posted again 5 minutes after the repeat'
end

begin 'back up: one all-clear, with no mention'
rm -f "$S/down/grafana"
at 390
[[ "$(posts)" == 3 ]] || fail "expected an all-clear, got $(posts) posts"
[[ "$(last_post)" != *@here* && "$(last_post)" != *＠* ]] || fail "the all-clear carries a mention: $(last_post)"
[[ "$(last_post)" == *Grafana* ]] || fail "the all-clear does not name Grafana: $(last_post)"
at 395; at 400
[[ "$(posts)" == 3 ]] || fail 'it posted again after the all-clear'
[[ "$(errors)" == 0 ]] || fail 'it logged an [ERROR]'
end

begin 'a flap under 20 minutes posts nothing'
scene
touch "$S/down/prometheus"
at 0; at 5; at 10
rm -f "$S/down/prometheus"
at 15
touch "$S/down/prometheus"
at 20; at 25; at 30; at 35
[[ "$(posts)" == 0 ]] || fail "it posted: $(last_post)"
at 40
[[ "$(posts)" == 1 && "$(last_post)" == *Prometheus* ]] || fail "20 minutes after the second fall: expected one post naming Prometheus, got $(posts)"
end

begin 'a second part down during an alarm is posted at its 20 minutes'
scene
touch "$S/down/loki"
at 0; at 20
touch "$S/down/grafana"
at 25; at 40
[[ "$(posts)" == 1 ]] || fail "expected one post before Grafana's 20 minutes, got $(posts)"
at 45
[[ "$(posts)" == 2 ]] || fail "expected a second post at Grafana's 20 minutes, got $(posts)"
[[ "$(last_post)" == '{"content":"@here '*Grafana*Loki* ]] || fail "the post does not name both: $(last_post)"
rm -f "$S/down/grafana"
at 50
[[ "$(posts)" == 2 ]] || fail 'it sent an all-clear while Loki is still down'
end

begin 'Docker not answering counts as all three down'
scene
touch "$S/docker-down"
at 0; at 20
[[ "$(posts)" == 1 ]] || fail "expected one post, got $(posts)"
[[ "$(last_post)" == *Docker*Grafana*Prometheus*Loki* ]] || fail "the post does not name Docker and the three parts: $(last_post)"
end

begin 'a part without an address on the monitoring network counts as down'
scene
rm -f "$S/ip/loki"
at 0; at 20
[[ "$(posts)" == 1 && "$(last_post)" == *Loki* ]] || fail "expected one post naming Loki, got $(posts): $(last_post)"
end

begin 'Docker hanging counts as down, and each run still ends'
scene
touch "$S/docker-hang"
at 0
[[ "$RC" == 0 ]] || fail "exit status $RC, expected 0 (124 is the harness' own timeout)"
at 20
[[ "$(posts)" == 1 && "$(last_post)" == *Docker* ]] || fail "expected one post naming Docker, got $(posts): $(last_post)"
end

begin 'a reboot starts the time down again: no post at boot for a part down before it'
scene
touch "$S/down/grafana"
at 0; at 15
reboot_at 18
at 19; at 35; at 38
[[ "$(posts)" == 0 ]] || fail "it posted within 20 minutes of the boot: $(last_post)"
at 40
[[ "$(posts)" == 1 && "$(last_post)" == *Grafana* ]] || fail "expected one post 20 minutes after the boot, got $(posts)"
end

begin 'an alarm open across a reboot: the all-clear still comes'
scene
touch "$S/down/grafana"
at 0; at 20
reboot_at 30
rm -f "$S/down/grafana"
at 31
[[ "$(posts)" == 2 && "$(last_post)" == *'Alert path back'* ]] || fail "expected the all-clear after the boot, got $(posts): $(last_post)"
end

begin 'an alarm open across a reboot, still down: one reminder 20 minutes after the boot'
scene
touch "$S/down/grafana"
at 0; at 20
reboot_at 30
at 31; at 45
[[ "$(posts)" == 1 ]] || fail "it posted within 20 minutes of the boot: $(last_post)"
at 51
[[ "$(posts)" == 2 && "$(last_post)" == '{"content":"@here Alert path still down'* ]] || fail "expected a reminder, got $(posts): $(last_post)"
at 56
[[ "$(posts)" == 2 ]] || fail 'it reminded again 5 minutes later'
end

begin 'a jump of the wall clock is no time down'
scene
touch "$S/down/loki"
at 0
JUMP=10800
at 5
[[ "$(posts)" == 0 ]] || fail "a 3-hour clock jump made 5 minutes down a post: $(last_post)"
end

begin 'Grafana'\''s failed sends: missing is 0, a new series counts whole, a drop is a restart'
scene
printf '# HELP grafana_alerting_notifications_total x\ngrafana_alerting_notifications_total{integration="discord",org="1"} 40\n' > "$S/metrics"
at 0
[[ "$(posts)" == 0 ]] || fail "it posted with no failed-sends series: $(last_post)"
printf '# TYPE grafana_alerting_notifications_failed_total counter\ngrafana_alerting_notifications_failed_total{integration="discord",org="1"} 1\n' > "$S/metrics"
at 5
[[ "$(posts)" == 1 && "$(last_post)" == '{"content":"@here '*' 1 '* ]] || fail "a series that appears at 1: expected one @here post naming 1, got $(posts): $(last_post)"
at 10
[[ "$(posts)" == 1 ]] || fail 'it posted again with no rise'
printf 'grafana_alerting_notifications_failed_total{integration="discord",org="1"} 2\ngrafana_alerting_notifications_failed_total{integration="email",org="1"} 1\n' > "$S/metrics"
at 15
[[ "$(posts)" == 2 && "$(last_post)" == *' 2 '* ]] || fail "a rise from 1 to 3 across two series: expected a post naming 2, got $(posts): $(last_post)"
printf 'grafana_alerting_notifications_failed_total{integration="discord",org="1"} 1\n' > "$S/metrics"
at 20
[[ "$(posts)" == 3 && "$(last_post)" == *' 1 '* ]] || fail "after a restart of Grafana at 1: expected a post naming 1, got $(posts): $(last_post)"
rm -f "$S/metrics"
at 25
[[ "$(posts)" == 3 ]] || fail "an empty /metrics posted: $(last_post)"
end

begin 'a failed post logs an [ERROR] without the webhook and is tried again'
scene
echo 22 > "$S/post-rc"
touch "$S/down/grafana"
at 0; at 20
[[ "$(errors)" == 1 ]] || fail "expected one [ERROR], log: $(cat "$LOG" 2>/dev/null)"
grep -qF 'secret-token-xyz' "$LOG" && fail 'the webhook is in the log'
grep -q '@here' "$LOG" && fail 'the [ERROR] line quotes @here, so jelly-stack-cron-error would ring for a warning'
rm -f "$S/post-rc"
at 25
[[ "$(posts)" == 2 ]] || fail "expected the post to be tried again, got $(posts) calls"
at 30
[[ "$(posts)" == 2 ]] || fail 'it posted again after the retry went through'
end

begin 'no webhook in .env: a needed post logs an [ERROR] and calls no curl post'
scene
printf 'TZ=Etc/UTC\nDISCORD_WEBHOOK_URL=\n' > "$S/srv/.env"
touch "$S/down/grafana"
at 0; at 20
[[ "$(posts)" == 0 ]] || fail 'it posted without a webhook'
grep -q '^\[ERROR\] .*DISCORD_WEBHOOK_URL' "$LOG" || fail "no [ERROR] naming DISCORD_WEBHOOK_URL, log: $(cat "$LOG" 2>/dev/null)"
end

begin 'a quoted webhook in .env is read without its quotes'
scene
printf 'DISCORD_WEBHOOK_URL="%s"\n' "$WEBHOOK" > "$S/srv/.env"
touch "$S/down/grafana"
at 0; at 20
grep -qxF "url = \"$WEBHOOK\"" "$S/curl.stdin" 2>/dev/null || fail "curl got: $(cat "$S/curl.stdin" 2>/dev/null)"
end

begin '.env readable by more than root: one [ERROR] a day, never a chmod'
scene
echo 'root:root 644' > "$S/env-mode"
at 0
grep -q '^\[ERROR\] .*\.env.*root:root 644' "$LOG" || fail "no [ERROR] naming the mode, log: $(cat "$LOG" 2>/dev/null)"
at 5; at 60
[[ "$(errors)" == 1 ]] || fail "expected one [ERROR] that day, got $(errors)"
at $(( 24 * 60 ))
[[ "$(errors)" == 2 ]] || fail "expected a second [ERROR] the next day, got $(errors)"
grep -qE '(^| )(chmod|chown) ' "$SCRIPT" && fail 'the script runs chmod or chown'
[[ "$(posts)" == 0 ]] || fail "it posted about .env: $(last_post)"
end

begin '.env owned by another user: [ERROR]'
scene
echo 'pi:root 600' > "$S/env-mode"
at 0
grep -q '^\[ERROR\] .*\.env.*pi:root 600' "$LOG" || fail "no [ERROR] naming the owner, log: $(cat "$LOG" 2>/dev/null)"
end

begin '.env root:root 600 or 400: silent'
for mode in 'root:root 600' 'root:root 400'; do
  scene
  echo "$mode" > "$S/env-mode"
  at 0
  [[ ! -s "$LOG" ]] || fail "$mode: it logged: $(head -n 1 "$LOG")"
done
end

begin 'lock held: exits quietly'
scene
echo 1 > "$S/flock-rc"
touch "$S/down/grafana"
at 0
[[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
[[ ! -s "$LOG" && ! -s "$S/curl.log" ]] || fail 'it ran with the lock held'
end

begin 'Docker is only asked, never told'
scene
touch "$S/down/grafana"
at 0; at 20
bad="$(grep -vE '^(info|inspect)( |$)' "$S/docker.log")"
[[ -z "$bad" ]] || fail "it called docker $bad"
end

# --test-post, run by hand: its terminal lines go to $S/out and $S/err apart.
TEST_TEXT='{"content":"TEST from the host'\''s alert path check, sent by hand with --test-post. No alarm: nothing is down."}'
test_post() {
  PATH="$S/bin:$PATH" timeout 60 bash "$S/watchdog.sh" "$@" > "$S/out" 2> "$S/err"
  RC=$?
}
# Nothing of the cron run: no Docker, no probe, no state or run folder, no lock asked for.
untouched() {
  [[ ! -s "$S/docker.log" ]] || fail "it called docker: $(head -n 1 "$S/docker.log")"
  [[ ! -f "$S/curl.log" ]] || ! grep -qv -- '--data-binary' "$S/curl.log" ||
    fail "it probed: $(grep -v -- '--data-binary' "$S/curl.log" | head -n 1)"
  [[ ! -e "$S/state/alert-path-watchdog" ]] || fail 'it made the state folder'
  [[ ! -e "$S/run/alert-path-watchdog" ]] || fail 'it made the run folder'
  [[ ! -e "$S/run/alert-path-watchdog.lock" ]] || fail 'it opened the lock file'
}

begin '--test-post: one TEST line without a mention, straight out, and nothing else'
scene
touch "$S/down/grafana"
test_post --test-post
[[ "$RC" == 0 ]] || fail "exit status $RC, expected 0; stderr: $(cat "$S/err")"
[[ "$(cat "$S/out")" == 'Test post sent to Discord.' ]] || fail "stdout: $(cat "$S/out")"
[[ ! -s "$S/err" ]] || fail "stderr: $(cat "$S/err")"
[[ "$(posts)" == 1 ]] || fail "expected one post, got $(posts)"
[[ "$(last_post)" == "$TEST_TEXT" ]] || fail "the post is: $(last_post)"
[[ "$(last_post)" != *@here* && "$(last_post)" != *＠* ]] || fail 'the test line carries a mention'
post_call="$(grep -- '--data-binary' "$S/curl.log")"
[[ "$post_call" == *'--noproxy *'* ]] || fail 'the post does not pass --noproxy *'
[[ "$post_call" == *'-K -'* ]] || fail 'the post does not read its config from stdin'
grep -qF "$WEBHOOK" "$S/curl.log" && fail 'the webhook is on curl'\''s command line'
grep -qxF "url = \"$WEBHOOK\"" "$S/curl.stdin" 2>/dev/null || fail 'curl did not get the webhook on stdin'
grep -qF 'secret-token-xyz' "$LOG" "$S/out" "$S/err" && fail 'the webhook is in the log or the output'
[[ "$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')" == 1 ]] && grep -q '^\[INFO\] .*Test post sent' "$LOG" ||
  fail "expected one [INFO] line, log: $(cat "$LOG" 2>/dev/null)"
untouched
end

begin '--test-post with the lock held: posts anyway'
scene
echo 1 > "$S/flock-rc"
test_post --test-post
[[ "$RC" == 0 && "$(posts)" == 1 ]] || fail "exit status $RC and $(posts) posts, expected 0 and 1"
end

begin '--test-post, a failed post: exit 1, one line on stderr, a [WARN] and no [ERROR]'
scene
echo 22 > "$S/post-rc"
test_post --test-post
[[ "$RC" == 1 ]] || fail "exit status $RC, expected 1"
[[ "$(cat "$S/err")" == 'Test post failed: curl exit 22 (a deleted or rotated webhook answers 404 or 401).' ]] || fail "stderr: $(cat "$S/err")"
[[ ! -s "$S/out" ]] || fail "stdout: $(cat "$S/out")"
[[ "$(errors)" == 0 ]] || fail 'it logged an [ERROR], which pages through jelly-stack-cron-error'
grep -q '^\[WARN\] .*Test post failed: curl exit 22' "$LOG" || fail "no [WARN] line, log: $(cat "$LOG" 2>/dev/null)"
grep -qF 'secret-token-xyz' "$LOG" "$S/err" && fail 'the webhook is in the log or the output'
untouched
end

begin '--test-post without a webhook: exit 1, no curl call'
scene
printf 'TZ=Etc/UTC\nDISCORD_WEBHOOK_URL=\n' > "$S/srv/.env"
test_post --test-post
[[ "$RC" == 1 ]] || fail "exit status $RC, expected 1"
[[ "$(cat "$S/err")" == 'Test post failed: DISCORD_WEBHOOK_URL in .env is empty or no https address.' ]] || fail "stderr: $(cat "$S/err")"
[[ ! -s "$S/curl.log" ]] || fail 'it called curl'
[[ "$(errors)" == 0 ]] || fail 'it logged an [ERROR]'
end

begin '--test-post, .env unreadable: exit 1, names sudo'
scene
chmod 000 "$S/srv/.env"
if (( EUID == 0 )); then
  # Root reads it anyway: run it as nobody, who reads the copy and the stubs but writes nothing.
  chmod 755 "$S"
  PATH="$S/bin:$PATH" timeout 60 runuser -u nobody -- bash "$S/watchdog.sh" --test-post > "$S/out" 2> "$S/err"
  RC=$?
else
  test_post --test-post
fi
[[ "$RC" == 1 ]] || fail "exit status $RC, expected 1; stderr: $(cat "$S/err")"
[[ "$(cat "$S/err")" == "Test post failed: cannot read $S/srv/.env; run it with sudo." ]] || fail "stderr: $(cat "$S/err")"
[[ ! -s "$S/curl.log" ]] || fail 'it called curl'
# As nobody it can write no log at all, so the log is read here, not counted.
grep -q '^\[ERROR\]' "$LOG" 2>/dev/null && fail 'it logged an [ERROR]'
chmod 600 "$S/srv/.env"
end

begin 'any other argument: exit 64, usage on stderr, nothing run'
for args in --test '--test-post extra' --status -h; do
  scene
  IFS=' ' read -ra argv <<< "$args"
  test_post "${argv[@]}"
  [[ "$RC" == 64 ]] || fail "$args: exit status $RC, expected 64"
  grep -q '^Usage: .*alert-path-watchdog.sh \[--test-post\]' "$S/err" || fail "$args: no usage on stderr: $(cat "$S/err")"
  [[ "$(posts)" == 0 && ! -s "$LOG" ]] || fail "$args: it posted or logged"
  untouched
done
end

begin 'no argument: the cron run, as before'
scene
touch "$S/down/grafana"
test_post
[[ "$RC" == 0 && -s "$S/docker.log" && -d "$S/state/alert-path-watchdog" ]] || fail 'the run without an argument did not probe'
[[ "$(posts)" == 0 ]] || fail "it posted: $(last_post)"
end

begin 'cron runs it every 5 minutes as root, under its own lock only'
line="$(grep -E '^[^#].*/srv/jelly-stack/host/alert-path-watchdog\.sh$' "$CRON")"
[[ "$(grep -cE '^[^#].*/srv/jelly-stack/host/alert-path-watchdog\.sh$' "$CRON")" == 1 ]] || fail 'no single cron line runs /srv/jelly-stack/host/alert-path-watchdog.sh'
[[ "$line" =~ ^[0-9]+-59/5\ \*\ \*\ \*\ \*\ root\ /srv/ ]] || fail "not every 5 minutes as root, straight: $line"
[[ "$line" != *jelly-stack-docker.lock* ]] || fail 'it waits on the update lock, which the updates hold for up to 30 minutes'
end

echo
if (( FAILURES )); then
  echo "$FAILURES alert path watchdog check(s) failed."
  exit 1
fi
echo 'All alert path watchdog checks passed.'
