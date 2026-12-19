#!/bin/bash

# -------------------------------------------------------
# Test bed of the release updater's harnesses
#
# Sourced by update-release-test.sh, and through preflight-lib.sh by preflight-test.sh and
# apply-test.sh. It builds a throwaway release repository, the stubs, a scratch root the
# updater's fixed paths point into, and the helpers the cases call. A harness may set, before
# sourcing it:
#   JSU_NIGHTLY_PREFLIGHT=0   its copy of the updater skips the nightly preflight
#   JSU_NIGHTLY_APPLY=0       its copy stops at "would install" instead of installing
#   JSU_EXTRA_TOOLS           more tools the updater's PATH must find
#   fixture_extra()           adds files to the first release in $WORK and stages them
# -------------------------------------------------------

set -uo pipefail
# The updater refuses a .git that group or others can write, so the fixture must not depend on
# the caller's umask.
umask 022

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/host/update-release.sh"

# Every path below lives in this folder, so a failed mktemp must stop the run here.
SCRATCH="$(mktemp -d)" && [[ "$SCRATCH" == /?*/?* && -d "$SCRATCH" ]] \
  || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
BIN="$SCRATCH/bin"
KEYS="$SCRATCH/keys"
WORK="$SCRATCH/work"
BASE="$SCRATCH/base.git"
REMOTE="$SCRATCH/remote.git"
STACK_SRC="$SCRATCH/stack-src"
COPY="$SCRATCH/update-release.sh"
# The fixed paths of the copy, the same for every case, so the copy committed into the fixture
# repository is the one installed.
R="$SCRATCH/root"
ETC="$R/etc/jelly-stack"
STATE="$R/var/lib/jelly-stack"
STACK="$R/srv/jelly-stack"
INSTALLED="$R/usr/local/lib/jelly-stack/update-release.sh"
LOG="$R/var/log/update-release.log"
export JSU_T="$SCRATCH"
mkdir -p "$BIN" "$KEYS"
# The caller's PATH, before any stub folder goes in front. A stub that hands on to the real tool
# runs it with this PATH: when the tool found first is a wrapper (a shim, a guard) that looks up
# the next tool of its name on PATH, it must find the system's, not the stub that called it.
CALLER_PATH="$PATH"

# mktemp made the folder, and nothing else is ever in it.
cleanup() {
  [[ -n "$SCRATCH" && -d "$SCRATCH" ]] && rm -rf -- "$SCRATCH"
}
trap cleanup EXIT

# The harness's own git calls: no global or system config, so no hooks and no signing defaults
# of the machine leak in, and a fixed test identity.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
g() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@"; }

# =======================================================
#                        STUBS
# =======================================================

# ssh: logs its arguments, then serves $SCRATCH/remote-path with git upload-pack, as GitHub
# serves the repository the URL names, and only under the name the cases' remote file gives it.
# $SCRATCH/remote-path-N, when present, serves connection N instead. A file ssh-fail holding N
# makes connection N and later ones fail with the text in ssh-fail-text, or as an unreachable
# host.
cat > "$BIN/ssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/ssh.log"
for a in "$@"; do [[ "$a" == -G ]] && exit 0; done
n=$(( $(cat "$JSU_T/ssh-calls" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$JSU_T/ssh-calls"
if [[ -e "$JSU_T/ssh-fail" ]] && (( n >= $(cat "$JSU_T/ssh-fail") )); then
  cat "$JSU_T/ssh-fail-text" >&2 2>/dev/null \
    || echo 'ssh: connect to host github.com port 22: Connection timed out' >&2
  exit 255
fi
repo="$JSU_T/remote-path"
[[ -e "$JSU_T/remote-path-$n" ]] && repo="$JSU_T/remote-path-$n"
cmd="${!#}"
case "$cmd" in
  "git-upload-pack 'example/jelly-stack.git'"|"git-upload-pack '/example/jelly-stack.git'")
    exec git upload-pack "$(cat "$repo")" ;;
  # image-backup's repository, from ib-remote-path; a file ib-fail makes every call to it fail.
  "git-upload-pack 'example/image-backup.git'")
    if [[ -e "$JSU_T/ib-fail" ]]; then echo 'ssh: connect to host github.com port 22: Connection timed out' >&2; exit 255; fi
    exec git upload-pack "$(cat "$JSU_T/ib-remote-path")" ;;
  *) echo "ssh stub: unexpected command: $cmd" >&2; exit 1 ;;
