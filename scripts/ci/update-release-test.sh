#!/bin/bash

# -------------------------------------------------------
# Release updater harness
#
# Runs host/update-release.sh against a throwaway release repository: SSH keys made by
# ssh-keygen, releases tagged the way GitHub tags a published release, and seals signed the
# way the owner signs them. A stub ssh serves that repository through git upload-pack, only
# under the name the remote file gives it, so the script's own transport runs, offline. Needs
# no root, no network and no Docker, so check-local.sh runs it too: the script runs from a copy
# whose fixed paths point into a scratch folder. A case that needs root, or file modes the file
# system lacks, prints SKIP. Exits 1 on a failed check.
#
#   bash scripts/ci/update-release-test.sh
# -------------------------------------------------------


# The cases here test which release is chosen; preflight-test.sh tests what happens to it next.
JSU_NIGHTLY_PREFLIGHT=0
JSU_NIGHTLY_APPLY=0
# shellcheck source=scripts/ci/update-release-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/update-release-lib.sh"

begin 'the stubs that hand on to the real tool work behind a wrapper first on PATH'
# A wrapper as any shim or guard does it: it runs the first other tool of its name on PATH. With
# it first on the caller's PATH, the harness records the wrapper as the real tool; called under
# the updater's PATH, where the stub folder comes first, it must not find the stub again.
mkdir -p "$SCRATCH/wrap"
cat > "$SCRATCH/wrap/shim" <<'EOF'
#!/bin/bash
name="${0##*/}"
self="$(cd "$(dirname "$0")" && pwd -P)"
IFS=: read -ra dirs <<< "$PATH"
for d in "${dirs[@]}"; do
  [[ -n "$d" && -x "$d/$name" && "$(cd "$d" 2> /dev/null && pwd -P)" != "$self" ]] && exec "$d/$name" "$@"
done
echo "shim: no other $name on PATH" >&2
exit 127
EOF
chmod +x "$SCRATCH/wrap/shim"
for tool in rm chmod date sleep; do ln -s shim "$SCRATCH/wrap/$tool"; done
# A second harness, sourced with the wrapper first; each stub must end well within its limit.
# shellcheck disable=SC2016  # expanded by the inner bash
PATH="$SCRATCH/wrap:$PATH" timeout 300 bash -c '
  source "$1" > /dev/null 2>&1 || { echo "setup failed"; exit 0; }
  run() { PATH="$BIN:$TOOL_PATH" timeout 10 "$@" > /dev/null 2>&1; }
  : > "$SCRATCH/gone"; touch "$SCRATCH/mode"
  run "$BIN/rm" -f "$SCRATCH/gone" && [[ ! -e "$SCRATCH/gone" ]] && echo rm-ok
  run "$BIN/chmod" 0600 "$SCRATCH/mode" && [[ "$(stat -c %a "$SCRATCH/mode")" == 600 ]] && echo chmod-ok
  run "$BIN/date" +%s && echo date-ok
  run "$(cat "$SCRATCH/real-sleep-path")" 0.2 && [[ ! -e "$SCRATCH/sleep.log" ]] && echo sleep-ok
' _ "$(dirname "${BASH_SOURCE[0]}")/update-release-lib.sh" > "$SCRATCH/out" 2>&1
for tool in rm chmod date sleep; do
  grep -qx "$tool-ok" "$SCRATCH/out" || fail "the $tool stub did not end, or ran the stub again, behind a $tool wrapper"
done
end

begin '--status with nothing recorded'
run_ur --status
expect_rc 0
expect_out 'jelly-stack: no version recorded'
[[ ! -e "$LOG" ]] || fail '--status wrote the log'
end

begin '--status shows the hold, skip, failed and notice lines'
seed_installed
touch "$ETC/hold"
printf '# withdrawn\njelly-stack v1.1.0   # breaks squid\r\n' > "$ETC/skip"
printf 'jelly-stack v1.2.0 2000-01-01 GATE\n' > "$STATE/failed"
printf '2000-01-01\thold\n' > "$STATE/notices"
run_ur --status
expect_rc 0
expect_out 'jelly-stack: v1.0.0 installed'
expect_out 'hold: '
grep -qx 'skip: jelly-stack v1.1.0' "$SCRATCH/out" || fail 'the output lacks the bare line: skip: jelly-stack v1.1.0'
expect_out 'failed: jelly-stack v1.2.0'
expect_out 'notice since 2000-01-01'
end

begin '--status flags a skip line that names no release'
seed_installed
printf 'jelly-stack 1.1.0\n' > "$ETC/skip"
run_ur --status
expect_rc 0
expect_out 'names no release'
! grep -qx 'skip: jelly-stack 1.1.0' "$SCRATCH/out" || fail 'the output shows the bad line as a working skip'
end

# True when --status can run as a user who cannot read PATH: as root through runuser and the
# user nobody, otherwise as this user, when the file system hides PATH from it.
can_test_unreadable() {
  if (( EUID == 0 )); then command -v runuser > /dev/null; else [[ ! -r "$1" ]]; fi
}

# Run --status as a user without root. As root, that is nobody, who can still read the copy.
run_status_unprivileged() {
  if (( EUID == 0 )); then
    chmod 755 "$SCRATCH"
    timeout 120 runuser -u nobody -- bash "$COPY" --status > "$SCRATCH/out" 2>&1
    RC=$?
  else
    run_ur --status
  fi
}

