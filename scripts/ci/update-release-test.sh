#!/bin/bash

# -------------------------------------------------------
# Release updater harness
#
# Runs host/update-release.sh against a throwaway release repository: SSH keys made by
# ssh-keygen, releases tagged the way GitHub tags a published release, and seals signed the
# way the owner signs them. A stub ssh serves that repository through git upload-pack, so the
# script's own transport runs, offline. Needs no root, no network and no Docker, so
# check-local.sh runs it too: the script runs from a copy whose fixed paths point into a
# scratch folder. Exits 1 on a failed check.
#
#   bash scripts/ci/update-release-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/host/update-release.sh"

SCRATCH="$(mktemp -d)"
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
# serves the repository the URL names. A file ssh-fail makes it fail as an unreachable host.
cat > "$BIN/ssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$JSU_T/ssh.log"
for a in "$@"; do [[ "$a" == -G ]] && exit 0; done
if [[ -e "$JSU_T/ssh-fail" ]]; then
  echo 'ssh: connect to host github.com port 22: Connection timed out' >&2
  exit 255
fi
cmd="${!#}"
case "$cmd" in
  git-upload-pack*) exec git upload-pack "$(cat "$JSU_T/remote-path")" ;;
  *) echo "ssh stub: unexpected command: $cmd" >&2; exit 1 ;;
esac
EOF
# curl: the updater must never call it. A call leaves a mark that fails the case.
cat > "$BIN/curl" <<'EOF'
#!/bin/bash
echo "$*" >> "$JSU_T/curl-called"
exit 1
EOF
# flock: the run lock is free unless a file lock-held exists.
cat > "$BIN/flock" <<'EOF'
#!/bin/bash
[[ -e "$JSU_T/lock-held" ]] && exit 1
exit 0
EOF
chmod +x "$BIN/ssh" "$BIN/curl" "$BIN/flock"

# =======================================================
#                       FIXTURE
# =======================================================