esac
EOF
# curl: the updater must never call it. A call leaves a mark that fails the case.
cat > "$BIN/curl" <<'EOF'
#!/bin/bash
echo "$*" >> "$JSU_T/curl-called"
exit 1
EOF
# flock: logs its arguments. The updater holds each lock on its own descriptor: 9 the run lock,
# 8 the stack's update lock, 7 image-backup's lock. Each is free unless its file exists:
# lock-held, docker-lock-held, backup-lock-held.
cat > "$BIN/flock" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/flock.log"
case "${!#}" in
  9) [[ -e "$JSU_T/lock-held" ]] && exit 1 ;;
  8) [[ -e "$JSU_T/docker-lock-held" ]] && exit 1 ;;
  7) [[ -e "$JSU_T/backup-lock-held" ]] && exit 1 ;;
esac
# A case's script on-docker-lock runs once the update lock is taken: what changes while the run
# waited for it.
if [[ "${!#}" == 8 && -e "$JSU_T/on-docker-lock" ]]; then bash "$JSU_T/on-docker-lock"; fi
exit 0
EOF
# date: the real one, except the clock the install deadline reads, 05:00 unless the file clock
# holds another HHMM.
REAL_DATE="$(command -v date)"
{
  printf '#!/bin/bash\nREAL=%q\nCALLER_PATH=%q\n' "$REAL_DATE" "$CALLER_PATH"
  cat <<'EOF'
if [[ "$*" == +%H%M ]]; then
  cat "$JSU_T/clock" 2>/dev/null || echo 0500
  exit 0
fi
PATH="$CALLER_PATH" exec "$REAL" "$@"
EOF
} > "$BIN/date"
# sleep: returns at once, so the health gate's waits cost no time; logs what it was asked.
cat > "$BIN/sleep" <<'EOF'
#!/bin/bash
echo "$*" >> "$JSU_T/sleep.log"
EOF
# systemctl: logs its arguments; fails when systemctl-fails exists, and once for subcommand SUB
# when systemctl-fail-once-SUB exists.
cat > "$BIN/systemctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/systemctl.log"
if [[ -e "$JSU_T/systemctl-fail-once-${1:-}" ]]; then rm -f "$JSU_T/systemctl-fail-once-$1"; exit 1; fi
[[ ! -e "$JSU_T/systemctl-fails" ]]
EOF
# pgrep: finds a git process only while git-running exists.
cat > "$BIN/pgrep" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/pgrep.log"
[[ -e "$JSU_T/git-running" ]]
EOF
# chmod: the real one, except that the 0755 the install gives the new updater hangs while
# hang-at-finish exists: the point after the gate where a power cut is hardest to undo.
REAL_CHMOD="$(command -v chmod)"
{
  printf '#!/bin/bash\nREAL=%q\nCALLER_PATH=%q\n' "$REAL_CHMOD" "$CALLER_PATH"
  cat <<'EOF'
if [[ "${1:-}" == 0755 && -e "$JSU_T/hang-at-finish" ]]; then
  touch "$JSU_T/finish-reached"
  exec "$(cat "$JSU_T/real-sleep-path")" 30
fi
PATH="$CALLER_PATH" exec "$REAL" "$@"
EOF
} > "$BIN/chmod"
# The real sleep for the hangs, as a script of its own: the stub sleep above returns at once, and
# a sleep wrapper must not find it.
printf '#!/bin/bash\nPATH=%q exec %q "$@"\n' "$CALLER_PATH" "$(command -v sleep)" > "$SCRATCH/real-sleep"
echo "$SCRATCH/real-sleep" > "$SCRATCH/real-sleep-path"
# rm: the real one, except that removing the transaction hangs while hang-at-rm-transaction
# exists: the point where the state is written and the install is all but done.
REAL_RM="$(command -v rm)"
{
  printf '#!/bin/bash\nREAL=%q\nCALLER_PATH=%q\n' "$REAL_RM" "$CALLER_PATH"
  cat <<'EOF'
if [[ "${!#}" == */transaction && -e "$JSU_T/hang-at-rm-transaction" ]]; then
  touch "$JSU_T/rm-reached"
  exec "$(cat "$JSU_T/real-sleep-path")" 30
fi
PATH="$CALLER_PATH" exec "$REAL" "$@"
EOF
} > "$BIN/rm"
# systemd-run: logs its arguments, then runs the command after its options the way a transient
# unit would, with INVOCATION_ID and every --setenv variable set.
cat > "$BIN/systemd-run" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/systemd-run.log"
while [[ "${1:-}" == -* ]]; do
  if [[ "$1" == --setenv=*=* ]]; then export "${1#--setenv=}"; fi
  shift