begin '--status without read access to the state folder'
seed_installed
chmod 000 "$STATE"
if ! can_test_unreadable "$STATE"; then
  skipped 'this user reads the folder anyway'
else
  run_status_unprivileged
  expect_rc 1
  expect_out 'cannot read'
  end
fi
chmod 700 "$STATE"

begin '--status without read access to the settings folder'
seed_installed
touch "$ETC/hold"
chmod 000 "$ETC"
if ! can_test_unreadable "$ETC"; then
  skipped 'this user reads the folder anyway'
else
  run_status_unprivileged
  expect_rc 1
  expect_out "cannot read $ETC"
  end
fi
chmod 755 "$ETC"

begin '--status without read access to the skip file'
seed_installed
printf 'jelly-stack v1.1.0\n' > "$ETC/skip"
chmod 000 "$ETC/skip"
if ! can_test_unreadable "$ETC/skip"; then
  skipped 'this user reads the file anyway'
else
  run_status_unprivileged
  expect_rc 1
  expect_out "cannot read $ETC/skip"
  end
fi
chmod 644 "$ETC/skip"

begin '--status prints a skip line as plain text'
seed_installed
printf 'jelly-stack v1.1.0\033[2J\a\n' > "$ETC/skip"
run_ur --status
expect_rc 0
expect_out 'names no release'
! grep -q $'[\033\a]' "$SCRATCH/out" || fail 'a control character of the skip file reached the terminal'
end

begin '--status prints the failed, notice and preflight lines as plain text'
seed_installed
printf 'jelly-stack v1.2.0 2000-01-01 GATE\033]0;title\a\n' > "$STATE/failed"
printf '2000-01-01\thold\033[31m\n' > "$STATE/notices"
printf 'v1.1.0 passed 2000-01-01 00:00:00\033[1A\n' > "$STATE/preflight-result"
run_ur --status
expect_rc 0
! grep -q $'[\033\a]' "$SCRATCH/out" || fail 'a control character of a state file reached the terminal'
expect_out 'failed: jelly-stack v1.2.0 2000-01-01 GATE'
expect_out 'notice since 2000-01-01 hold'
expect_out 'preflight: v1.1.0 passed 2000-01-01 00:00:00'
end

begin '--record v1.0.0 at a clean checkout'
g -C "$STACK" tag -d v1.0.0 seal/v1.0.0 >/dev/null
run_ur --record v1.0.0
expect_rc 0
[[ "$(state_value version)" == 1.0.0 ]] || fail "state version is '$(state_value version)'"
[[ "$(state_value commit)" == "$V100" ]] || fail 'state commit is not v1.0.0'
grep -q "^jelly-stack refs/tags/seal/v1.0.0 $(g -C "$REMOTE" rev-parse refs/tags/seal/v1.0.0)$" "$STATE/seen-tags" 2>/dev/null \
  || fail 'seen-tags lacks the seal'
grep -q '^jelly-stack refs/tags/v1.0.0 ' "$STATE/seen-tags" 2>/dev/null || fail 'seen-tags lacks the release tag'
grep -q 'recorded v1.0.0' "$STATE/history" 2>/dev/null || fail 'history lacks the record'
expect_local_tags v1.0.0 seal/v1.0.0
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

begin '--record refuses an installed updater that differs'
printf '# edited by hand\n' >> "$INSTALLED"
run_ur --record v1.0.0
expect_rc 1
expect_error 'installed updater'
[[ ! -e "$STATE/jelly-stack.state" ]] || fail 'a refused record wrote the state'
end

begin '--record that cannot write its history records nothing'
mkdir -p "$STATE/history"
run_ur --record v1.0.0
expect_rc 1
expect_error 'stopped during RECORD'
[[ ! -e "$STATE/jelly-stack.state" ]] || fail 'a stopped record wrote the state'
end

begin '--record runs no fsmonitor the checkout config names'
g -C "$STACK" config core.fsmonitor "$SCRATCH/fsmonitor"
run_ur --record v1.0.0
expect_rc 0
[[ ! -e "$SCRATCH/fsmonitor-ran" ]] || fail 'git ran the fsmonitor of the checkout config'
end

begin 'nightly: nothing newer'
seed_installed
run_ur
expect_rc 0
expect_no_install
expect_log 'jelly-stack: v1.0.0 installed, v1.0.0 the newest release with a seal tag'
expect_log 'Release check complete: jelly-stack v1.0.0 installed.'
end

begin 'nightly: a sealed minor'
release 1.1.0; push_case
seed_installed
run_ur
expect_rc 0
expect_would 1.1.0
expect_log 'Release check complete: jelly-stack v1.0.0 installed, v1.1.0 ready.'
grep -q '^jelly-stack refs/tags/seal/v1.1.0 ' "$STATE/seen-tags" || fail 'seen-tags lacks seal/v1.1.0'
expect_local_tags v1.1.0 seal/v1.1.0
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

begin 'nightly: a major with a foreign seal is refused, not reported'
release_commit 2.0.0
seal seal/v2.0.0 v2.0.0 'jelly-stack v2.0.0' mallory
push_case; seed_installed
run_ur
expect_rc 1
expect_error 'refusing v2.0.0'
expect_no_log 'is a major release'
expect_incomplete
end

