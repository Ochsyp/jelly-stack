#!/bin/bash

# -------------------------------------------------------
# Release updater
#
# Keeps the stack on the releases the owner sealed. Each night it lists the repository's tags,
# takes the newest release vX.Y.Z that has a seal, an annotated tag seal/vX.Y.Z signed with the
# owner's release key, and checks that seal against /etc/jelly-stack/allowed_signers, a file
# only root on this host writes. Nothing in the repository is trusted for that. This version
# reports what it would install; the checks before an install and the install itself come in
# later versions of this file.
#
#   update-release.sh                   the nightly check, from cron at 04:57
#   update-release.sh --check           the same, run by hand
#   update-release.sh --status          what is installed, held, skipped or failed; changes nothing
#   update-release.sh --record vX.Y.Z   the bootstrap: check vX.Y.Z's seal and record it as installed
#
# Exit status: 0 done, 1 a check failed or the run stopped, 64 a usage error, 75 another run
# holds the lock. docs/releases.md describes the trust model and the files below.
# -------------------------------------------------------

# =======================================================
#                      INITIALIZE
# =======================================================

# -E so the ERR trap below reaches into functions, as in update-firewall.sh.
set -Eeuo pipefail
IFS=$'\n\t'
umask 022

# Set, not prepended as in the other host scripts: git runs ssh-keygen as the seal verifier by
# name, so a folder in the caller's PATH must never supply it.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Fixed paths. scripts/ci/update-release-test.sh rewrites these lines, and the PATH line above,
# in its copy, matching each one whole.
LOGFILE="/var/log/update-release.log"
ETC_DIR="/etc/jelly-stack"
STATE_DIR="/var/lib/jelly-stack"
STACK_DIR="/srv/jelly-stack"
INSTALLED_COPY="/usr/local/lib/jelly-stack/update-release.sh"
RUN_LOCK="/run/jelly-stack-update-release.lock"

# The one component this version handles; image-backup's follows in a later version.
COMPONENT="jelly-stack"

# X.Y.Z without leading zeros, as image-backup's tools/release-meta reads it.
SEMVER='(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})'
# What git verify-tag prints first for a key that allowed_signers lists for the principal
# maintainer. A key it does not list prints "Good" without "for maintainer", then "No principal
# matched.", and fails.
GOOD_SIGNATURE_RE='^Good "git" signature for maintainer with [^ ]+ key SHA256:'
# A notice warns for this many nights, then pages. An unsealed release gets two nights to be
# sealed; a hold or a pending major gets six, so a freeze cannot stay quiet for good.
UNSEALED_NIGHTS=2
PENDING_NIGHTS=6
# How long, in seconds, a git call may take; only network calls come near it.
NETWORK_TIMEOUT=300
# Text in git's output that marks a lasting fault, not a lost night: the host key, the deploy key
# or the access changed, or the checkout cannot take a ref. Such a failure logs an [ERROR]. Any
# other failed network call logs a [WARN], and the stale rule pages when that lasts.
LASTING_FAILURE_RE='Host key verification failed|IDENTIFICATION HAS CHANGED|Permission denied|UNPROTECTED PRIVATE KEY|Load key|[Rr]epository not found|[Aa]uthentication failed|[Cc]ertificate|cannot lock ref|No space left'
# The nightly run tests a chosen release. scripts/ci/update-release-test.sh sets this to 0 in its
# copy, whose cases are about which release is chosen.
# shellcheck disable=SC2034  # The preflight that reads it is the next commit.
NIGHTLY_PREFLIGHT=1

RED="\e[31m"; GREEN="\e[32m"; YELLOW="\e[33m"; BLUE="\e[34m"; END="\e[0m"

# Variables of the caller's environment that would change what git reads, runs or trusts: every
# GIT_* variable (git_r sets the few it needs), the TLS and proxy settings and the askpass helper.
unset "${!GIT_@}" SSH_ASKPASS SSL_CERT_FILE SSL_CERT_DIR CURL_CA_BUNDLE http_proxy https_proxy \
  HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY

# =======================================================
#                       LOGGING
# =======================================================