done
INVOCATION_ID=stub-unit exec bash "$@"
EOF
# iptables: DOCKER-USER with the catch-all DROP for the three test subnets. A file drop-missing
# leaves one out of the next listing only.
cat > "$BIN/iptables" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/iptables.log"
echo '-N DOCKER-USER'
echo '-A DOCKER-USER -s 192.0.2.0/26 -j DROP'
if [[ -e "$JSU_T/drop-missing" ]]; then rm -f "$JSU_T/drop-missing"; else echo '-A DOCKER-USER -s 192.0.2.64/26 -j DROP'; fi
echo '-A DOCKER-USER -s 192.0.2.128/26 -j DROP'
EOF
# A verifier that calls every signature good, for the cases that try to swap it in.
cat > "$SCRATCH/fake-keygen" <<'EOF'
#!/bin/bash
case " $* " in
  *" find-principals "*) echo maintainer ;;
  *) echo 'Good "git" signature for maintainer with ED25519 key SHA256:forged' ;;
esac
EOF
# An fsmonitor hook that leaves a mark when git runs it.
cat > "$SCRATCH/fsmonitor" <<'EOF'
#!/bin/sh
touch "$JSU_T/fsmonitor-ran"
EOF
# bash: the real one, except for the updater's knock on GitHub's port, which never reaches the
# network here. The knock logs its host and port, and the port answers when port-answers exists.
REAL_BASH="$(command -v bash)"
{
  printf '#!%s\nREAL=%q\n' "$REAL_BASH" "$REAL_BASH"
  cat <<'EOF'
if [[ "${1:-}" == -c && "${3:-}" == port-probe ]]; then
  printf '%s %s\n' "${4:-}" "${5:-}" >> "$JSU_T/probe.log"
  [[ -e "$JSU_T/port-answers" ]]
  exit
fi
exec "$REAL" "$@"
EOF
} > "$BIN/bash"
chmod +x "$BIN/ssh" "$BIN/curl" "$BIN/flock" "$BIN/bash" "$BIN/date" "$BIN/sleep" "$BIN/systemctl" \
  "$BIN/systemd-run" "$BIN/iptables" "$BIN/pgrep" "$BIN/chmod" "$BIN/rm" "$SCRATCH/real-sleep" "$SCRATCH/fake-keygen" "$SCRATCH/fsmonitor"
# A folder a caller could put first on PATH, with that verifier under the name git runs.
mkdir -p "$SCRATCH/caller-bin"
cp "$SCRATCH/fake-keygen" "$SCRATCH/caller-bin/ssh-keygen"

# =======================================================
#                       FIXTURE
# =======================================================

# The folders that hold the tools the updater runs on this system, in place of the fixed system
# folders of its PATH line: git lives elsewhere on some systems. The caller's PATH stays out, as
# in the real script.
TOOL_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# shellcheck disable=SC2086  # JSU_EXTRA_TOOLS is a list of names.
for tool in git ssh-keygen timeout awk sed grep date cmp find tr cut sort ${JSU_EXTRA_TOOLS:-}; do
  dir="$(dirname "$(command -v "$tool")")"
  [[ ":$TOOL_PATH:" == *":$dir:"* ]] || TOOL_PATH="$TOOL_PATH:$dir"
done