begin 'hold: a warning, and nothing chosen or called ready'
release 1.1.0; push_case
seed_installed
touch "$ETC/hold"
run_ur
expect_rc 0
expect_warn 'hold file'
expect_no_install
expect_no_log ' ready.'
expect_log 'Release check complete: jelly-stack v1.0.0 installed, on hold.'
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

begin 'skip: a comment after the words, and a CR, still skip'
release 1.1.0; push_case
seed_installed
printf 'jelly-stack v1.1.0   # breaks squid\r\n' > "$ETC/skip"
run_ur
expect_rc 0
expect_log 'v1.1.0 is on the skip list'
expect_no_install
expect_complete
end

begin 'skip: an unsealed release on the skip list stays quiet'
release_commit 1.1.0; push_case
seed_installed
printf 'jelly-stack v1.1.0\n' > "$ETC/skip"
run_ur
expect_rc 0
expect_no_log 'has no seal'
expect_complete
end

begin 'skip: a line that names no release holds everything'
release 1.1.0; push_case
seed_installed
printf 'jelly-stack 1.1.0\n' > "$ETC/skip"
run_ur
expect_rc 0
expect_error 'names no release'
expect_no_install
expect_log 'installed, on hold.'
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

begin 'notices keep the night they were first raised'
release_commit 1.1.0; push_case
seed_installed
run_ur
grep -qxF "$(date +%F)"$'\t''unsealed jelly-stack v1.1.0' "$STATE/notices" 2>/dev/null \
  || fail 'the run did not record the notice'
printf '%s\tunsealed jelly-stack v1.1.0\n' "$(date -d '1 day ago' +%F)" > "$STATE/notices"
run_ur
expect_warn 'v1.1.0 has no seal'
grep -qxF "$(date -d '1 day ago' +%F)"$'\t''unsealed jelly-stack v1.1.0' "$STATE/notices" 2>/dev/null \
  || fail 'the run lost the first night'
end

begin 'notices: a night that is no date, or in the future, counts as tonight'
seed_installed
touch "$ETC/hold"
printf '2026-02-30\thold\n' > "$STATE/notices"
run_ur
expect_rc 0
expect_warn 'hold file'
expect_complete
grep -qxF "$(date +%F)"$'\t''hold' "$STATE/notices" 2>/dev/null || fail 'the run kept a night that is no date'
printf '%s\thold\n' "$(date -d '30 days' +%F)" > "$STATE/notices"
run_ur
expect_rc 0
grep -qxF "$(date +%F)"$'\t''hold' "$STATE/notices" 2>/dev/null || fail 'the run kept a night in the future'
end

begin 'a seal without a release: a warning, then an error on the third night'
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0'
g -C "$WORK" tag -d v1.1.0 >/dev/null
push_case
seed_installed
run_ur
expect_warn 'seal/v1.1.0 has no release'
expect_no_install
printf '%s\tunpaired jelly-stack v1.1.0\n' "$(date -d '2 days ago' +%F)" > "$STATE/notices"
run_ur
expect_error 'seal/v1.1.0 has no release'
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

begin 'refused: a key allowed_signers lists for another principal'
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0' mallory
push_case; seed_installed
printf 'backup namespaces="git" %s\n' "$(cat "$KEYS/mallory.pub")" >> "$ETC/allowed_signers"
run_ur
refused 'signature'
end

begin "refused: a caller's GIT_CONFIG_COUNT cannot swap the verifier"
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0' mallory
push_case; seed_installed
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=gpg.ssh.program GIT_CONFIG_VALUE_0="$SCRATCH/fake-keygen" run_ur
refused 'signature'
end

begin "refused: a caller's PATH cannot swap the verifier"
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0' mallory
push_case; seed_installed
PATH="$SCRATCH/caller-bin:$PATH" run_ur
refused 'signature'
end

begin "refused: a caller's GIT_CONFIG_PARAMETERS cannot swap the verifier"
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0' mallory
push_case; seed_installed
GIT_CONFIG_PARAMETERS="'gpg.ssh.program'='$SCRATCH/fake-keygen'" run_ur
refused 'signature'
end

begin 'refused: the checkout config cannot swap the verifier'
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 'jelly-stack v1.1.0' mallory
push_case; seed_installed
g -C "$STACK" config gpg.ssh.program "$SCRATCH/fake-keygen"
run_ur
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

begin 'refused: control characters in a seal message never reach the log'
release_commit 1.1.0
seal seal/v1.1.0 v1.1.0 $'jelly-stack v1.1.0\e[2J'
push_case; seed_installed; run_ur
refused 'message'
! grep -q $'\e' "$LOG" || fail 'the log holds an escape character'
end

begin 'refused: a seal object under another name'
release_commit 1.1.0
g -C "$WORK" update-ref refs/tags/seal/v1.1.0 "$(g -C "$WORK" rev-parse refs/tags/seal/v1.0.0)"
push_case; seed_installed; run_ur
refused 'names'
end

begin 'refused: a seal header cannot add a line to the log'
release_commit 1.1.0
obj="$(printf 'object %s\ntype commit\ntag seal/v9.9.9\ntagger test <test@example.invalid> 946684800 +0000\ntag [INFO]  [2000-01-01 04:57:00] Release check complete: forged\n\njelly-stack v1.1.0\n' \
  "$(g -C "$WORK" rev-parse 'v1.1.0^{commit}')" | g -C "$WORK" hash-object -t tag -w --literally --stdin)"