# Emit one line to stdout in colour and the same line untinted to $LOGFILE. Neither write may end
# the run: stdout dies with a closed terminal, and the log line is the one the alerts read. The
# message becomes one line of printable ASCII, so text from the repository can neither start a
# log line of its own nor drive the terminal.
log() {
  local level="$1"; shift
  local color="$1"; shift
  local msg="$*"
  local tag ts
  msg="${msg//[^ -~]/?}"
  tag="$(printf '%-7s' "[$level]")"
  ts="$(date +'%Y-%m-%d %H:%M:%S')"
  printf '%b%s%b [%s] %s\n' "$color" "$tag" "$END" "$ts" "$msg" 2>/dev/null || true
  printf '%s [%s] %s\n' "$tag" "$ts" "$msg" >> "$LOGFILE" 2>/dev/null || true
}

# Level tags, as in the other host scripts: error() alone writes the [ERROR] that
# jelly-stack-cron-error pages on.
info()    { log "INFO"  "$BLUE"   "$*"; }
success() { log "INFO"  "$GREEN"  "$*"; }
warn()    { log "WARN"  "$YELLOW" "$*"; }
error()   { log "ERROR" "$RED"    "$*"; }

# TEXT from the repository or from git, as a short quote for a log message.
clean() {
  local s="${1//[^ -~]/?}"
  (( ${#s} <= 80 )) || s="${s:0:77}..."
  printf '%s' "$s"
}

# The phase a failure is reported against.
STEP='init'
# The output of the last run_logged command.
RUN_OUT=''

# Run "$@", log its output under TAG, keep it in RUN_OUT and return its status: git's own message
# stays in the log instead of going to cron.
run_logged() {
  local tag="$1" rc=0 line
  shift
  STEP="$tag"
  RUN_OUT="$("$@" 2>&1)" || rc=$?
  while IFS= read -r line; do
    [[ -z "${line//[[:space:]]/}" ]] || info "[$tag] $line"
  done <<< "$RUN_OUT"
  return "$rc"
}

usage() {
  sed -n 's/^#   \(update-release\.sh.*\)$/  \1/p' "$0" >&2
  exit "$1"
}

# =======================================================
#                    FILES AND GIT
# =======================================================

# Print KEY's value from the state file, or nothing. The file is read, never sourced.
state_get() {
  [[ -f "$STATE_DIR/$COMPONENT.state" ]] || return 0
  sed -n "s/^$1=//p" "$STATE_DIR/$COMPONENT.state" | tail -n 1
}

# Print the lines of the policy FILE that name something, with blanks squeezed. A # starts a
# comment, on a line of its own or after the words, and a CR at the end, as editors on Windows
# write it, is dropped.
policy_lines() {
  [[ -f "$1" ]] || return 0
  awk '{ sub(/\r$/, ""); sub(/#.*/, "") } NF { $1 = $1; print }' "$1"
}

# True when the policy FILE lists the line WANT. grep reads to the end, so the pipe never breaks.
listed() {
  policy_lines "$1" | grep -xF -- "$2" > /dev/null
}

# True when a skip line names a release; any other line holds everything.
skip_line_ok() {
  [[ "$1" =~ ^(jelly-stack|image-backup)\ v$SEMVER$ ]]
}

# True when version $1 is higher than version $2.
newer() {
  local -a a b
  local i
  IFS=. read -r -a a <<< "$1"
  IFS=. read -r -a b <<< "$2"
  for i in 0 1 2; do
    (( a[i] > b[i] )) && return 0
    (( a[i] < b[i] )) && return 1
  done
  return 1
}

# Read the remote file into REMOTE and TRANSPORT. Only GitHub, over SSH with this host's read-only
# deploy key and pinned host key, or over HTTPS once the repository is public. A local path,
# file:// or a transport helper such as ext:: is refused.
read_remote() {
  local url
  url="$(head -n 1 "$ETC_DIR/remote" 2>/dev/null)" || url=""
  url="${url%$'\r'}"
  if [[ "$url" =~ ^git@github\.com:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ||
        "$url" =~ ^ssh://git@github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    TRANSPORT=ssh
    if [[ ! -s "$ETC_DIR/deploy_key" || ! -s "$ETC_DIR/known_hosts" ]]; then
      error "$COMPONENT: the remote is SSH, but $ETC_DIR/deploy_key or $ETC_DIR/known_hosts is missing"
      return 1
    fi
  elif [[ "$url" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    TRANSPORT=https
  else
    error "$COMPONENT: $ETC_DIR/remote names no GitHub repository over SSH or HTTPS ('$(clean "$url")'); refusing it"
    return 1
  fi
  REMOTE="$url"
}

# Every git call: no system or global config, no hooks, no prompts, only the transport the remote
# file names, and ssh with this host's own key, host key and nothing else. The keys that would make
# git run a program are pinned whatever the checkout's config says, and the trust anchor goes in
# at command scope; the repository never names it. Bounded, so a hung network call cannot hold
# the run lock for good.
git_r() {
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 LC_ALL=C \
  GIT_SSH_VARIANT=ssh GIT_SSH_COMMAND="ssh -F /dev/null -o IdentitiesOnly=yes -o IdentityFile=$ETC_DIR/deploy_key -o UserKnownHostsFile=$ETC_DIR/known_hosts -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=30" \
    timeout "$NETWORK_TIMEOUT" git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.pager=cat \
      -c advice.detachedHead=false -c protocol.allow=never -c "protocol.${TRANSPORT:-none}.allow=always" \
      -c credential.helper= -c core.askPass= -c gpg.program=false -c gpg.x509.program=false \
      -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile="$ETC_DIR/allowed_signers" "$@"
}

# The files every run needs, checked before anything else. Root runs git in the checkout, so git
# must accept it as root's (it refuses one another user owns), the run must be at its top, and no
# one but root may write its .git or its config, which could make git run a program.
check_setup() {
  local out
  if [[ ! -s "$ETC_DIR/allowed_signers" ]]; then
    error "$COMPONENT: $ETC_DIR/allowed_signers is missing or empty, so no seal can be checked"
    return 1
  fi
  read_remote || return 1
  if ! out="$(git_r -C "$STACK_DIR" rev-parse --git-dir 2>&1)" || [[ "$out" != .git ]]; then
    error "$COMPONENT: $STACK_DIR is not a git checkout root can use ($(clean "$(head -n 1 <<< "$out")")); the bootstrap makes it one, and root must own it and its .git"
    return 1
  fi
  if [[ ! -O "$STACK_DIR/.git" || ! -O "$STACK_DIR/.git/config" ]] ||
     [[ -n "$(find "$STACK_DIR/.git" "$STACK_DIR/.git/config" -maxdepth 0 -perm /022 2>/dev/null)" ]]; then
    error "$COMPONENT: $STACK_DIR/.git or its config is not root's alone; root runs git there, so no one else may write them"
    return 1
  fi
}

# Take the run lock, or stop: one run at a time, cron's and a manual one alike.
take_run_lock() {
  exec 9> "$RUN_LOCK"
  if ! flock -n 9; then
    warn "$COMPONENT: another update-release run holds the lock; this one stops"
    exit 75
  fi
}

# =======================================================
#                      DISCOVERY
# =======================================================

declare -A RELEASES=() SEALS=() REFS=()

# List the remote's release and seal tags. RELEASES and SEALS map a version to its tag's object,
# REFS a tag's name to its object. Names are matched whole: ls-remote's patterns match the end of
# a name, so it also lists refs such as refs/tags/x/refs/tags/v1.0.0, which never count. It runs
# in the checkout, like every other git call, so the caller's folder never adds config.
list_remote() {
  local out obj ref
  STEP='LIST'
  if ! out="$(git_r -C "$STACK_DIR" ls-remote "$REMOTE" 'refs/tags/v*' 'refs/tags/seal/v*' 2>&1)"; then
    while IFS= read -r ref; do [[ -z "$ref" ]] || info "[LIST] $ref"; done <<< "$out"
    if [[ "$out" =~ $LASTING_FAILURE_RE ]]; then
      error "$COMPONENT: the repository refused this host, or its host key changed (see the [LIST] lines); no release check until that is fixed"
    else
      warn "$COMPONENT: could not reach the repository; no release check tonight"
    fi
    return 1
  fi
  while IFS=$'\t' read -r obj ref; do
    [[ "$obj" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || continue
    if [[ "$ref" =~ ^refs/tags/v($SEMVER)$ ]]; then
      RELEASES[${BASH_REMATCH[1]}]="$obj"; REFS[$ref]="$obj"
    elif [[ "$ref" =~ ^refs/tags/seal/v($SEMVER)$ ]]; then
      SEALS[${BASH_REMATCH[1]}]="$obj"; REFS[$ref]="$obj"
    fi
  done <<< "$out"
}

# Every tag this host saw must still name the same object: a release or a seal never moves and
# never goes. Either stops the run, and so does a line of seen-tags that is not whole, the last
# one included when it lacks its newline.
check_seen() {
  local comp ref obj now bad=0
  [[ -f "$STATE_DIR/seen-tags" ]] || return 0
  while IFS=' ' read -r comp ref obj || [[ -n "$comp" ]]; do
    [[ "$comp" == "$COMPONENT" ]] || continue
    if [[ ! "$ref" =~ ^refs/tags/(seal/)?v$SEMVER$ || ! "$obj" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
      error "$COMPONENT: $STATE_DIR/seen-tags has a line that is not '$COMPONENT <tag> <object>': '$(clean "$comp $ref $obj")'; stopping"
      bad=1
      continue
    fi
    now="${REFS[$ref]:-}"
    if [[ -z "$now" ]]; then
      error "$COMPONENT: $ref vanished upstream (it named ${obj:0:12}); stopping"
      bad=1
    elif [[ "$now" != "$obj" ]]; then
      error "$COMPONENT: $ref moved upstream (it named ${obj:0:12}, now ${now:0:12}); stopping"
      bad=1
    fi
  done < "$STATE_DIR/seen-tags"
  return "$bad"
}

# Note that this host saw REF naming OBJ, once. A file cut short gets its last newline first, so
# the new line never joins the one before.
remember() {
  local line="$COMPONENT $1 $2" f="$STATE_DIR/seen-tags"
  if grep -qxF -- "$line" "$f" 2>/dev/null; then return 0; fi
  if [[ -s "$f" && -n "$(tail -c 1 "$f")" ]]; then printf '\n' >> "$f" || return 1; fi
  printf '%s\n' "$line" >> "$f"
}

# =======================================================
#                     VERIFICATION
# =======================================================

# Empty refs/jsu/, the namespace fetches land in, so nothing fetched becomes a tag before every
# check has passed.
clear_scratch_refs() {
  local ref
  for ref in $(git_r -C "$STACK_DIR" for-each-ref --format='%(refname)' refs/jsu/); do
    git_r -C "$STACK_DIR" update-ref -d "$ref" || return 1
  done
}

# Fetch release V's two tags and main into refs/jsu/. No + and no --force: nothing is ever
# fetched over a ref that is already there.
fetch_release() {
  local v="$1"
  if ! clear_scratch_refs; then
    error "$COMPONENT: could not empty refs/jsu/ in $STACK_DIR"
    return 1
  fi
  if ! run_logged FETCH git_r -C "$STACK_DIR" fetch --quiet --no-tags \
       --no-write-fetch-head "$REMOTE" refs/heads/main:refs/jsu/main \
       "refs/tags/v$v:refs/jsu/release" "refs/tags/seal/v$v:refs/jsu/seal"; then
    if [[ "$RUN_OUT" =~ $LASTING_FAILURE_RE ]]; then
      error "$COMPONENT: could not fetch v$v, and the cause lasts (see the [FETCH] lines); no release check until that is fixed"
    else
      warn "$COMPONENT: could not fetch v$v; no release check tonight"
    fi
    return 1
  fi
}

# Check release V as this host trusts it, after fetch_release, and set VERIFIED_COMMIT. On a
# failure, log an [ERROR] that names the check and return 1. Text taken from the seal before its
# signature is checked is quoted with clean().
verify_release() {
  local v="$1" seal_obj rel_obj type body header commit subject out rc=0 rel_commit version
  STEP='VERIFY'
  seal_obj="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet refs/jsu/seal)" || seal_obj=""
  rel_obj="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet refs/jsu/release)" || rel_obj=""
  if [[ "$seal_obj" != "${SEALS[$v]:-}" || "$rel_obj" != "${RELEASES[$v]:-}" ]]; then
    refuse "$v" "the fetched tags differ from the ones the repository listed"; return 1
  fi
  type="$(git_r -C "$STACK_DIR" cat-file -t "$seal_obj")"
  [[ "$type" == tag ]] || { refuse "$v" "seal/v$v is not an annotated tag but a $type"; return 1; }
  body="$(git_r -C "$STACK_DIR" cat-file tag "$seal_obj")"
  header="$(sed '/^$/q' <<< "$body")"
  grep -qx 'type commit' <<< "$header" || { refuse "$v" "seal/v$v does not tag a commit"; return 1; }
  if ! grep -qxF "tag seal/v$v" <<< "$header"; then
    refuse "$v" "the object under seal/v$v names another tag: '$(clean "$(sed -n '/^tag /{s///p;q}' <<< "$header")")'"
    return 1
  fi
  subject="$(sed -n '/^$/{n;p;q}' <<< "$body")"
  if [[ "$subject" != "$COMPONENT v$v" ]]; then
    refuse "$v" "seal/v$v's message is '$(clean "$subject")', not '$COMPONENT v$v'"; return 1
  fi
  out="$(git_r -C "$STACK_DIR" verify-tag --raw "$seal_obj" 2>&1)" || rc=$?
  if (( rc != 0 )) || [[ ! "$(head -n 1 <<< "$out")" =~ $GOOD_SIGNATURE_RE ]]; then
    refuse "$v" "seal/v$v has no good signature by the release key ($(clean "$(head -n 1 <<< "$out")"))"; return 1
  fi
  commit="$(sed -n 's/^object //p' <<< "$header")"
  rel_commit="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet 'refs/jsu/release^{commit}')" || rel_commit=""
  [[ "$rel_commit" == "$commit" ]] || { refuse "$v" "v$v and seal/v$v name different commits"; return 1; }
  if ! git_r -C "$STACK_DIR" merge-base --is-ancestor "$commit" refs/jsu/main; then
    refuse "$v" "its commit ${commit:0:12} is not on main"; return 1
  fi
  version="$(git_r -C "$STACK_DIR" show "$commit:VERSION" 2>/dev/null)" || version=""
  [[ "$version" == "$v" ]] || { refuse "$v" "VERSION at its commit says '$(clean "$version")'"; return 1; }
  VERIFIED_COMMIT="$commit"
}

# Log why release $1 is refused.
refuse() {
  local v="$1"
  shift
  error "$COMPONENT: refusing v$v: $*"
}

# Make verified release V's two tags real tags in the checkout and remember them. A tag that is
# already there must name the same object; it is never moved.
adopt_release() {
  local v="$1" ref obj have zero
  STEP='ADOPT'
  zero="$(git_r -C "$STACK_DIR" hash-object --stdin < /dev/null | tr '0-9a-f' '0')"
  for ref in "refs/tags/v$v" "refs/tags/seal/v$v"; do
    obj="${REFS[$ref]}"
    have="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet "$ref")" || have=""
    if [[ -z "$have" ]]; then
      if ! git_r -C "$STACK_DIR" update-ref "$ref" "$obj" "$zero"; then
        error "$COMPONENT: could not create $ref in $STACK_DIR"
        return 1
      fi
    elif [[ "$have" != "$obj" ]]; then
      error "$COMPONENT: the checkout's $ref names ${have:0:12}, not the verified ${obj:0:12}; it is never moved"
      return 1
    fi
    if ! remember "$ref" "$obj"; then
      error "$COMPONENT: could not write $STATE_DIR/seen-tags"
      return 1
    fi
  done
}

# Fetch, verify and adopt release V.
check_release() {
  fetch_release "$1" && verify_release "$1" && adopt_release "$1"
}

# The installed release V at COMMIT: its two tags must still be listed, and seen-tags must hold
# them. When the file lost them, V is checked again, which writes them back, and its seal must
# still name COMMIT.
check_installed_tags() {
  local v="$1" commit="$2"
  if [[ -z "${RELEASES[$v]:-}" || -z "${SEALS[$v]:-}" ]]; then
    error "$COMPONENT: the repository no longer lists v$v or seal/v$v, the installed release; stopping"
    return 1
  fi
  if grep -qxF -- "$COMPONENT refs/tags/v$v ${RELEASES[$v]}" "$STATE_DIR/seen-tags" 2>/dev/null &&
     grep -qxF -- "$COMPONENT refs/tags/seal/v$v ${SEALS[$v]}" "$STATE_DIR/seen-tags" 2>/dev/null; then
    return 0
  fi
  warn "$COMPONENT: $STATE_DIR/seen-tags lacks the tags of v$v, the installed release; checking v$v again"
  check_release "$v" || return 1
  if [[ "$VERIFIED_COMMIT" != "$commit" ]]; then
    error "$COMPONENT: seal/v$v names ${VERIFIED_COMMIT:0:12}, but ${commit:0:12} is recorded as installed; stopping"
    return 1
  fi
}

# =======================================================
#                       NOTICES
# =======================================================

TODAY="$(date +%F)"
declare -A RAISED=()

# Log MESSAGE as a [WARN] while the notice KEY is younger than NIGHTS nights, and as an [ERROR]
# from then on. The night KEY was first raised is kept in $STATE_DIR/notices; a night there that
# is no date, or lies in the future, counts as tonight.
notice() {
  local key="$1" nights="$2" first first_s today_s age
  shift 2
  first="$(awk -F '\t' -v k="$key" '$2 == k { print $1; exit }' "$STATE_DIR/notices" 2>/dev/null)" || first=""
  today_s="$(date -u -d "$TODAY" +%s)"
  if [[ ! "$first" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || ! first_s="$(date -u -d "$first" +%s 2>/dev/null)" ||
     (( first_s > today_s )); then
    first="$TODAY"
    first_s="$today_s"
  fi
  RAISED[$key]="$first"
  age=$(( (today_s - first_s) / 86400 ))
  if (( age >= nights )); then
    error "$*"
  else
    warn "$*"
  fi
}

# Keep the notices this run raised, each with the night it was first raised; drop the rest.
save_notices() {
  local key tmp="$STATE_DIR/.notices.new"
  : > "$tmp"
  for key in "${!RAISED[@]}"; do
    printf '%s\t%s\n' "${RAISED[$key]}" "$key" >> "$tmp"
  done
  mv -f "$tmp" "$STATE_DIR/notices"
}

# =======================================================
#                        MODES
# =======================================================

# --status: print, change nothing, take no lock and write no log. Without root it cannot read the
# state folder, and says so instead of reporting nothing recorded.
status() {
  local version line
  if [[ -d "$STATE_DIR" && ! ( -r "$STATE_DIR" && -x "$STATE_DIR" ) ]]; then
    echo "update-release.sh --status: cannot read $STATE_DIR; run it with sudo" >&2
    return 1
  fi
  version="$(state_get version)"
  if [[ -n "$version" ]]; then
    echo "$COMPONENT: v$version installed (commit $(state_get commit | cut -c1-12), recorded $(state_get recorded))"
  else
    echo "$COMPONENT: no version recorded"
  fi
  if [[ -e "$ETC_DIR/hold" ]]; then echo "hold: $ETC_DIR/hold is present; nothing is installed"; fi
  while IFS= read -r line; do
    if skip_line_ok "$line"; then
      echo "skip: $line"
    else
      echo "skip line that names no release, so nothing is installed: $line"
    fi
  done < <(policy_lines "$ETC_DIR/skip")
  if [[ -f "$STATE_DIR/failed" ]]; then sed 's/^/failed: /' "$STATE_DIR/failed"; fi
  if [[ -f "$STATE_DIR/notices" ]]; then sed 's/^/notice since /' "$STATE_DIR/notices"; fi
  return 0
}

# Stop unless the installed updater is the copy of host/update-release.sh at the installed commit.
check_installed_copy() {
  local commit="$1" version="$2"
  if ! cmp -s <(git_r -C "$STACK_DIR" show "$commit:host/update-release.sh" 2>/dev/null) "$INSTALLED_COPY"; then
    error "$COMPONENT: the installed updater $INSTALLED_COPY differs from v$version's host/update-release.sh; reinstall it from a verified release (docs/releases.md)"
    return 1
  fi
}

# --record vX.Y.Z: the bootstrap's last step. Checks the seal as the nightly run does, then
# requires the checkout at that commit with no tracked file changed, and records it. Like nightly,
# it stops with exit 1 after the [ERROR] or [WARN] that says why. The history line goes first, so
# a run that stops while writing leaves nothing recorded.
record() {
  local v="${1#v}" head changed
  STEP='RECORD'
  if [[ -n "$(state_get version)" ]]; then
    error "$COMPONENT: v$(state_get version) is already recorded; --record is for the bootstrap only"
    exit 1
  fi
  list_remote || exit 1
  check_seen || exit 1
  if [[ -z "${RELEASES[$v]:-}" || -z "${SEALS[$v]:-}" ]]; then
    error "$COMPONENT: the repository has no sealed release v$v"
    exit 1
  fi
  check_release "$v" || exit 1
  STEP='RECORD'
  head="$(git_r -C "$STACK_DIR" rev-parse HEAD)"
  if [[ "$head" != "$VERIFIED_COMMIT" ]]; then
    error "$COMPONENT: HEAD of $STACK_DIR is ${head:0:12}, not v$v's commit ${VERIFIED_COMMIT:0:12}; check it out first"
    exit 1
  fi
  changed="$(git_r -C "$STACK_DIR" status --porcelain --untracked-files=no)"
  if [[ -n "$changed" ]]; then
    error "$COMPONENT: tracked files changed in $STACK_DIR: $(cut -c4- <<< "$changed" | tr '\n' ' ')"
    exit 1
  fi
  check_installed_copy "$VERIFIED_COMMIT" "$v" || exit 1
  printf '%s %s recorded v%s (commit %s)\n' "$(date +'%Y-%m-%d %H:%M:%S')" "$COMPONENT" "$v" \
    "${VERIFIED_COMMIT:0:12}" >> "$STATE_DIR/history"
  printf 'version=%s\ncommit=%s\nseal=%s\nrecorded=%s\n' "$v" "$VERIFIED_COMMIT" "${SEALS[$v]}" \
    "$(date +'%Y-%m-%d %H:%M:%S')" > "$STATE_DIR/.$COMPONENT.state.new"
  mv -f "$STATE_DIR/.$COMPONENT.state.new" "$STATE_DIR/$COMPONENT.state"
  success "$COMPONENT: recorded v$v as installed (commit ${VERIFIED_COMMIT:0:12})"
}

# The nightly check: find the newest sealed release the policy allows, check it, report it. The
# hold file, or a skip line that names no release, holds everything: nothing is checked or chosen.
nightly() {
  local installed commit major v line newest="" chosen="" pending="" ready="" held=""
  STEP='CHECK'
  installed="$(state_get version)"
  commit="$(state_get commit)"
  if [[ ! "$installed" =~ ^$SEMVER$ || -z "$commit" ]]; then
    error "$COMPONENT: no version recorded; the bootstrap records one with --record vX.Y.Z"
    exit 1
  fi
  check_installed_copy "$commit" "$installed" || exit 1
  list_remote || exit 1
  check_seen || exit 1
  check_installed_tags "$installed" "$commit" || exit 1
  STEP='POLICY'
  if [[ -e "$ETC_DIR/hold" ]]; then
    held=1
    notice hold "$PENDING_NIGHTS" \
      "$COMPONENT: the hold file $ETC_DIR/hold is present; nothing is installed while it exists"
  fi
  while IFS= read -r line; do
    if ! skip_line_ok "$line"; then
      error "$COMPONENT: $ETC_DIR/skip has a line that names no release: '$(clean "$line")'; nothing is installed until it reads 'jelly-stack vX.Y.Z'"
      held=1
    fi
  done < <(policy_lines "$ETC_DIR/skip")

  major="${installed%%.*}"
  for v in $(printf '%s\n' "${!RELEASES[@]}" "${!SEALS[@]}" | sort -u -t. -k1,1n -k2,2n -k3,3n); do
    if [[ -n "${RELEASES[$v]:-}" && -n "${SEALS[$v]:-}" ]] && { [[ -z "$newest" ]] || newer "$v" "$newest"; }; then
      newest="$v"
    fi
    newer "$v" "$installed" || continue
    if listed "$ETC_DIR/skip" "$COMPONENT v$v"; then
      info "$COMPONENT: v$v is on the skip list; passing it over"
      continue
    fi
    if [[ -f "$STATE_DIR/failed" ]] &&
       awk -v c="$COMPONENT" -v r="v$v" '$1 == c && $2 == r { f = 1 } END { exit !f }' "$STATE_DIR/failed"; then
      info "$COMPONENT: v$v failed before and is not retried; delete its line in $STATE_DIR/failed to retry it"
      continue
    fi
    if [[ -z "${SEALS[$v]:-}" ]]; then
      notice "unsealed $COMPONENT v$v" "$UNSEALED_NIGHTS" \
        "$COMPONENT: v$v has no seal, so it is not installed; seal it, or add '$COMPONENT v$v' to $ETC_DIR/skip"
      continue
    fi
    if [[ -z "${RELEASES[$v]:-}" ]]; then
      notice "unpaired $COMPONENT v$v" "$UNSEALED_NIGHTS" \
        "$COMPONENT: seal/v$v has no release v$v, so it is not installed"
      continue
    fi
    if [[ "${v%%.*}" == "$major" ]]; then chosen="$v"; else pending="$v"; fi
  done
  info "$COMPONENT: v$installed installed, v${newest:-$installed} the newest release with a seal tag"

  if [[ -z "$held" ]]; then
    if [[ -n "$pending" ]]; then
      check_release "$pending" || exit 1
      STEP='POLICY'
      notice "major $COMPONENT v$pending" "$PENDING_NIGHTS" \
        "$COMPONENT: v$pending is a major release and needs manual steps; staying on v$installed. Read its Migration notes in CHANGELOG.md"
    fi
    if [[ -n "$chosen" ]]; then
      check_release "$chosen" || exit 1
      STEP='POLICY'
      ready="$chosen"
      info "$COMPONENT: would install v$chosen (this version of the updater reports only)"
    fi
  fi

  save_notices
  success "Release check complete: $COMPONENT v$installed installed${ready:+, v$ready ready}${held:+, on hold}."
}

# =======================================================
#                         MAIN
# =======================================================

main() {
  local mode
  case "${1:-}" in
    '') mode=check ;;
    --check) mode=check ;;
    --status) mode=status ;;
    --record)
      mode=record
      [[ "${2:-}" =~ ^v$SEMVER$ ]] || usage 64
      ;;
    -h|--help) usage 0 ;;
    *) usage 64 ;;
  esac
  if [[ "$mode" == record ]]; then (( $# == 2 )) || usage 64; else (( $# <= 1 )) || usage 64; fi

  if [[ "$mode" == status ]]; then
    status || exit 1
    return 0
  fi

  trap 'error "update-release stopped during ${STEP} (line ${LINENO})."; exit 1' ERR
  trap '' PIPE
  mkdir -p "$STATE_DIR"
  chmod 700 "$STATE_DIR"
  take_run_lock
  check_setup || exit 1
  # Called plainly, not in a condition, so errexit and the ERR trap stay in force inside them. The
  # checks they call with "|| exit 1" run without both, so those test every step themselves.
  if [[ "$mode" == record ]]; then
    record "$2"
  else
    nightly
  fi
}

main "$@"; exit