# The script with its twelve fixed lines moved into the scratch folder. Matched as whole lines,
# so a changed line fails here instead of letting a run touch the real paths. JSU_NIGHTLY_PREFLIGHT
# and JSU_NIGHTLY_APPLY at 0 each turn one more line off.
make_copy() {
  awk -v bin="$BIN" -v r="$R" -v tools="$TOOL_PATH" -v off="${JSU_NIGHTLY_PREFLIGHT:-1}" \
      -v aoff="${JSU_NIGHTLY_APPLY:-1}" '
    off == "0" && $0 == "NIGHTLY_PREFLIGHT=1" { print "NIGHTLY_PREFLIGHT=0"; o++; next }
    aoff == "0" && $0 == "NIGHTLY_APPLY=1" { print "NIGHTLY_APPLY=0"; a++; next }
    $0 == "DOCKER_LOCK=\"/var/lock/jelly-stack-docker.lock\"" { print "DOCKER_LOCK=\"" r "/var/lock/jelly-stack-docker.lock\""; n++; next }
    $0 == "BACKUP_LOCK=\"/run/image-backup.lock\"" { print "BACKUP_LOCK=\"" r "/run/image-backup.lock\""; n++; next }
    $0 == "CRON_DIR=\"/etc/cron.d\"" { print "CRON_DIR=\"" r "/etc/cron.d\""; n++; next }
    $0 == "UNIT_DIR=\"/etc/systemd/system\"" { print "UNIT_DIR=\"" r "/etc/systemd/system\""; n++; next }
    $0 == "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" { print "PATH=" bin ":" tools; n++; next }
    $0 == "LOGFILE=\"/var/log/update-release.log\"" { print "LOGFILE=\"" r "/var/log/update-release.log\""; n++; next }
    $0 == "ETC_DIR=\"/etc/jelly-stack\"" { print "ETC_DIR=\"" r "/etc/jelly-stack\""; n++; next }
    $0 == "STATE_DIR=\"/var/lib/jelly-stack\"" { print "STATE_DIR=\"" r "/var/lib/jelly-stack\""; n++; next }
    $0 == "STACK_DIR=\"/srv/jelly-stack\"" { print "STACK_DIR=\"" r "/srv/jelly-stack\""; n++; next }
    $0 == "INSTALLED_COPY=\"/usr/local/lib/jelly-stack/update-release.sh\"" { print "INSTALLED_COPY=\"" r "/usr/local/lib/jelly-stack/update-release.sh\""; n++; next }
    $0 == "RUN_LOCK=\"/run/jelly-stack-update-release.lock\"" { print "RUN_LOCK=\"" r "/run/update-release.lock\""; n++; next }
    $0 == "IB_DIR=\"/opt/image-backup\"" { print "IB_DIR=\"" r "/opt/image-backup\""; n++; next }
    { print }
    END {
      if (n != 12) { print "replaced " n + 0 " of the 12 fixed lines" > "/dev/stderr"; exit 1 }
      if (off == "0" && o != 1) { print "no NIGHTLY_PREFLIGHT=1 line to turn off" > "/dev/stderr"; exit 1 }
      if (aoff == "0" && a != 1) { print "no NIGHTLY_APPLY=1 line to turn off" > "/dev/stderr"; exit 1 }
    }' "$SCRIPT" > "$COPY"
}

if [[ ! -f "$SCRIPT" ]] || ! make_copy; then
  echo 'FAIL  copy: host/update-release.sh is missing, or one of its fixed lines changed; update make_copy'
  exit 1
fi

ssh-keygen -q -t ed25519 -N '' -C release -f "$KEYS/release"
ssh-keygen -q -t ed25519 -N '' -C mallory -f "$KEYS/mallory"
printf 'maintainer namespaces="git" %s\n' "$(cat "$KEYS/release.pub")" > "$KEYS/allowed_signers"

# Sign an annotated tag NAME on COMMIT with MESSAGE, by KEY (release or mallory), in $WORK.
seal() {
  local name="$1" commit="$2" message="$3" key="${4:-release}"
  g -C "$WORK" -c gpg.format=ssh -c user.signingKey="$KEYS/$key" tag -s -m "$message" "$name" "$commit"
}