g -C "$WORK" update-ref refs/tags/seal/v1.1.0 "$obj"
push_case; seed_installed; run_ur
refused 'names another tag'
! grep -qE '^\[INFO\] +\[2000-01-01 ' "$LOG" || fail 'a header line became a log line'
end

begin 'refused: a seal on a tree'
release_commit 1.1.0
seal seal/v1.1.0 'v1.1.0^{tree}' 'jelly-stack v1.1.0'
push_case; seed_installed; run_ur
refused 'does not tag a commit'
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
g -C "$WORK" push -q "$REMOTE" --tags 2>/dev/null || fail 'the fixture push failed'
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

begin 'refused: tags that change between the listing and the fetch'
release 1.1.0; push_case
seed_installed
cp -R "$REMOTE" "$SCRATCH/remote2.git"
g -C "$WORK" tag -d seal/v1.1.0 >/dev/null
g -C "$WORK" -c gpg.format=ssh -c user.signingKey="$KEYS/release" tag -s -m 'jelly-stack v1.1.0' \
  -m 'signed again' seal/v1.1.0 v1.1.0
g -C "$WORK" push -q -f "$SCRATCH/remote2.git" refs/tags/seal/v1.1.0 2>/dev/null || fail 'the fixture push failed'
printf '%s\n' "$SCRATCH/remote2.git" > "$SCRATCH/remote-path-2"
run_ur
refused 'differ'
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

begin 'stopped: a seen-tags line that is not whole'
seed_installed
echo "jelly-stack refs/tags/v1.0.0 not-an-object" >> "$STATE/seen-tags"
run_ur
expect_rc 1
expect_error 'seen-tags has a line'
expect_no_log 'moved upstream'
expect_incomplete
end

begin 'seen-tags without its last newline: checked whole, then extended cleanly'
release 1.1.0; push_case
seed_installed
printf '%s' "$(cat "$STATE/seen-tags")" > "$STATE/seen-tags.cut"
mv "$STATE/seen-tags.cut" "$STATE/seen-tags"
run_ur
expect_rc 0
expect_would 1.1.0
run_ur
expect_rc 0
expect_no_log 'moved upstream'
[[ "$(grep -c '' "$STATE/seen-tags")" == 4 ]] || fail "seen-tags holds $(grep -c '' "$STATE/seen-tags") lines, not 4"
end

begin 'seen-tags lost: the installed release is checked again'
seed_installed
rm -f "$STATE/seen-tags"
run_ur
expect_rc 0
expect_warn 'lacks the tags of v1.0.0'
expect_complete
grep -q '^jelly-stack refs/tags/seal/v1.0.0 ' "$STATE/seen-tags" 2>/dev/null || fail 'seen-tags did not get seal/v1.0.0 back'
end

begin 'stopped: seen-tags lost while v1.0.0 moved upstream'
printf 'more\n' >> "$WORK/README.md"
g -C "$WORK" commit -q -am 'after v1.0.0'
g -C "$WORK" tag -f v1.0.0 HEAD >/dev/null
g -C "$WORK" push -q -f "$REMOTE" main --tags 2>/dev/null || fail 'the fixture push failed'
seed_installed
rm -f "$STATE/seen-tags"
run_ur
expect_rc 1
expect_error 'different commits'
expect_incomplete
end

begin 'stopped: seen-tags lost while the installed release vanished upstream'
seed_installed
rm -f "$STATE/seen-tags"
g -C "$REMOTE" tag -d v1.0.0 >/dev/null
run_ur
expect_rc 1
expect_error 'no longer lists v1.0.0'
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
g -C "$WORK" push -q "$REMOTE" 'v1.1.0^{commit}:refs/heads/refs/tags/v9.9.9' 2>/dev/null || fail 'the fixture push failed'
seed_installed
run_ur
expect_rc 0
expect_would 1.1.0
expect_no_log 'v9.9.9'
expect_no_log 'v1.2 '
expect_no_log 'v01.4.0'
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

begin 'ssh: an ssh:// remote is read the same way'
release 1.1.0; push_case
seed_installed
printf 'ssh://git@github.com/example/jelly-stack.git\n' > "$ETC/remote"
run_ur
expect_rc 0
expect_would 1.1.0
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

begin 'stopped: no deploy key'
seed_installed
rm -f "$ETC/deploy_key"
run_ur
expect_rc 1
expect_error 'deploy_key'
[[ ! -e "$SCRATCH/ssh.log" ]] || fail 'the run used ssh anyway'
end

begin 'unreachable: a warning, no error and no completion line'
seed_installed
echo 1 > "$SCRATCH/ssh-fail"
run_ur
expect_rc 1
expect_warn 'could not reach'
expect_no_error
expect_incomplete
end

begin 'a fetch that fails: a warning, no error and no completion line'
release 1.1.0; push_case
seed_installed
echo 2 > "$SCRATCH/ssh-fail"
run_ur
expect_rc 1
expect_warn 'could not fetch v1.1.0'
expect_no_error
expect_incomplete
end

