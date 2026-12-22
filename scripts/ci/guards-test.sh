#!/bin/bash

# -------------------------------------------------------
# Guards harness
#
# Runs update-containers.sh and the four watchdogs once each from a copy whose fixed paths point
# into a scratch folder, against stubs for docker, flock, curl and update-firewall.sh. With an unfinished install of
# the release updater, the container update logs an [ERROR] and the three repairing watchdogs
# stay silent, and none of them calls Docker; without one, each goes on to Docker. The alert path
# watchdog probes either way and only asks Docker. It also checks the function that folds a
# command's output into the log, in every script that has it. Needs no root and no Docker.
# Exits 1 on a failed check.
#
#   bash scripts/ci/guards-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT
mkdir -p "$S/bin" "$S/log" "$S/run" "$S/state" "$S/stack/host"

# docker: every call is logged and answers as a healthy stack would.
cat > "$S/bin/docker" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$S/docker.log"
case "\$1" in
  inspect) echo running ;;
esac
exit 0
EOF
# flock and curl: every call is logged, so a case can tell the stub ran and not the real tool.
for tool in flock curl; do
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 0\n' "$S/$tool.log" > "$S/bin/$tool"
done
chmod +x "$S/bin/docker" "$S/bin/flock" "$S/bin/curl"
# update-firewall.sh, which the Squid watchdog runs from the stack's folder: every call is logged,
# and the rules it says it applied match the addresses it finds, so nothing needs a repair.
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s"\necho squid=192.0.2.2\n' "$S/firewall.log" > "$S/stack/host/update-firewall.sh"

FAILURES=0
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }

# The stubs come first in each copy's own PATH line, also where /usr/sbin is /usr/bin, as on
# systems with merged sbin: there the line would put the real curl and flock before them.
PATH_EDIT="s|^PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\\\$PATH\$|PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH|"
stubs_first() {
  grep -qxF "PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH" "$S/$1" || { echo "FAIL  $1: no PATH line to put the stubs first"; FAILURES=$(( FAILURES + 1 )); }
}

# No code line of a copy may still name the real stack folder: a script or .env there would be used.
no_real_stack() {
  local left
  left="$(grep -vE '^[[:space:]]*#' "$S/$1" | grep -F '/srv/jelly-stack')"
  [[ -z "$left" ]] || { echo "FAIL  $1 still names the real stack folder: $left"; FAILURES=$(( FAILURES + 1 )); }
}

# A copy of host/SCRIPT with its log, lock, state and transaction paths in the scratch folder.
# The transaction line is matched whole, so a changed guard fails here.
copy_of() {
  local script="$1" out="$S/$1"
  sed -e "s|\"/var/log/|\"$S/log/|; s|\"/run/|\"$S/run/|; s|^cd /srv/jelly-stack\$|cd \"$S/stack\"|" \
      -e "s|^TRANSACTION=\"/var/lib/jelly-stack/transaction\"\$|TRANSACTION=\"$S/state/transaction\"|" \
      -e "s|^STACKDIR=\"/srv/jelly-stack\"\$|STACKDIR=\"$S/stack\"|" \
      -e "$PATH_EDIT" "$ROOT/host/$script" > "$out"
  stubs_first "$script"
  no_real_stack "$script"
  grep -qxF "TRANSACTION=\"$S/state/transaction\"" "$out" || { echo "FAIL  $script: no TRANSACTION line to point at the scratch folder"; FAILURES=$(( FAILURES + 1 )); }
}