# The script with its seven fixed lines moved into the scratch folder. Matched as whole lines,
# so a changed line fails here instead of letting a run touch the real paths.
make_copy() {
  awk -v bin="$BIN" -v r="$R" '
    $0 == "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:$PATH" { print "PATH=" bin ":$PATH"; n++; next }
    $0 == "LOGFILE=\"/var/log/update-release.log\"" { print "LOGFILE=\"" r "/var/log/update-release.log\""; n++; next }
    $0 == "ETC_DIR=\"/etc/jelly-stack\"" { print "ETC_DIR=\"" r "/etc/jelly-stack\""; n++; next }
    $0 == "STATE_DIR=\"/var/lib/jelly-stack\"" { print "STATE_DIR=\"" r "/var/lib/jelly-stack\""; n++; next }
    $0 == "STACK_DIR=\"/srv/jelly-stack\"" { print "STACK_DIR=\"" r "/srv/jelly-stack\""; n++; next }
    $0 == "INSTALLED_COPY=\"/usr/local/lib/jelly-stack/update-release.sh\"" { print "INSTALLED_COPY=\"" r "/usr/local/lib/jelly-stack/update-release.sh\""; n++; next }
    $0 == "RUN_LOCK=\"/run/jelly-stack-update-release.lock\"" { print "RUN_LOCK=\"" r "/run/update-release.lock\""; n++; next }
    { print }
    END { if (n != 7) { print "replaced " n + 0 " of the 7 fixed lines" > "/dev/stderr"; exit 1 } }' "$SCRIPT" > "$COPY"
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
release 1.0.0
g init -q --bare "$BASE"
push "$BASE"
V100="$(g -C "$WORK" rev-parse 'v1.0.0^{commit}')"

# The stack checkout as the bootstrap leaves it: detached at v1.0.0.
g clone -q "$BASE" "$STACK_SRC"
g -C "$STACK_SRC" checkout -q --detach "$V100"

# =======================================================
#                       CHECKS
# =======================================================

FAILURES=0
CASE=''
CASE_OK=1

# Start a case: a fresh copy of the base repository as the remote, a fresh root with the
# trust anchor and the remote file, and the installed updater. Releases a case adds go to
# $WORK first; push_case publishes them to this case's remote.
begin() {
  CASE="$1"
  CASE_OK=1
  rm -rf -- "$R" "$REMOTE" "$SCRATCH/ssh.log" "$SCRATCH/curl-called" "$SCRATCH/lock-held" \
    "$SCRATCH/ssh-fail" "$SCRATCH/out"
  g -C "$WORK" checkout -q main 2>/dev/null
  g -C "$WORK" reset -q --hard "$V100"
  g -C "$WORK" tag -l | while read -r t; do g -C "$WORK" tag -d "$t" >/dev/null; done
  g -C "$WORK" fetch -q "$BASE" 'refs/tags/*:refs/tags/*'
  cp -r "$BASE" "$REMOTE"
  printf '%s\n' "$REMOTE" > "$SCRATCH/remote-path"
  mkdir -p "$ETC" "$STATE" "$R/var/log" "$R/run" "$(dirname "$INSTALLED")" "$(dirname "$STACK")"
  cp "$KEYS/allowed_signers" "$ETC/allowed_signers"
  printf 'git@github.com:example/jelly-stack.git\n' > "$ETC/remote"
  printf 'not a real key\n' > "$ETC/deploy_key"
  printf 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl\n' \
    > "$ETC/known_hosts"
  cp "$COPY" "$INSTALLED"
  cp -r "$STACK_SRC" "$STACK"
}

# Publish what $WORK holds to this case's remote, every tag included.
push_case() { push "$REMOTE"; }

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

# Run the copy with "$@"; RC gets its exit status. Bounded, so a hang fails the case.
run_ur() {
  timeout 120 bash "$COPY" "$@" > "$SCRATCH/out" 2>&1
  RC=$?
  [[ "$RC" != 124 ]] || fail 'the run did not end within 120s'
}

fail() {
  echo "FAIL  $CASE: $*"
  FAILURES=$(( FAILURES + 1 ))
  CASE_OK=0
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
expect_warn() { grep -qE '^\[WARN\] +.*'"$1" "$LOG" 2>/dev/null || fail "no [WARN] line matching: $1"; }
expect_complete() { expect_log 'Release check complete:'; }
expect_incomplete() { expect_no_log 'Release check complete:'; }
expect_would() { expect_log "jelly-stack: would install v$1"; }
expect_no_install() { expect_no_log 'would install'; }
state_value() { sed -n "s/^$1=//p" "$STATE/jelly-stack.state" 2>/dev/null; }

begin '--status with nothing recorded'
run_ur --status
expect_rc 0
expect_out 'jelly-stack: no version recorded'
[[ ! -e "$LOG" ]] || fail '--status wrote the log'
end

begin '--record v1.0.0 at a clean checkout'
run_ur --record v1.0.0
expect_rc 0
[[ "$(state_value version)" == 1.0.0 ]] || fail "state version is '$(state_value version)'"
[[ "$(state_value commit)" == "$V100" ]] || fail 'state commit is not v1.0.0'
grep -q "^jelly-stack refs/tags/seal/v1.0.0 $(g -C "$REMOTE" rev-parse refs/tags/seal/v1.0.0)$" "$STATE/seen-tags" 2>/dev/null \
  || fail 'seen-tags lacks the seal'
grep -q '^jelly-stack refs/tags/v1.0.0 ' "$STATE/seen-tags" 2>/dev/null || fail 'seen-tags lacks the release tag'
grep -q 'recorded v1.0.0' "$STATE/history" 2>/dev/null || fail 'history lacks the record'
[[ "$(g -C "$STACK" rev-parse refs/tags/seal/v1.0.0 2>/dev/null)" == "$(g -C "$REMOTE" rev-parse refs/tags/seal/v1.0.0)" ]] \
  || fail 'the checkout lacks the verified seal tag'
expect_log 'recorded v1.0.0'
end

begin '--status after a record'
run_ur --record v1.0.0
run_ur --status
expect_rc 0
expect_out 'jelly-stack: v1.0.0 installed'
end

begin '--record refuses a checkout at another commit'
release 1.1.0; push_case
g -C "$STACK" fetch -q "$REMOTE" 'refs/tags/v1.1.0:refs/tags/v1.1.0'
g -C "$STACK" checkout -q --detach v1.1.0
run_ur --record v1.0.0
expect_rc 1
expect_error 'HEAD'
[[ ! -e "$STATE/jelly-stack.state" ]] || fail 'a refused record wrote the state'
end

begin '--record refuses a changed tracked file'
printf 'changed\n' >> "$STACK/README.md"
run_ur --record v1.0.0
expect_rc 1
expect_error 'changed'
[[ ! -e "$STATE/jelly-stack.state" ]] || fail 'a refused record wrote the state'
end

begin '--record refuses when a version is recorded'
seed_installed
run_ur --record v1.0.0
expect_rc 1
expect_error 'already recorded'
end

begin 'nightly: nothing newer'
seed_installed
run_ur
expect_rc 0
expect_no_install
expect_log 'jelly-stack: v1.0.0 installed, v1.0.0 the newest sealed release'
expect_complete
end

begin 'nightly: a sealed minor'
release 1.1.0; push_case
seed_installed
run_ur
expect_rc 0
expect_would 1.1.0
expect_complete
grep -q '^jelly-stack refs/tags/seal/v1.1.0 ' "$STATE/seen-tags" || fail 'seen-tags lacks seal/v1.1.0'
[[ "$(state_value version)" == 1.0.0 ]] || fail 'the report-only run changed the state'
[[ "$(g -C "$STACK" rev-parse HEAD)" == "$V100" ]] || fail 'the report-only run moved HEAD'
end

begin 'nightly: --check does the same'
release 1.1.0; push_case
seed_installed
run_ur --check
expect_rc 0
expect_would 1.1.0
expect_complete
end

begin 'nightly: jump to the newest'
release 1.1.0; release 1.2.0; push_case
seed_installed
run_ur
expect_would 1.2.0
expect_no_log 'would install v1.1.0'
end

begin 'nightly: a lower or equal version is ignored'
release 1.1.0; release 1.2.0; push_case
seed_installed 1.2.0 "$(g -C "$WORK" rev-parse 'v1.2.0^{commit}')"
g -C "$STACK" fetch -q "$REMOTE" 'refs/tags/v1.2.0:refs/tags/v1.2.0'
g -C "$STACK" checkout -q --detach v1.2.0
cp "$COPY" "$INSTALLED"
run_ur
expect_rc 0
expect_no_install
expect_complete
end

begin 'nightly: a major is reported while the newest minor is chosen'
release 1.1.0; release 2.0.0; push_case
seed_installed
run_ur
expect_rc 0
expect_would 1.1.0
expect_warn 'v2.0.0 is a major release'
expect_complete
end

begin 'nightly: a pending major turns into an error on the seventh night'
release 2.0.0; push_case
seed_installed
printf '%s\tmajor jelly-stack v2.0.0\n' "$(date -d '6 days ago' +%F)" > "$STATE/notices"
run_ur
expect_error 'v2.0.0 is a major release'
expect_complete
end

begin 'hold: a warning, and nothing chosen'
release 1.1.0; push_case
seed_installed
touch "$ETC/hold"
run_ur
expect_rc 0
expect_warn 'hold file'
expect_no_install
expect_complete
end

begin 'hold: an error from the seventh night'
seed_installed
touch "$ETC/hold"
printf '%s\thold\n' "$(date -d '6 days ago' +%F)" > "$STATE/notices"
run_ur
expect_error 'hold file'
end

begin 'skip: a skipped release is passed over'
release 1.1.0; push_case
seed_installed
printf '# withdrawn\njelly-stack v1.1.0\n' > "$ETC/skip"
run_ur
expect_rc 0
expect_no_install
expect_complete
end

begin 'failed: a failed release is never retried'
release 1.1.0; push_case
seed_installed
printf 'jelly-stack v1.1.0 2000-01-01 GATE\n' > "$STATE/failed"
run_ur
expect_no_install
expect_complete
end

begin 'an unsealed release: a warning, then an error on the third night'
release_commit 1.1.0; push_case
seed_installed
run_ur
expect_rc 0
expect_warn 'v1.1.0 has no seal'
expect_no_install
expect_complete
printf '%s\tunsealed jelly-stack v1.1.0\n' "$(date -d '2 days ago' +%F)" > "$STATE/notices"
run_ur
expect_error 'v1.1.0 has no seal'
end

begin 'a seal without a release: a warning'
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0'
g -C "$WORK" tag -d v1.1.0 >/dev/null
push_case
seed_installed
run_ur
expect_warn 'seal/v1.1.0 has no release'
expect_no_install
end

refused() {
  expect_rc 1
  expect_error "$1"
  expect_no_install
  expect_incomplete
  ! grep -q 'v1.1.0' "$STATE/seen-tags" || fail 'a refused release went into seen-tags'
  [[ -z "$(g -C "$STACK" tag -l v1.1.0 seal/v1.1.0)" ]] || fail 'a refused release left a local tag'
}

begin 'refused: a lightweight seal'
release_commit 1.1.0
g -C "$WORK" tag seal/v1.1.0 v1.1.0
push_case; seed_installed; run_ur
refused 'not an annotated tag'
end

begin 'refused: an unsigned seal'
release_commit 1.1.0
g -C "$WORK" tag -a -m 'jelly-stack v1.1.0' seal/v1.1.0 v1.1.0
push_case; seed_installed; run_ur
refused 'signature'
end

begin 'refused: a seal by another key'
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0' mallory
push_case; seed_installed; run_ur
refused 'signature'
end

begin "refused: a seal with another message"
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.1'
push_case; seed_installed; run_ur
refused 'message'
end

begin "refused: image-backup's message"
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'image-backup v1.1.0'
push_case; seed_installed; run_ur
refused 'message'
end

begin 'refused: a seal object under another name'
release_commit 1.1.0
g -C "$WORK" update-ref refs/tags/seal/v1.1.0 "$(g -C "$WORK" rev-parse refs/tags/seal/v1.0.0)"
push_case; seed_installed; run_ur
refused 'names'
end

begin 'refused: a seal on a tree'
release_commit 1.1.0
seal seal/v1.1.0 'v1.1.0^{tree}' 'jelly-stack v1.1.0'
push_case; seed_installed; run_ur
refused 'commit'
end

begin 'refused: seal and release on different commits'
release_commit 1.1.0
printf 'more\n' >> "$WORK/README.md"
g -C "$WORK" commit -q -am 'after the release'
seal seal/v1.1.0 HEAD 'jelly-stack v1.1.0'
push_case; seed_installed; run_ur
refused 'different commits'
end

begin 'refused: a release that is not on main'
g -C "$WORK" checkout -q -b side
release 1.1.0
g -C "$WORK" push -q "$REMOTE" --tags 2>/dev/null
g -C "$WORK" checkout -q main
seed_installed; run_ur
refused 'not on main'
end

begin 'refused: VERSION that names another version'
release_commit 1.1.0 1.0.9
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0'
push_case; seed_installed; run_ur
refused 'VERSION'
end

begin 'stopped: a seen release tag moved'
release 1.1.0; push_case
seed_installed
echo "jelly-stack refs/tags/v1.1.0 0123456789abcdef0123456789abcdef01234567" >> "$STATE/seen-tags"
run_ur
expect_rc 1
expect_error 'moved'
expect_no_install
expect_incomplete
end

begin 'stopped: a seen seal moved'
release 1.1.0; push_case
seed_installed
echo "jelly-stack refs/tags/seal/v1.1.0 0123456789abcdef0123456789abcdef01234567" >> "$STATE/seen-tags"
run_ur
expect_rc 1
expect_error 'moved'
expect_incomplete
end

begin 'stopped: a seen tag vanished'
seed_installed
echo "jelly-stack refs/tags/v1.0.1 0123456789abcdef0123456789abcdef01234567" >> "$STATE/seen-tags"
run_ur
expect_rc 1
expect_error 'vanished'
expect_incomplete
end

begin 'names that are not releases are ignored'
release 1.1.0
g -C "$WORK" tag v1.2 v1.1.0
g -C "$WORK" tag v1.3.0-rc1 v1.1.0
g -C "$WORK" tag v01.4.0 v1.1.0
g -C "$WORK" tag x/refs/tags/v9.9.9 v1.1.0
g -C "$WORK" tag seal/v9.9.9-rc1 v1.1.0
push_case
g -C "$WORK" push -q "$REMOTE" 'v1.1.0^{commit}:refs/heads/refs/tags/v9.9.9' 2>/dev/null
seed_installed
run_ur
expect_rc 0
expect_would 1.1.0
expect_no_log 'v9.9.9'
expect_no_log 'v1.2 '
expect_complete
end

begin 'a local tag that differs is never overwritten'
release 1.1.0; push_case
seed_installed
g -C "$STACK" tag v1.1.0 "$V100"
run_ur
expect_rc 1
expect_error 'v1.1.0'
[[ "$(g -C "$STACK" rev-parse refs/tags/v1.1.0)" == "$V100" ]] || fail 'the local tag changed'
end

begin 'ssh: the pinned host key and the deploy key, nothing from the caller'
release 1.1.0; push_case
seed_installed
GIT_SSH_COMMAND=false GIT_SSH=false run_ur
expect_rc 0
expect_would 1.1.0
for opt in '-F /dev/null' 'IdentitiesOnly=yes' 'BatchMode=yes' 'StrictHostKeyChecking=yes' \
           "UserKnownHostsFile=$ETC/known_hosts" "IdentityFile=$ETC/deploy_key"; do
  grep -qF -- "$opt" "$SCRATCH/ssh.log" || fail "ssh did not get $opt"
done
end

for url in "file://$REMOTE" "$REMOTE" 'ext::sh -c touch% /tmp/x' 'https://example.invalid/jelly-stack.git' \
           'git@example.invalid:example/jelly-stack.git'; do
  begin "refused: the remote $url"
  seed_installed
  printf '%s\n' "$url" > "$ETC/remote"
  run_ur
  expect_rc 1
  expect_error 'remote'
  [[ ! -e "$SCRATCH/ssh.log" ]] || fail 'the run used ssh anyway'
  end
done

begin 'unreachable: a warning and no completion line'
seed_installed
touch "$SCRATCH/ssh-fail"
run_ur
expect_rc 1
expect_warn 'could not reach'
expect_incomplete
end

begin 'stopped: an installed updater that differs from its release'
seed_installed
printf '# edited by hand\n' >> "$INSTALLED"
run_ur
expect_rc 1
expect_error 'installed updater'
expect_incomplete
end

begin 'stopped: nothing recorded'
run_ur
expect_rc 1
expect_error 'no version recorded'
expect_incomplete
end

begin 'stopped: no trust anchor'
seed_installed
rm -f "$ETC/allowed_signers"
run_ur
expect_rc 1
expect_error 'allowed_signers'
end

begin 'the run lock: a second run does nothing'
seed_installed
touch "$SCRATCH/lock-held"
run_ur
expect_rc 75
expect_warn 'holds the lock'
expect_incomplete
[[ ! -e "$SCRATCH/ssh.log" ]] || fail 'the second run reached the remote'
end

begin 'usage: an unknown option'
run_ur --frobnicate
expect_rc 64
end

echo
if (( FAILURES )); then
  echo "$FAILURES updater check(s) failed."
  exit 1
fi
echo 'All updater checks passed.'