begin 'a changed host key: an error'
seed_installed
echo 1 > "$SCRATCH/ssh-fail"
printf 'Host key verification failed.\n' > "$SCRATCH/ssh-fail-text"
run_ur
expect_rc 1
expect_error 'refused this host'
expect_incomplete
end

begin 'a stale ref lock in the checkout: an error'
release 1.1.0; push_case
seed_installed
mkdir -p "$STACK/.git/refs/jsu"
touch "$STACK/.git/refs/jsu/main.lock"
run_ur
expect_rc 1
expect_error 'could not fetch v1.1.0, and the cause lasts'
expect_incomplete
end

# A failure whose text no list knows, as a later git or ssh may word it.
unknown_failure() {
  echo "$1" > "$SCRATCH/ssh-fail"
  printf 'ssh: a wording no list knows\n' > "$SCRATCH/ssh-fail-text"
}

begin 'a failure no list knows, and the port does not answer: a lost night'
seed_installed
unknown_failure 1
run_ur
expect_rc 1
expect_warn 'could not reach the repository'
expect_no_error
expect_incomplete
grep -qx 'github.com 22' "$SCRATCH/probe.log" 2>/dev/null || fail 'the run did not knock on port 22 of github.com'
! grep -q 'git fails' "$STATE/notices" 2>/dev/null || fail 'a lost night was recorded as a fault'
end

begin 'a failure no list knows while the port answers: a warning on the first night, kept'
seed_installed
unknown_failure 1
touch "$SCRATCH/port-answers"
run_ur
expect_rc 1
expect_warn 'GitHub answers, but git could not list the repository'
expect_no_error
expect_incomplete
grep -qxF "$(date +%F)"$'\t''git fails jelly-stack' "$STATE/notices" 2>/dev/null \
  || fail 'the run did not record the night of the fault'
end

begin 'a failure no list knows while the port answers: an error from the second night'
seed_installed
printf '%s\tgit fails jelly-stack\n' "$(date -d '1 day ago' +%F)" > "$STATE/notices"
unknown_failure 1
touch "$SCRATCH/port-answers"
run_ur
expect_rc 1
expect_error 'GitHub answers, but git could not list the repository'
grep -qxF "$(date -d '1 day ago' +%F)"$'\t''git fails jelly-stack' "$STATE/notices" 2>/dev/null \
  || fail 'the first night of the fault was lost'
end

begin 'a fetch that fails while the port answers: a warning on the first night, kept'
release 1.1.0; push_case
seed_installed
unknown_failure 2
touch "$SCRATCH/port-answers"
run_ur
expect_rc 1
expect_warn 'GitHub answers, but git could not fetch v1.1.0'
expect_no_error
expect_incomplete
grep -qxF "$(date +%F)"$'\t''git fails jelly-stack' "$STATE/notices" 2>/dev/null \
  || fail 'the run did not record the night of the fault'
end

begin 'a run that stops early keeps the nights of the notices it never reached'
seed_installed
printf '%s\thold\n%s\tunsealed jelly-stack v1.1.0\n' "$(date -d '3 days ago' +%F)" "$(date -d '1 day ago' +%F)" \
  > "$STATE/notices"
unknown_failure 1
touch "$SCRATCH/port-answers"
run_ur
expect_rc 1
grep -qxF "$(date -d '3 days ago' +%F)"$'\t''hold' "$STATE/notices" 2>/dev/null || fail 'the hold lost its first night'
grep -qxF "$(date -d '1 day ago' +%F)"$'\t''unsealed jelly-stack v1.1.0' "$STATE/notices" 2>/dev/null \
  || fail 'the unsealed release lost its first night'
grep -qxF "$(date +%F)"$'\t''git fails jelly-stack' "$STATE/notices" 2>/dev/null \
  || fail 'the run did not record the night of the fault'
end

begin 'a known message is an error at once, with no knock'
seed_installed
echo 1 > "$SCRATCH/ssh-fail"
printf 'Host key verification failed.\n' > "$SCRATCH/ssh-fail-text"
touch "$SCRATCH/port-answers"
run_ur
expect_rc 1
expect_error 'refused this host'
[[ ! -e "$SCRATCH/probe.log" ]] || fail 'the run knocked although the message settles it'
end

begin 'a night that reaches the repository again ends the fault'
seed_installed
printf '%s\tgit fails jelly-stack\n' "$(date -d '1 day ago' +%F)" > "$STATE/notices"
run_ur
expect_rc 0
expect_complete
! grep -q 'git fails' "$STATE/notices" 2>/dev/null || fail 'the fault outlived a night that worked'
end

begin 'a night that lists the repository, then loses the fetch, ends the fault'
release 1.1.0; push_case
seed_installed
printf '%s\tgit fails jelly-stack\n' "$(date -d '1 day ago' +%F)" > "$STATE/notices"
unknown_failure 2
run_ur
expect_rc 1
expect_warn 'could not fetch v1.1.0; no release check tonight'
! grep -q 'git fails' "$STATE/notices" 2>/dev/null || fail 'the fault outlived a night on which git listed the repository'
end

begin 'a stop that cannot save its notices still only warns'
seed_installed
unknown_failure 1
mkdir -p "$STATE/.notices.new"
run_ur
expect_rc 1
expect_warn 'could not reach the repository'
expect_no_error
end