# Run the copy of SCRIPT once, with or without a transaction; RC gets its exit status.
run_once() {
  local script="$1" with="$2"
  rm -rf -- "${S:?}/log"/* "${S:?}/run"/* "$S/docker.log" "$S/flock.log" "$S/curl.log" "$S/firewall.log" "$S/state/transaction"
  if [[ "$with" == with ]]; then printf 'version=1.1.0\nwas=1.0.0\n' > "$S/state/transaction"; fi
  PATH="$S/bin:$PATH" timeout 60 bash "$S/$script" > "$S/out" 2>&1
  RC=$?
}

for script in update-containers.sh squid-watchdog.sh pihole-exporter-watchdog.sh mount-watchdog.sh; do
  copy_of "$script"
  log="$S/log/${script%.sh}.log"

  CASE="$script with an unfinished install"; CASE_OK=1
  run_once "$script" with
  [[ ! -s "$S/docker.log" ]] || fail "it called Docker: $(head -n 1 "$S/docker.log")"
  if [[ "$script" == update-containers.sh ]]; then
    [[ "$RC" == 1 ]] || fail "exit status $RC, expected 1"
    grep -qE '^\[ERROR\] .*an install of a release did not finish' "$log" 2>/dev/null || fail 'no [ERROR] line about the install'
  else
    [[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
    [[ ! -s "$log" ]] || fail "it logged: $(head -n 1 "$log")"
  fi
  (( CASE_OK )) && echo "PASS  $CASE"

  CASE="$script without one"; CASE_OK=1
  run_once "$script" without
  [[ -s "$S/docker.log" ]] || fail 'it never reached Docker, so the guard stops it always'
  # Cron takes the container update's lock, so only that script calls no flock.
  [[ "$script" == update-containers.sh || -s "$S/flock.log" ]] || fail 'the flock stub never ran, so the real one did'
  if [[ "$script" == squid-watchdog.sh ]]; then
    [[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
    [[ "$(cat "$S/firewall.log" 2>/dev/null | tr '\n' ' ')" == '--fingerprint --applied ' ]] ||
      fail "the update-firewall.sh stub should get --fingerprint, then --applied; it got: $(cat "$S/firewall.log" 2>/dev/null | tr '\n' ' ')"
  fi
  if [[ "$script" == pihole-exporter-watchdog.sh ]]; then
    grep -qF 'http://running:9617/metrics' "$S/curl.log" 2>/dev/null || fail 'the curl stub never got the probe, so the real curl did'
  fi
  (( CASE_OK )) && echo "PASS  $CASE"
done

# The alert path watchdog has no such guard on purpose: an install that needs repair while
# Grafana is down must still be heard. With or without one, it probes and only asks Docker.
sed -e "s|\"/var/log/|\"$S/log/|; s|\"/run/|\"$S/run/|" \
    -e "s|^ENV_FILE=\"/srv/jelly-stack/.env\"\$|ENV_FILE=\"$S/stack/.env\"|" \
    -e "s|^STATEDIR=\"/var/lib/jelly-stack/|STATEDIR=\"$S/state/|" \
    -e "$PATH_EDIT" "$ROOT/host/alert-path-watchdog.sh" > "$S/alert-path-watchdog.sh"
stubs_first alert-path-watchdog.sh
no_real_stack alert-path-watchdog.sh
for with in with without; do
  CASE="alert-path-watchdog.sh $with an unfinished install"; CASE_OK=1
  run_once alert-path-watchdog.sh "$with"
  [[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
  [[ -s "$S/docker.log" ]] || fail 'it never asked Docker, so it probed nothing'
  [[ -s "$S/flock.log" && -s "$S/curl.log" ]] || fail 'the flock or curl stub never ran, so the real one did'
  bad="$(grep -vE '^(info|inspect)( |$)' "$S/docker.log" 2>/dev/null)"
  [[ -z "$bad" ]] || fail "it called docker $bad"
  (( CASE_OK )) && echo "PASS  $CASE"
done

# Each script's run_logged under the script's own shell options: a blank last line is skipped and
# is no failure, and a command that fails still ends the run.
for script in $(cd "$ROOT/host" && grep -l '^run_logged() {$' ./*.sh); do
  script="${script#./}"
  CASE="$script: run_logged passes a blank last line, and stops at a command that fails"; CASE_OK=1
  {
    printf 'set -Eeuo pipefail\ninfo() { echo "$*"; }\n'
    sed -n '/^run_logged() {$/,/^}$/p' "$ROOT/host/$script"
    printf 'run_logged GOOD printf "one\\n\\n"\necho after\nrun_logged BAD false\necho never\n'
  } > "$S/run-logged.sh"
  out="$(bash "$S/run-logged.sh" 2>&1)"
  RC=$?
  [[ "$RC" == 1 && "$out" == $'[GOOD] one\nafter' ]] || fail "exit status $RC, and it printed: ${out//$'\n'/, }"
  (( CASE_OK )) && echo "PASS  $CASE"
done

echo
if (( FAILURES )); then
  echo "$FAILURES guard check(s) failed."
  exit 1
fi
echo 'All guard checks passed.'