# Commit a release VER on main in $WORK, with VERSION holding VERSION_TEXT (VER by default), and
# tag it vVER the way publishing a release does: a lightweight tag.
release_commit() {
  local ver="$1" text="${2:-$1}"
  printf '%s\n' "$text" > "$WORK/VERSION"
  g -C "$WORK" add VERSION
  g -C "$WORK" commit -q -m "release $ver"
  g -C "$WORK" tag "v$ver"
}

# A whole release: commit, tag and seal, as the owner makes them.
release() {
  release_commit "$1"
  seal "seal/v$1" "v$1" "jelly-stack v$1"
}

push() { g -C "$WORK" push -q "$1" main --tags 2>/dev/null; }

g init -q "$WORK"
mkdir -p "$WORK/host"
cp "$COPY" "$WORK/host/update-release.sh"
printf 'jelly-stack test fixture\n' > "$WORK/README.md"
g -C "$WORK" add host/update-release.sh README.md
if declare -F fixture_extra > /dev/null; then fixture_extra; fi
release 1.0.0
g init -q --bare "$BASE"
if ! push "$BASE"; then
  echo 'FAIL  setup: the fixture push failed'
  exit 1
fi
V100="$(g -C "$WORK" rev-parse 'v1.0.0^{commit}')"

# The stack checkout as the bootstrap leaves it: detached at v1.0.0.
g clone -q "$BASE" "$STACK_SRC"
g -C "$STACK_SRC" checkout -q --detach "$V100"

# =======================================================
#                       CHECKS
# =======================================================

FAILURES=0
SKIPS=0
CASE=''
CASE_OK=1

# Start a case: a fresh copy of the base repository as the remote, a fresh root with the
# trust anchor and the remote file, and the installed updater. Releases a case adds go to
# $WORK first; push_case publishes them to this case's remote.
begin() {
  CASE="$1"
  CASE_OK=1
  rm -rf -- "$R" "$REMOTE" "$SCRATCH/remote2.git" "$SCRATCH"/remote-path-* "$SCRATCH/ssh.log" \
    "$SCRATCH/ssh-calls" "$SCRATCH/ssh-fail" "$SCRATCH/ssh-fail-text" "$SCRATCH/curl-called" \
    "$SCRATCH/lock-held" "$SCRATCH/fsmonitor-ran" "$SCRATCH/out" "$SCRATCH/probe.log" \
    "$SCRATCH/port-answers" "$SCRATCH/flock.log" "$SCRATCH/docker-lock-held" "$SCRATCH/ib-fail" \
    "$SCRATCH/backup-lock-held" "$SCRATCH/clock" "$SCRATCH/sleep.log" "$SCRATCH/systemctl.log" \
    "$SCRATCH/systemctl-fails" "$SCRATCH/systemd-run.log" "$SCRATCH/iptables.log" \
    "$SCRATCH/drop-missing" "$SCRATCH/on-docker-lock" "$BIN/git" "$SCRATCH"/systemctl-fail-once-* \
    "$SCRATCH/pgrep.log" "$SCRATCH/git-running" "$SCRATCH/hang-at-finish" "$SCRATCH/finish-reached" \
    "$SCRATCH/hang-at-rm-transaction" "$SCRATCH/rm-reached"
  g -C "$WORK" checkout -q main 2>/dev/null
  g -C "$WORK" reset -q --hard "$V100"
  g -C "$WORK" tag -l | while read -r t; do g -C "$WORK" tag -d "$t" >/dev/null; done
  g -C "$WORK" fetch -q "$BASE" 'refs/tags/*:refs/tags/*'
  cp -r "$BASE" "$REMOTE"
  printf '%s\n' "$REMOTE" > "$SCRATCH/remote-path"
  mkdir -p "$ETC" "$STATE" "$R/var/log" "$R/run" "$R/var/lock" "$R/etc/cron.d" "$R/etc/systemd/system" \
    "$(dirname "$INSTALLED")" "$(dirname "$STACK")"
  cp "$KEYS/allowed_signers" "$ETC/allowed_signers"
  printf 'git@github.com:example/jelly-stack.git\n' > "$ETC/remote"
  printf 'not a real key\n' > "$ETC/deploy_key"
  printf 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl\n' \
    > "$ETC/known_hosts"
  cp "$COPY" "$INSTALLED"
  cp -r "$STACK_SRC" "$STACK"
}