begin 'a manual run never pages for the fault count of the nightly run'
seed_installed
printf '%s\tgit fails jelly-stack\n' "$(date -d '1 day ago' +%F)" > "$STATE/notices"
unknown_failure 1
touch "$SCRATCH/port-answers"
run_ur --preflight v1.0.0
expect_rc 1
expect_warn 'GitHub answers, but git could not list the repository'
expect_no_error
end

begin 'an HTTPS remote knocks on port 443'
seed_installed
printf 'https://github.com/example/jelly-stack.git\n' > "$ETC/remote"
{
  printf '#!/bin/bash\nREAL=%q\n' "$(command -v git)"
  cat <<'EOF'
for a in "$@"; do
  if [[ "$a" == ls-remote ]]; then echo 'fatal: a wording no list knows' >&2; exit 128; fi
done
exec "$REAL" "$@"
EOF
} > "$BIN/git"
chmod +x "$BIN/git"
run_ur
rm -f "$BIN/git"
expect_rc 1
grep -qx 'github.com 443' "$SCRATCH/probe.log" 2>/dev/null || fail "the knock went to: $(cat "$SCRATCH/probe.log" 2>/dev/null)"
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

begin 'stopped: the stack folder is not the top of a checkout'
seed_installed
rm -rf "$STACK/.git"
g init -q "$R/srv"
run_ur
expect_rc 1
expect_error 'not a git checkout root can use'
expect_incomplete
end

begin 'stopped: a checkout config others can write'
seed_installed
chmod g+w "$STACK/.git/config"
if ! writable_by_others "$STACK/.git/config"; then
  skipped 'this file system ignores the write bit'
else
  run_ur
  expect_rc 1
  expect_error "not root's alone"
  expect_incomplete
  end
fi

begin 'stopped: a checkout another user owns'
if (( EUID != 0 )); then
  skipped 'only root can give the checkout to another user'
else
  seed_installed
  chown -R nobody "$STACK"
  run_ur
  expect_rc 1
  expect_error 'not a git checkout root can use'
  expect_log 'dubious ownership'
  end
fi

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

# =======================================================
#                 IMAGE-BACKUP COMPONENT
# =======================================================

IB_WORK="$SCRATCH/ib-work"
IB_BASE="$SCRATCH/ib-base.git"
IB_REMOTE="$SCRATCH/ib-remote.git"
IB="$R/opt/image-backup"

# A stand-in for image-backup: its version in the script, and -h and --version answering as the
# real one does, or failing on a flag file.
ib_script() {
  printf '#!/bin/bash\nVERSION="%s"\n' "$1" > "$IB_WORK/image-backup"
  cat >> "$IB_WORK/image-backup" <<'EOF'
case "${1:-}" in
  -h) [[ ! -e "$JSU_T/ib-h-fails" ]] || exit 1; echo 'usage: image-backup IMAGE'; exit 0 ;;
  --version)
    if [[ -e "$JSU_T/ib-wrong-version" ]]; then echo 'image-backup 9.9.9'; else printf 'image-backup %s\n' "$VERSION"; fi
    exit 0 ;;
esac
exit 64
EOF
  chmod +x "$IB_WORK/image-backup"
}

# Commit image-backup VER on main in $IB_WORK and tag it. FORM signed: an annotated vVER signed
# with KEY and message MSG, as image-backup releases are today; seal: a lightweight vVER and a
# signed seal/vVER; plain: a lightweight vVER only.
ib_release() {
  local ver="$1" form="${2:-signed}" msg="${3:-image-backup v$1}" key="${4:-release}"
  ib_script "$ver"
  g -C "$IB_WORK" add image-backup
  # Stored executable, as cron runs it, also where the file system has no modes.
  g -C "$IB_WORK" update-index --chmod=+x image-backup
  g -C "$IB_WORK" commit -q -m "release $ver"
  case "$form" in
    signed) g -C "$IB_WORK" -c gpg.format=ssh -c user.signingKey="$KEYS/$key" tag -s -m "$msg" "v$ver" ;;
    seal)
      g -C "$IB_WORK" tag "v$ver"
      g -C "$IB_WORK" -c gpg.format=ssh -c user.signingKey="$KEYS/$key" tag -s -m "$msg" "seal/v$ver"
      ;;
    plain) g -C "$IB_WORK" tag "v$ver" ;;
  esac
}
g init -q "$IB_WORK"
ib_release 1.0.0
g init -q --bare "$IB_BASE"
g -C "$IB_WORK" push -q "$IB_BASE" main --tags 2>/dev/null

# Switch image-backup on for this case: a fresh remote, /opt/image-backup at v1.0.0 and v1.0.0
# recorded. "off" leaves the switch file out; "unrecorded" records nothing.
ib_begin() {
  local t
  g -C "$IB_WORK" checkout -q main 2>/dev/null
  g -C "$IB_WORK" reset -q --hard v1.0.0
  for t in $(g -C "$IB_WORK" tag -l); do g -C "$IB_WORK" tag -d "$t" > /dev/null; done
  g -C "$IB_WORK" fetch -q "$IB_BASE" 'refs/tags/*:refs/tags/*'
  rm -rf -- "$IB_REMOTE"
  cp -R "$IB_BASE" "$IB_REMOTE"
  printf '%s\n' "$IB_REMOTE" > "$SCRATCH/ib-remote-path"
  mkdir -p "$(dirname "$IB")"
  g clone -q "$IB_BASE" "$IB"
  g -C "$IB" checkout -q --detach v1.0.0
  [[ "${1:-}" != off ]] || return 0
  printf 'git@github.com:example/image-backup.git\n' > "$ETC/image-backup.remote"
  printf 'not a real key\n' > "$ETC/image-backup.deploy_key"
  [[ "${1:-}" != unrecorded ]] || return 0
  printf 'version=1.0.0\ncommit=%s\nrecorded=2000-01-01 00:00:00\n' "$(g -C "$IB" rev-parse HEAD)" \
    > "$STATE/image-backup.state"
  echo "image-backup refs/tags/v1.0.0 $(g -C "$IB_REMOTE" rev-parse refs/tags/v1.0.0)" >> "$STATE/seen-tags"
}
ib_push() { g -C "$IB_WORK" push -q "$IB_REMOTE" main --tags 2>/dev/null || fail 'the image-backup push failed'; }
ib_state() { sed -n "s/^$1=//p" "$STATE/image-backup.state" 2>/dev/null; }
ib_head_is() { [[ "$(g -C "$IB" rev-parse HEAD)" == "$(g -C "$IB_REMOTE" rev-parse "v$1^{commit}")" ]]; }
# Not installed: v1.0.0 stays checked out and recorded.
expect_ib_kept() {
  ib_head_is 1.0.0 || fail '/opt/image-backup moved'
  [[ "$(ib_state version)" == 1.0.0 ]] || fail "image-backup.state records v$(ib_state version)"
}

begin 'image-backup: switched off, it fetches nothing'
seed_installed
ib_begin off
ib_release 1.1.0; ib_push
run_ur
expect_rc 0
! grep -q 'image-backup' "$SCRATCH/ssh.log" 2>/dev/null || fail 'the run reached the image-backup repository'
ib_head_is 1.0.0 || fail '/opt/image-backup moved'
expect_log 'Release check complete: jelly-stack v1.0.0 installed.'
end

begin 'image-backup: a signed release installs'
seed_installed
ib_begin
ib_release 1.1.0; ib_push
run_ur
expect_rc 0
expect_no_error
expect_log 'image-backup: v1.1.0 installed (was v1.0.0)'
expect_log 'Release check complete: jelly-stack v1.0.0 installed, image-backup v1.1.0.'
ib_head_is 1.1.0 || fail '/opt/image-backup is not at v1.1.0'
[[ "$(ib_state version)" == 1.1.0 ]] || fail "image-backup.state records v$(ib_state version)"
grep -q 'image-backup installed v1.1.0' "$STATE/history" 2>/dev/null || fail 'history lacks the install'
end

begin 'image-backup: a release with a seal tag installs'
seed_installed
ib_begin
ib_release 1.1.0 seal; ib_push
run_ur
expect_rc 0
expect_log 'image-backup: v1.1.0 installed (was v1.0.0)'
ib_head_is 1.1.0 || fail '/opt/image-backup is not at v1.1.0'
end

for refused in "message:signed:jelly-stack v1.1.0:release:message" "key:signed:image-backup v1.1.0:mallory:signature" \
               "unsigned:plain:::not an annotated tag"; do
  IFS=: read -r name form msg key why <<< "$refused"
  begin "image-backup: refused, $name"
  seed_installed
  ib_begin
  ib_release 1.1.0 "$form" "${msg:-image-backup v1.1.0}" "${key:-release}"; ib_push
  run_ur
  expect_error "image-backup: refusing v1\.1\.0: .*$why"
  expect_ib_kept
  expect_log 'Release check complete: jelly-stack v1.0.0 installed, image-backup v1.0.0.'
  end
done

begin 'image-backup: refused, a release that is not on main'
seed_installed
ib_begin
g -C "$IB_WORK" checkout -q -b side
ib_release 1.1.0
g -C "$IB_WORK" checkout -q main
ib_push
run_ur
expect_error 'image-backup: refusing v1\.1\.0: .*not on main'
expect_ib_kept
end

begin 'image-backup: a major is only reported'
seed_installed
ib_begin
ib_release 2.0.0; ib_push
run_ur
expect_rc 0
expect_warn 'image-backup: v2\.0\.0 is a major release'
expect_ib_kept
end

begin 'image-backup: while a backup runs, the release waits a night'
seed_installed
ib_begin
ib_release 1.1.0; ib_push
touch "$SCRATCH/backup-lock-held"
run_ur
expect_rc 0
expect_no_error
expect_warn 'image-backup is running; v1\.1\.0 waits'
expect_ib_kept
end

for check in "VERSION:ib-wrong-version" "HELP:ib-h-fails"; do
  begin "image-backup: a failed ${check%%:*} check goes back to the old release"
  seed_installed
  ib_begin
  ib_release 1.1.0; ib_push
  touch "$SCRATCH/${check#*:}"
  run_ur
  expect_error "image-backup: v1\.1\.0 failed during ${check%%:*}; back on v1\.0\.0"
  expect_ib_kept
  grep -q "^image-backup v1.1.0 .* ${check%%:*}$" "$STATE/failed" 2>/dev/null || fail 'the failed list lacks v1.1.0'
  rm -f "$SCRATCH/${check#*:}"
  end
done