# Publish what $WORK holds to this case's remote, every tag included.
push_case() { push "$REMOTE" || fail 'the fixture push failed'; }

# Record v1.0.0 as installed, the way --record writes it.
seed_installed() {
  local ver="${1:-1.0.0}" commit="${2:-$V100}"
  {
    echo "version=$ver"
    echo "commit=$commit"
    echo "recorded=2000-01-01 00:00:00"
  } > "$STATE/jelly-stack.state"
  {
    echo "jelly-stack refs/tags/v$ver $(g -C "$REMOTE" rev-parse "refs/tags/v$ver")"
    echo "jelly-stack refs/tags/seal/v$ver $(g -C "$REMOTE" rev-parse "refs/tags/seal/v$ver")"
  } > "$STATE/seen-tags"
}

# Run the copy with "$@"; RC gets its exit status. Bounded, so a hang fails the case: by
# RUN_UR_LIMIT seconds, 120 unless the harness sets more.
run_ur() {
  timeout "${RUN_UR_LIMIT:-120}" bash "$COPY" "$@" > "$SCRATCH/out" 2>&1
  RC=$?
  [[ "$RC" != 124 ]] || fail "the run did not end within ${RUN_UR_LIMIT:-120}s"
}

fail() {
  echo "FAIL  $CASE: $*"
  FAILURES=$(( FAILURES + 1 ))
  CASE_OK=0
}

# A case this system cannot run, said instead of passed.
skipped() {
  echo "SKIP  $CASE: $*"
  SKIPS=$(( SKIPS + 1 ))
}

# Checks every case makes: no curl, and every log line in the house format.
end() {
  [[ ! -e "$SCRATCH/curl-called" ]] || fail "the run called curl: $(cat "$SCRATCH/curl-called")"
  if [[ -f "$LOG" ]] && grep -qvE '^\[(INFO|WARN|ERROR)\] +\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] ' "$LOG"; then
    fail "a log line is not in the house format: $(grep -vE '^\[(INFO|WARN|ERROR)\] +\[' "$LOG" | head -n 1)"
  fi
  if (( CASE_OK )); then
    echo "PASS  $CASE"
  else
    sed 's/^/      /' "$SCRATCH/out" | tail -n 12
  fi
}

expect_rc() { [[ "$RC" == "$1" ]] || fail "exit status $RC, expected $1"; }
expect_log() { grep -qF -- "$1" "$LOG" 2>/dev/null || fail "the log lacks: $1"; }
expect_no_log() { ! grep -qF -- "$1" "$LOG" 2>/dev/null || fail "the log has: $1"; }
expect_out() { grep -qF -- "$1" "$SCRATCH/out" || fail "the output lacks: $1"; }
expect_error() { grep -qE '^\[ERROR\] .*'"$1" "$LOG" 2>/dev/null || fail "no [ERROR] line matching: $1"; }
expect_no_error() { ! grep -q '^\[ERROR\]' "$LOG" 2>/dev/null || fail "the log has an [ERROR]: $(grep -m 1 '^\[ERROR\]' "$LOG")"; }
expect_warn() { grep -qE '^\[WARN\] +.*'"$1" "$LOG" 2>/dev/null || fail "no [WARN] line matching: $1"; }
expect_complete() { expect_log 'Release check complete:'; }
expect_incomplete() { expect_no_log 'Release check complete:'; }
expect_would() { expect_log "jelly-stack: would install v$1"; }
expect_no_install() { expect_no_log 'would install'; }
expect_local_tags() {
  local t
  for t in "$@"; do
    [[ "$(g -C "$STACK" rev-parse "refs/tags/$t" 2>/dev/null)" == "$(g -C "$REMOTE" rev-parse "refs/tags/$t")" ]] \
      || fail "the checkout lacks the verified tag $t"
  done
}
state_value() { sed -n "s/^$1=//p" "$STATE/jelly-stack.state" 2>/dev/null; }
# True when a write bit that chmod gave PATH shows, which some file systems on Windows ignore.
writable_by_others() { [[ -n "$(find "$1" -maxdepth 0 -perm /022 2>/dev/null)" ]]; }