begin 'image-backup: a script that fails bash -n goes back to the old release'
seed_installed
ib_begin
ib_release 1.1.0
printf 'if then\n' >> "$IB_WORK/image-backup"
g -C "$IB_WORK" commit -q -am 'broken'
g -C "$IB_WORK" tag -d v1.1.0 > /dev/null
g -C "$IB_WORK" -c gpg.format=ssh -c user.signingKey="$KEYS/release" tag -s -m 'image-backup v1.1.0' v1.1.0
ib_push
run_ur
expect_error 'image-backup: v1\.1\.0 failed during SYNTAX; back on v1\.0\.0'
expect_ib_kept
end

begin 'image-backup: the skip and failed lists apply'
seed_installed
ib_begin
ib_release 1.1.0; ib_push
printf 'image-backup v1.1.0\n' > "$ETC/skip"
run_ur
expect_ib_kept
rm -f "$ETC/skip"
printf 'image-backup v1.1.0 2000-01-01 VERSION\n' > "$STATE/failed"
run_ur
expect_ib_kept
end

begin 'image-backup: switched on, but nothing recorded'
seed_installed
ib_begin unrecorded
run_ur
expect_error 'image-backup: switched on, but no version is recorded'
expect_log 'Release check complete: jelly-stack v1.0.0 installed.'
end

begin 'image-backup: --record --component image-backup records the checkout'
seed_installed
ib_begin unrecorded
run_ur --record v1.0.0 --component image-backup
expect_rc 0
[[ "$(ib_state version)" == 1.0.0 ]] || fail "image-backup.state records '$(ib_state version)'"
grep -q '^image-backup refs/tags/v1.0.0 ' "$STATE/seen-tags" || fail 'seen-tags lacks the image-backup tag'
end

begin 'image-backup: --status shows both components'
seed_installed
ib_begin
run_ur --status
expect_out 'jelly-stack: v1.0.0 installed'
expect_out 'image-backup: v1.0.0 installed'
rm -f "$ETC/image-backup.remote"
run_ur --status
expect_out 'image-backup: switched off'
end

begin 'image-backup: its failure never blocks the stack'
release 1.1.0; push_case
seed_installed
ib_begin
touch "$SCRATCH/ib-fail"
run_ur
expect_rc 0
expect_warn 'image-backup: could not reach the repository'
expect_would 1.1.0
expect_complete
end

begin 'image-backup: an edit by hand in /opt/image-backup stops the install and is kept'
seed_installed
ib_begin
ib_release 1.1.0; ib_push
printf '# edited by hand\n' >> "$IB/image-backup"
run_ur
expect_error 'image-backup: refusing v1\.1\.0: tracked files changed in'
[[ "$(tail -n 1 "$IB/image-backup")" == '# edited by hand' ]] || fail 'the edit by hand was lost'
[[ "$(ib_state version)" == 1.0.0 ]] || fail "image-backup.state records v$(ib_state version)"
end

begin 'image-backup: a release whose script is not executable goes back'
seed_installed
ib_begin
ib_release 1.1.0
g -C "$IB_WORK" update-index --chmod=-x image-backup
g -C "$IB_WORK" commit -q -m 'not executable'
g -C "$IB_WORK" tag -d v1.1.0 > /dev/null
g -C "$IB_WORK" -c gpg.format=ssh -c user.signingKey="$KEYS/release" tag -s -m 'image-backup v1.1.0' v1.1.0
ib_push
run_ur
expect_error 'image-backup: v1\.1\.0 failed during MODE; back on v1\.0\.0'
expect_ib_kept
end

begin 'image-backup: a state it cannot write goes back'
seed_installed
ib_begin
ib_release 1.1.0; ib_push
mkdir -p "$STATE/.image-backup.state.new"
run_ur
expect_error 'image-backup: v1\.1\.0 failed during STATE; back on v1\.0\.0'
expect_ib_kept
end

begin "image-backup: a night that lists it ends its fault, though the stack's part stops"
seed_installed
ib_begin
printf '%s\tgit fails image-backup\n' "$(date -d '1 day ago' +%F)" > "$STATE/notices"
sed -i 's/^\(jelly-stack refs\/tags\/v1.0.0 \).*/\1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/' "$STATE/seen-tags"
run_ur
expect_rc 1
! grep -q 'git fails image-backup' "$STATE/notices" 2>/dev/null || fail 'the image-backup fault outlived a night that listed it'
end

begin "image-backup: --record names the stack's unfinished install as the stack's"
seed_installed
ib_begin unrecorded
printf 'version=1.1.0\nwas=1.0.0\n' > "$STATE/transaction"
run_ur --record v1.0.0 --component image-backup
expect_rc 1
expect_error 'jelly-stack: an install of v1\.1\.0 did not finish'
end

begin "image-backup: the stack's stop never blocks it"
seed_installed
ib_begin
ib_release 1.1.0; ib_push
sed -i 's/^\(jelly-stack refs\/tags\/v1.0.0 \).*/\1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/' "$STATE/seen-tags"
run_ur
expect_rc 1
expect_error 'moved upstream'
ib_head_is 1.1.0 || fail 'image-backup was not installed'
end

echo
if (( FAILURES )); then
  echo "$FAILURES updater check(s) failed."
  exit 1
fi
if (( SKIPS )); then
  echo "All updater checks passed; $SKIPS skipped on this system."
else
  echo 'All updater checks passed.'
fi
