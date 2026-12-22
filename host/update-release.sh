#!/bin/bash

# -------------------------------------------------------
# Release updater
#
# Keeps the stack on the releases the owner sealed. Each night it lists the repository's tags,
# takes the newest release vX.Y.Z that has a seal, an annotated tag seal/vX.Y.Z signed with the
# owner's release key, and checks that seal against /etc/jelly-stack/allowed_signers, a file
# only root on this host writes. Nothing in the repository is trusted for that. A release that
# passes is tested against this host on a scratch copy, then installed, checked by a health gate,
# and rolled back when anything fails.
#
#   update-release.sh                      the nightly check and install, from cron at 04:57
#   update-release.sh --check              the same, run by hand
#   update-release.sh --preflight vX.Y.Z   test a sealed release against this host; installs nothing
#   update-release.sh --apply vX.Y.Z       install a newer sealed release now, a major too
#   update-release.sh --rollback           go back to the previous release
#   update-release.sh --health             the health gate on the running stack; changes nothing
#   update-release.sh --recover            finish or undo an install a power cut stopped; the boot unit runs it
#   update-release.sh --status             what is installed, held, skipped or failed; changes nothing
#   update-release.sh --record vX.Y.Z      check vX.Y.Z's seal and record it as installed
#   update-release.sh --record vX.Y.Z --component image-backup
#                                          the same for /opt/image-backup, at its switch-on
#
# Exit status: 0 done, 1 a check failed, an install was rolled back or the run stopped, 64 a usage
# error, 75 another run holds the lock, or the preflight or an install waits for the host.
# docs/releases.md describes the trust model, the install and the files below.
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
# The locks an install holds: the stack's update lock, which the container and host updates and
# the watchdogs share, and image-backup's, so no image is taken mid-install.
DOCKER_LOCK="/var/lock/jelly-stack-docker.lock"
BACKUP_LOCK="/run/image-backup.lock"
# Where a release's cron and unit files are installed.
CRON_DIR="/etc/cron.d"
UNIT_DIR="/etc/systemd/system"
# image-backup's checkout, the second component; cron runs it through /usr/local/sbin/image-backup.
IB_DIR="/opt/image-backup"

# The one component this version handles; image-backup's follows in a later version.
COMPONENT="jelly-stack"
# Present only while an install runs, or after one that needs repair.
TRANSACTION="$STATE_DIR/transaction"
# The mode of this run; only the nightly one (check) keeps the night counts of notices.
MODE=''
# The settings of the component a run works on; use_image_backup switches them. With
# SEAL_OPTIONAL a signed release tag counts without a seal tag, as image-backup's releases are.
REMOTE_FILE="$ETC_DIR/remote"
DEPLOY_KEY="$ETC_DIR/deploy_key"
SEAL_OPTIONAL=0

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
# A git call that fails while GitHub's port answers warns once and pages from the second night,
# so one hiccup at GitHub does not page.
FAULT_NIGHTS=1
# How long, in seconds, a git call may take; only network calls come near it.
NETWORK_TIMEOUT=300
# How long, in seconds, the knock on GitHub's port may take after a failed call.
PROBE_TIMEOUT=10
# Text in git's output that marks a lasting fault, not a lost night: the host key, the deploy key
# or the access changed, or the checkout cannot take a ref. Such a failure logs an [ERROR] at once.
# For any other failed network call, a knock on GitHub's port tells a night without network from
# a fault this list does not know (git_failed).
LASTING_FAILURE_RE='Host key verification failed|IDENTIFICATION HAS CHANGED|Permission denied|UNPROTECTED PRIVATE KEY|Load key|[Rr]epository not found|[Aa]uthentication failed|[Cc]ertificate|cannot lock ref|No space left'
# The nightly run tests a chosen release. scripts/ci/update-release-test.sh sets this to 0 in its
# copy, whose cases are about which release is chosen.
NIGHTLY_PREFLIGHT=1
# The nightly run installs a release that passed. preflight-test.sh and update-release-test.sh set
# this to 0 in their copies, whose cases end at "would install".
NIGHTLY_APPLY=1
# What an install needs free, in KiB: room for the new tree and for images.
PF_STACK_MIN_KB=$(( 2 * 1024 * 1024 ))
PF_DOCKER_MIN_KB=$(( 5 * 1024 * 1024 ))
# The first Compose with `up --pull never`, which the install uses.
PF_MIN_COMPOSE=2.8.0
# Seconds a config check, an image pull and a question to Docker may take. Promtail's dry run
# never exits when it works, so a container still up after PF_PROMTAIL_SECONDS has passed.
PF_TOOL_TIMEOUT=120
PF_PULL_TIMEOUT=900
PF_QUERY_TIMEOUT=30
PF_PROMTAIL_SECONDS=15
# Seconds a timed-out call gets to end on TERM before KILL, so no call can outlast its limit.
PF_KILL_AFTER=10
# How many refusals reach the log and Discord; the detail file keeps all of them.
PF_MAX_LINES=20
# The nightly run, by cron or by hand with --check, installs only from 04:55 to 06:15, so every
# restart and the gate fall inside the 04:55-07:00 mute window. The gate polls in rounds of 5 s:
# 60 rounds are its 300 s, and 24 are Squid's 120 s.
APPLY_START=0455
APPLY_DEADLINE=0615
GATE_TRIES=60
SOAK_SECONDS=60
SQUID_TRIES=24
# Seconds a recreate, a restart or the firewall script may take; the script's own waits end first.
AP_UP_TIMEOUT=900
AP_FIREWALL_TIMEOUT=2100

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

# Read the remote file into REMOTE and TRANSPORT. Only GitHub, over HTTPS, or over SSH with this
# host's read-only deploy key and pinned host key, which a private repository needs. A local path,
# file:// or a transport helper such as ext:: is refused.
read_remote() {
  local url
  url="$(head -n 1 "$REMOTE_FILE" 2>/dev/null)" || url=""
  url="${url%$'\r'}"
  if [[ "$url" =~ ^git@github\.com:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ||
        "$url" =~ ^ssh://git@github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    TRANSPORT=ssh
    if [[ ! -s "$DEPLOY_KEY" || ! -s "$ETC_DIR/known_hosts" ]]; then
      error "$COMPONENT: the remote is SSH, but $DEPLOY_KEY or $ETC_DIR/known_hosts is missing"
      return 1
    fi
  elif [[ "$url" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    TRANSPORT=https
  else
    error "$COMPONENT: $REMOTE_FILE names no GitHub repository over SSH or HTTPS ('$(clean "$url")'); refusing it"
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
  GIT_SSH_VARIANT=ssh GIT_SSH_COMMAND="ssh -F /dev/null -o IdentitiesOnly=yes -o IdentityFile=$DEPLOY_KEY -o UserKnownHostsFile=$ETC_DIR/known_hosts -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=30" \
    timeout "$NETWORK_TIMEOUT" git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.pager=cat \
      -c advice.detachedHead=false -c protocol.allow=never -c "protocol.${TRANSPORT:-none}.allow=always" \
      -c credential.helper= -c core.askPass= -c gpg.program=false -c gpg.x509.program=false \
      -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile="$ETC_DIR/allowed_signers" "$@"
}

# True when GitHub's port for the remote's transport takes a connection. It sends nothing: the
# socket closes as the shell ends. The remote file names only github.com.
port_answers() {
  local port=22
  if [[ "$TRANSPORT" == https ]]; then port=443; fi
  # shellcheck disable=SC2016  # $1 and $2 belong to the inner shell.
  timeout -k 2 "$PROBE_TIMEOUT" bash -c 'exec 3<> "/dev/tcp/$1/$2"' port-probe github.com "$port" 2>/dev/null
}

# Log why a network call of git failed, from its output OUT and its log TAG. Text of a lasting
# fault is an [ERROR] with LASTING. A port that does not answer either is a night without network,
# a [WARN] with LOST. A port that answers means git fails for a reason no list knows: a notice
# that pages from the second night. ACTION names what git could not do.
git_failed() {
  local out="$1" tag="$2" lasting="$3" lost="$4" action="$5"
  if [[ "$out" =~ $LASTING_FAILURE_RE ]]; then
    error "$lasting"
  elif ! port_answers; then
    warn "$lost"
  elif [[ "$MODE" != check ]]; then
    # A run by hand: its owner reads the line, and only the nightly run keeps the count.
    warn "$COMPONENT: GitHub answers, but git could not $action (see the [$tag] lines)"
  else
    notice "git fails $COMPONENT" "$FAULT_NIGHTS" \
      "$COMPONENT: GitHub answers, but git could not $action (see the [$tag] lines); no release check until that is fixed"
  fi
}

# True when the installed updater is the copy of host/update-release.sh at COMMIT.
installed_copy_matches() {
  cmp -s <(git_r -C "$STACK_DIR" show "$1:host/update-release.sh" 2>/dev/null) "$INSTALLED_COPY"
}

# The files every run needs, checked before anything else. Root runs git in the checkout, so git
# must accept it as root's (it refuses one another user owns), the run must be at its top, and no
# one but root may write its .git or its config, which could make git run a program.
check_setup() {
  if [[ ! -s "$ETC_DIR/allowed_signers" ]]; then
    error "$COMPONENT: $ETC_DIR/allowed_signers is missing or empty, so no seal can be checked"
    return 1
  fi
  read_remote || return 1
  check_checkout "$STACK_DIR"
}

# True when DIR is a checkout root's git accepts, at its top, whose .git and config no one but
# root may write; otherwise an [ERROR].
check_checkout() {
  local dir="$1" out
  if ! out="$(git_r -C "$dir" rev-parse --git-dir 2>&1)" || [[ "$out" != .git ]]; then
    error "$COMPONENT: $dir is not a git checkout root can use ($(clean "$(head -n 1 <<< "$out")")); docs/repair.md says how to make it one, and root must own it and its .git"
    return 1
  fi
  if [[ ! -O "$dir/.git" || ! -O "$dir/.git/config" ]] ||
     [[ -n "$(find "$dir/.git" "$dir/.git/config" -maxdepth 0 -perm /022 2>/dev/null)" ]]; then
    error "$COMPONENT: $dir/.git or its config is not root's alone; root runs git there, so no one else may write them"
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
    git_failed "$out" LIST \
      "$COMPONENT: the repository refused this host, or its host key changed (see the [LIST] lines); no release check until that is fixed" \
      "$COMPONENT: could not reach the repository; no release check tonight" \
      'list the repository'
    return 1
  fi
  # git reached the repository, so a fault counted on an earlier night is over.
  SETTLED["git fails $COMPONENT"]=1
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

# Fetch release V's tags and main into refs/jsu/: the release tag, and its seal tag when the
# repository lists one. No + and no --force: nothing is ever fetched over a ref that is already
# there.
fetch_release() {
  local v="$1"
  local -a refspecs=(refs/heads/main:refs/jsu/main "refs/tags/v$v:refs/jsu/release")
  if [[ -n "${SEALS[$v]:-}" ]]; then refspecs+=("refs/tags/seal/v$v:refs/jsu/seal"); fi
  if ! clear_scratch_refs; then
    error "$COMPONENT: could not empty refs/jsu/ in $STACK_DIR"
    return 1
  fi
  if ! run_logged FETCH git_r -C "$STACK_DIR" fetch --quiet --no-tags \
       --no-write-fetch-head "$REMOTE" "${refspecs[@]}"; then
    git_failed "$RUN_OUT" FETCH \
      "$COMPONENT: could not fetch v$v, and the cause lasts (see the [FETCH] lines); no release check until that is fixed" \
      "$COMPONENT: could not fetch v$v; no release check tonight" \
      "fetch v$v"
    return 1
  fi
}

# Check release V as this host trusts it, after fetch_release, and set VERIFIED_COMMIT. The signed
# object is the seal tag seal/vV; without one, and only where SEAL_OPTIONAL allows it, the release
# tag vV itself. On a failure, log an [ERROR] that names the check and return 1. Text taken from
# the tag before its signature is checked is quoted with clean().
verify_release() {
  local v="$1" seal_obj rel_obj obj name type body header commit subject out rc=0 rel_commit version
  STEP='VERIFY'
  seal_obj="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet refs/jsu/seal)" || seal_obj=""
  rel_obj="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet refs/jsu/release)" || rel_obj=""
  if [[ "$seal_obj" != "${SEALS[$v]:-}" || -z "$rel_obj" || "$rel_obj" != "${RELEASES[$v]:-}" ]]; then
    refuse "$v" "the fetched tags differ from the ones the repository listed"; return 1
  fi
  if [[ -n "$seal_obj" ]]; then
    obj="$seal_obj"; name="seal/v$v"
  elif (( SEAL_OPTIONAL )); then
    obj="$rel_obj"; name="v$v"
  else
    refuse "$v" "it has no seal/v$v"; return 1
  fi
  type="$(git_r -C "$STACK_DIR" cat-file -t "$obj")"
  [[ "$type" == tag ]] || { refuse "$v" "$name is not an annotated tag but a $type"; return 1; }
  body="$(git_r -C "$STACK_DIR" cat-file tag "$obj")"
  header="$(sed '/^$/q' <<< "$body")"
  grep -qx 'type commit' <<< "$header" || { refuse "$v" "$name does not tag a commit"; return 1; }
  if ! grep -qxF "tag $name" <<< "$header"; then
    refuse "$v" "the object under $name names another tag: '$(clean "$(sed -n '/^tag /{s///p;q}' <<< "$header")")'"
    return 1
  fi
  subject="$(sed -n '/^$/{n;p;q}' <<< "$body")"
  if [[ "$subject" != "$COMPONENT v$v" ]]; then
    refuse "$v" "$name's message is '$(clean "$subject")', not '$COMPONENT v$v'"; return 1
  fi
  out="$(git_r -C "$STACK_DIR" verify-tag --raw "$obj" 2>&1)" || rc=$?
  if (( rc != 0 )) || [[ ! "$(head -n 1 <<< "$out")" =~ $GOOD_SIGNATURE_RE ]]; then
    refuse "$v" "$name has no good signature by the release key ($(clean "$(head -n 1 <<< "$out")"))"; return 1
  fi
  commit="$(sed -n 's/^object //p' <<< "$header")"
  rel_commit="$(git_r -C "$STACK_DIR" rev-parse --verify --quiet 'refs/jsu/release^{commit}')" || rel_commit=""
  [[ "$rel_commit" == "$commit" ]] || { refuse "$v" "v$v and $name name different commits"; return 1; }
  if ! git_r -C "$STACK_DIR" merge-base --is-ancestor "$commit" refs/jsu/main; then
    refuse "$v" "its commit ${commit:0:12} is not on main"; return 1
  fi
  version="$(release_version "$commit")"
  [[ "$version" == "$v" ]] || { refuse "$v" "VERSION at its commit says '$(clean "$version")'"; return 1; }
  VERIFIED_COMMIT="$commit"
}

# The version COMMIT says it is: the file VERSION for the stack, the line VERSION="X.Y.Z" of the
# script for image-backup.
release_version() {
  if [[ "$COMPONENT" == image-backup ]]; then
    git_r -C "$STACK_DIR" show "$1:image-backup" 2>/dev/null | sed -n 's/^VERSION="\([^"]*\)"$/\1/p' | head -n 1
  else
    git_r -C "$STACK_DIR" show "$1:VERSION" 2>/dev/null
  fi
}

# Log why release $1 is refused.
refuse() {
  local v="$1"
  shift
  error "$COMPONENT: refusing v$v: $*"
}

# Make verified release V's tags real tags in the checkout and remember them: the release tag, and
# its seal tag when it has one. A tag that is already there must name the same object; it is never
# moved.
adopt_release() {
  local v="$1" ref obj have zero
  STEP='ADOPT'
  zero="$(git_r -C "$STACK_DIR" hash-object --stdin < /dev/null | tr '0-9a-f' '0')"
  for ref in "refs/tags/v$v" "refs/tags/seal/v$v"; do
    obj="${REFS[$ref]:-}"
    [[ -n "$obj" ]] || continue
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
  if [[ -z "${RELEASES[$v]:-}" ]] || { [[ -z "${SEALS[$v]:-}" ]] && (( ! SEAL_OPTIONAL )); }; then
    error "$COMPONENT: the repository no longer lists v$v or seal/v$v, the installed release; stopping"
    return 1
  fi
  if grep -qxF -- "$COMPONENT refs/tags/v$v ${RELEASES[$v]}" "$STATE_DIR/seen-tags" 2>/dev/null &&
     { [[ -z "${SEALS[$v]:-}" ]] ||
       grep -qxF -- "$COMPONENT refs/tags/seal/v$v ${SEALS[$v]}" "$STATE_DIR/seen-tags" 2>/dev/null; }; then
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
# RAISED: the notices this run raised, with their first night. SETTLED: the ones it proved over,
# which a stopped run drops too.
declare -A RAISED=() SETTLED=()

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

# Keep the notices this run raised, each with the night it was first raised. A run that reached
# its end drops the rest. With `keep`, a run that stopped early keeps them too, except the ones it
# settled: it never got to raise them, so their nights must not start over.
save_notices() {
  local key first tmp="$STATE_DIR/.notices.new"
  : > "$tmp" || return 1
  if [[ "${1:-}" == keep && -f "$STATE_DIR/notices" ]]; then
    while IFS=$'\t' read -r first key || [[ -n "$first" ]]; do
      if [[ -n "$key" && -z "${RAISED[$key]+set}" && -z "${SETTLED[$key]+set}" ]]; then
        printf '%s\t%s\n' "$first" "$key" >> "$tmp"
      fi
    done < "$STATE_DIR/notices"
  fi
  for key in "${!RAISED[@]}"; do
    printf '%s\t%s\n' "${RAISED[$key]}" "$key" >> "$tmp"
  done
  mv -f "$tmp" "$STATE_DIR/notices"
}

# =======================================================
#                      PREFLIGHT
# =======================================================

# Tests one verified release against this host on a scratch copy while the stack keeps running.
# A refusal is a fault of the release or the host, and pages. A wait means the host is busy, and
# the stale rule pages when it lasts. Neither goes on the failed list, so each night tries again.
# No script from the release runs here. Tool messages can quote domains or .env values, so they
# go only to the root-only detail file, and Compose's model, which holds every secret, only
# through a pipe.

PF_V=''; PF_COMMIT=''; PF_DIR=''; PF_TREE=''; PF_CONF=''; PF_CHILD=''; PF_SLEEP=''; PF_DOCKER_ROOT=''
PF_RESULT=''; PF_IMAGE=''; PF_REFUSED=0; PF_WAITS=0; PF_EXTRACTED=0; PF_HOST_BAD=0
PF_PULL_DEADLINE=0
PF_ARGS=(); PF_HOSTS=(); PF_CARRY=(); PF_UNCARRY=(); PF_IMAGES=()

pf_refuse() {
  PF_REFUSED=$(( PF_REFUSED + 1 ))
  printf 'refused: %s\n' "$*" >> "$PF_DIR/detail"
  if (( PF_REFUSED <= PF_MAX_LINES )); then
    error "$COMPONENT: preflight refused v$PF_V: $*"
  fi
}

pf_wait() {
  PF_WAITS=$(( PF_WAITS + 1 ))
  printf 'waits: %s\n' "$*" >> "$PF_DIR/detail"
  warn "$COMPONENT: preflight of v$PF_V waits: $*"
}

# Docker with an empty environment: Compose prefers a shell variable to .env, and DOCKER_HOST
# would point it elsewhere. HOME stays root's for the registry login.
pf_docker() {
  local secs="$1"
  shift
  timeout -k "$PF_KILL_AFTER" "$secs" env -i PATH="$PATH" HOME=/root LC_ALL=C docker "$@"
}

# A Docker call that can take long, its output in the detail file. It runs in the background so
# a stop signal ends the wait at once instead of after the timeout.
pf_long() {
  local secs="$1" rc=0
  shift
  timeout -k "$PF_KILL_AFTER" "$secs" env -i PATH="$PATH" HOME=/root LC_ALL=C docker "$@" \
    >> "$PF_DIR/detail" 2>&1 < /dev/null &
  PF_CHILD=$!
  wait "$PF_CHILD" || rc=$?
  PF_CHILD=''
  return "$rc"
}

# True when status $1 is that of a call `timeout` ended, by TERM or by the KILL after it.
pf_timed_out() {
  (( $1 == 124 || $1 == 137 ))
}

# Remove every throwaway container. Killing `docker run` leaves its container running.
pf_sweep() {
  local name
  for name in $(pf_docker "$PF_QUERY_TIMEOUT" ps -a --filter name=jsu-check- --format '{{.Names}}' 2>/dev/null | grep '^jsu-check-' || true); do
    pf_docker "$PF_QUERY_TIMEOUT" rm -f "$name" > /dev/null 2>&1 || true
  done
}

# Runs on every way out: keeps the last 64 KiB of tool output for root and removes the scratch.
pf_cleanup() {
  # A second stop signal must not cut the clean-up short: it is ignored until the sweep is done.
  trap - EXIT
  trap '' INT TERM HUP
  if [[ -n "$PF_SLEEP" ]]; then kill "$PF_SLEEP" 2>/dev/null || true; fi
  # Wait for the killed client before the sweep: a Docker client may ignore TERM and create its
  # container after a sweep that came too early. timeout's -k bounds the wait.
  if [[ -n "$PF_CHILD" ]]; then
    kill "$PF_CHILD" 2>/dev/null || true
    wait "$PF_CHILD" 2>/dev/null || true
  fi
  pf_sweep
  if [[ -n "$PF_DIR" && -d "$PF_DIR" ]]; then
    if [[ -f "$PF_DIR/detail" ]]; then
      ( umask 077; tail -c 65536 "$PF_DIR/detail" > "$STATE_DIR/.preflight-detail.new" ) 2>/dev/null &&
        mv -f "$STATE_DIR/.preflight-detail.new" "$STATE_DIR/preflight-detail" 2>/dev/null || true
    fi
    rm -rf -- "$PF_DIR"
  fi
  PF_DIR=''
  trap - INT TERM HUP
}

# Check 1: extract the release with read-tree and checkout-index, which unlike git archive honour
# no export-ignore. A link or submodule is refused first, so nothing below follows one.
pf_extract() {
  local entry mode path count=0 have
  while IFS= read -r -d '' entry; do
    mode="${entry%% *}"
    path="${entry#*$'\t'}"
    count=$(( count + 1 ))
    case "$mode" in
      120000) pf_refuse "$(clean "$path") is a symlink" ;;
      160000) pf_refuse "$(clean "$path") is a submodule" ;;
    esac
  done < <(git_r -C "$STACK_DIR" ls-tree -r --full-tree -z "$PF_COMMIT")
  if (( count == 0 )); then pf_refuse "its file list cannot be read"; fi
  if (( PF_REFUSED )); then return 0; fi
  mkdir "$PF_TREE"
  if ! GIT_INDEX_FILE="$PF_DIR/index" git_r -C "$STACK_DIR" read-tree "$PF_COMMIT" >> "$PF_DIR/detail" 2>&1 ||
     ! GIT_INDEX_FILE="$PF_DIR/index" git_r -C "$STACK_DIR" checkout-index -a -f --prefix="$PF_TREE/" >> "$PF_DIR/detail" 2>&1; then
    pf_refuse "its files cannot be extracted"
    return 0
  fi
  have="$(find "$PF_TREE" -type f | wc -l)"
  if (( have != count )); then
    pf_refuse "$have of its $count files were extracted"
    return 0
  fi
  PF_EXTRACTED=1
}

# Check 2.
pf_check_scripts() {
  local f
  while IFS= read -r -d '' f; do
    if ! bash -n "$f" >> "$PF_DIR/detail" 2>&1; then
      pf_refuse "$(clean "${f#"$PF_TREE"/}") fails bash -n"
    fi
  done < <(find "$PF_TREE" -type f -name '*.sh' -print0)
}

# Print a problem unless the file $2 (a path in the candidate) is tracked with its executable
# bit: cron and systemd run it directly. $1 names who runs it. crond_problems calls this.
script_problem() {
  local who="$1" rel="$2" mode
  mode="$(git_r -C "$STACK_DIR" ls-tree "$PF_COMMIT" -- "$rel" 2>/dev/null | awk '{ print $1 }')" || mode=""
  if [[ -z "$mode" ]]; then
    echo "$who runs $rel, which is not tracked"
  elif [[ "$mode" != 100755 ]]; then
    echo "$who runs $rel, which is stored $mode, not 100755"
  fi
}

# Print one line per problem in the cron.d file $1. Debian's cron reads /etc/cron.d/NAME only
# when NAME holds nothing but letters, digits, - and _, and it ignores the whole file when the
# last line has no newline or a schedule is one it rejects. Each job names the user it runs as,
# and a % that no single backslash escapes turns into a newline that cuts the command there. A
# job that runs an installed copy in /usr/local/lib/jelly-stack/ needs the host/ script that
# names that path as its INSTALLED_COPY.
crond_problems() {
  local file="$1" name rel path
  name="$(basename "$file")"
  [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] \
    || echo "$name: cron skips a file whose name holds anything but letters, digits, - and _"
  [[ -s "$file" && -z "$(tail -c 1 "$file")" ]] \
    || echo "$name: empty, or no newline at the end, where cron ignores the whole file"
  awk -v name="$name" '
    # True when s is a number from lo to hi, or one of the names.
    function num(s, lo, hi, names) {
      if (s ~ /^[0-9]+$/) return s + 0 >= lo && s + 0 <= hi
      return names != "" && index(names, " " tolower(s) " ") > 0
    }
    # True when the schedule field f is a list of values, ranges and steps cron accepts for lo
    # to hi. A step needs * or a range before it, and a step of 0 is refused.
    function field_ok(f, lo, hi, names,    n, items, i, r, s, ab) {
      n = split(f, items, ",")
      for (i = 1; i <= n; i++) {
        r = items[i]; s = ""
        if (index(r, "/")) {
          s = substr(r, index(r, "/") + 1); r = substr(r, 1, index(r, "/") - 1)
          if (s !~ /^[0-9]+$/ || s + 0 == 0) return 0
        }
        if (r == "*") continue
        if (split(r, ab, "-") == 2) {
          if (!num(ab[1], lo, hi, names) || !num(ab[2], lo, hi, names)) return 0
          continue
        }
        if (s != "" || !num(r, lo, hi, names)) return 0
      }
      return n > 0
    }
    /^[[:space:]]*(#|$)/ { next }
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ { next }
    {
      head = ($1 ~ /^@/) ? 1 : 5
      if (NF < head + 2) { print name ":" FNR ": a job needs its schedule, the user root and a command"; next }
      if (head == 1 && $1 !~ /^@(reboot|yearly|annually|monthly|weekly|daily|midnight|hourly)$/ ||
          head == 5 && !(field_ok($1, 0, 59, "") && field_ok($2, 0, 23, "") && field_ok($3, 1, 31, "") &&
                         field_ok($4, 1, 12, " jan feb mar apr may jun jul aug sep oct nov dec ") &&
                         field_ok($5, 0, 7, " sun mon tue wed thu fri sat ")))
        print name ":" FNR ": a schedule cron rejects, and with it the whole file"
      if ($(head + 1) != "root") print name ":" FNR ": runs as " $(head + 1) ", not root"
      cmd = $0
      for (i = 0; i <= head; i++) sub(/^[[:space:]]*[^[:space:]]+/, "", cmd)
      # cron takes a backslash as escaping the next character only, so a % after an even run of
      # backslashes is still bare.
      if (cmd ~ /(^|[^\\])(\\\\)*%/) print name ":" FNR ": a bare % ends the command there; write \\%"
    }' "$file"
  while read -r rel; do
    script_problem "$name" "$rel"
  done < <(grep -v '^[[:space:]]*#' "$file" | grep -oE '/srv/jelly-stack/[A-Za-z0-9_./-]+\.sh' \
             | sed 's|^/srv/jelly-stack/||' | sort -u)
  while read -r path; do
    rel="host/${path##*/}"
    if [[ "$(sed -n 's/^INSTALLED_COPY="\(.*\)"$/\1/p' "$rel" 2>/dev/null)" != "$path" ]]; then
      echo "$name runs $path, but no $rel names it as its INSTALLED_COPY"
    else
      script_problem "$name" "$rel"
    fi
  done < <(grep -v '^[[:space:]]*#' "$file" | grep -oE '/usr/local/lib/jelly-stack/[A-Za-z0-9_.-]+' | sort -u)
}

# Check 3. crond_problems reads paths from the top of the tree, and runs with the error handling
# off because its searches may find nothing.
pf_check_cron() {
  local f line found=0 out
  for f in "$PF_TREE"/host/cron.d/*; do
    [[ -f "$f" ]] || continue
    found=1
    out="$( trap - ERR; set +e; cd "$PF_TREE" && crond_problems "host/cron.d/${f##*/}" )" || true
    while IFS= read -r line; do
      if [[ -n "$line" ]]; then pf_refuse "cron: $line"; fi
    done <<< "$out"
  done
  if (( ! found )); then pf_refuse "it has no cron file in host/cron.d"; fi
}

# Check 4, on copies that point at the candidate, because verify needs ExecStart to exist.
pf_check_units() {
  local f unit dir="$PF_DIR/units"
  if ! command -v systemd-analyze > /dev/null; then
    pf_refuse "systemd-analyze is missing"
    return 0
  fi
  mkdir "$dir"
  for f in "$PF_TREE"/host/*.service; do
    [[ -f "$f" ]] || continue
    unit="$dir/${f##*/}"
    sed "s|/srv/jelly-stack/|$PF_TREE/|g" "$f" > "$unit"
    if ! timeout -k "$PF_KILL_AFTER" "$PF_TOOL_TIMEOUT" systemd-analyze verify --recursive-errors=one "$unit" \
         >> "$PF_DIR/detail" 2>&1; then
      pf_refuse "systemd-analyze rejects $(clean "${f##*/}")"
    fi
  done
}

# KEY's value in the host's .env, read and never sourced.
pf_env_value() {
  sed -n "s/^$1=//p" "$STACK_DIR/.env" 2>/dev/null | tail -n 1 | tr -d '\r' || true
}

# Check 5. Names keys and never a value.
pf_check_env() {
  local key
  if [[ ! -f "$PF_TREE/.env.example" ]]; then
    pf_refuse "it has no .env.example"
    return 0
  fi
  if [[ ! -f "$STACK_DIR/.env" ]]; then
    pf_refuse ".env is missing"
    return 0
  fi
  for key in $(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$PF_TREE/.env.example"); do
    if ! grep -q "^$key=" "$STACK_DIR/.env"; then
      pf_refuse ".env has no key $key"
    elif grep -qE "^$key=[[:space:]]*$" "$STACK_DIR/.env"; then
      warn "$COMPONENT: preflight of v$PF_V: .env has an empty value for $key"
    fi
  done
  PF_CONF="$(pf_env_value DOCKERCONFDIR)"
  PF_CONF="${PF_CONF%/}"
  if [[ "$PF_CONF" != "$STACK_DIR" ]]; then
    pf_refuse "DOCKERCONFDIR in .env is not $STACK_DIR"
  fi
}

# Check 6. A tracked X.example outside host/ stands for a host-only file X, so a release that adds
# one is covered, unless the release tracks X itself. The live copy goes into the scratch tree for
# the config checks.
pf_check_host_files() {
  local f rel
  while IFS= read -r -d '' f; do
    rel="${f#"$PF_TREE"/}"
    rel="${rel%.example}"
    [[ "$rel" != .env && "$rel" != host/* && ! -e "$PF_TREE/$rel" ]] || continue
    if [[ ! -f "$STACK_DIR/$rel" ]]; then
      pf_refuse "the host-only file $(clean "$rel") is missing"
    elif ! cp -- "$STACK_DIR/$rel" "$PF_TREE/$rel" 2>> "$PF_DIR/detail"; then
      pf_refuse "the host-only file $(clean "$rel") cannot be read"
    fi
  done < <(find "$PF_TREE" -type f -name '*.example' -print0)
}

# Check 7. A line is a path that may start with one of the two folder variables of .env.
pf_check_required() {
  local line path storage
  if [[ ! -f "$PF_TREE/host/required-paths" ]]; then
    pf_refuse "it has no host/required-paths"
    return 0
  fi
  [[ -f "$STACK_DIR/.env" ]] || return 0
  storage="$(pf_env_value DOCKERSTORAGEDIR)"
  storage="${storage%/}"
  while IFS= read -r line; do
    path="${line//'${DOCKERSTORAGEDIR}'/$storage}"
    path="${path//'${DOCKERCONFDIR}'/$PF_CONF}"
    if [[ "$path" != /* || "$path" == *'$'* || "$path/" == */../* ]]; then
      pf_refuse "host/required-paths has a line that is no absolute path: $(clean "$line")"
    elif [[ ! -e "$path" ]]; then
      pf_refuse "required path is missing: $(clean "$line")"
    fi
  done < <(policy_lines "$PF_TREE/host/required-paths")
}

# Print the free KiB on the disk that holds $1.
pf_free_kb() {
  df -Pk -- "$1" 2>/dev/null | awk 'NR == 2 { print $4 }' || true
}

# Check 8, and whether Docker answers at all.
pf_check_space() {
  local free
  PF_DOCKER_ROOT="$(pf_docker "$PF_QUERY_TIMEOUT" info --format '{{.DockerRootDir}}' 2>> "$PF_DIR/detail")" || PF_DOCKER_ROOT=""
  if [[ "$PF_DOCKER_ROOT" != /* ]]; then
    PF_DOCKER_ROOT=''
    pf_wait "Docker does not answer"
  fi
  free="$(pf_free_kb "$STACK_DIR")"
  if [[ ! "$free" =~ ^[0-9]+$ ]]; then
    pf_refuse "the free space on the stack's disk cannot be read"
  elif (( free < PF_STACK_MIN_KB )); then
    pf_refuse "only $(( free / 1024 )) MiB free on the stack's disk; it needs $(( PF_STACK_MIN_KB / 1048576 )) GiB"
  fi
  [[ -n "$PF_DOCKER_ROOT" ]] || return 0
  free="$(pf_free_kb "$PF_DOCKER_ROOT")"
  if [[ ! "$free" =~ ^[0-9]+$ ]]; then
    pf_refuse "the free space on Docker's disk cannot be read"
  elif (( free < PF_DOCKER_MIN_KB )); then
    pf_refuse "only $(( free / 1024 )) MiB free on Docker's disk; it needs $(( PF_DOCKER_MIN_KB / 1048576 )) GiB"
  fi
}

# Check 9.
pf_check_tools() {
  local out version
  out="$(pf_docker "$PF_QUERY_TIMEOUT" compose version --short 2>> "$PF_DIR/detail")" || out=""
  out="${out#v}"
  if [[ "$out" =~ ^($SEMVER) ]]; then
    version="${BASH_REMATCH[1]}"
    if newer "$PF_MIN_COMPOSE" "$version"; then
      pf_refuse "Compose $version is older than $PF_MIN_COMPOSE"
    fi
  else
    pf_refuse "Docker Compose is missing, or its version cannot be read"
  fi
  if ! python3 -I -c pass > /dev/null 2>&1; then
    pf_refuse "python3 is missing"
  fi
}

# True when the release adding PATH would land on something the host already has that the
# installed commit does not track: the path itself, or a link or file where it needs a folder.
pf_collides() {
  local p="$1" installed_commit="$2"
  if [[ -e "$STACK_DIR/$p" || -L "$STACK_DIR/$p" ]]; then return 0; fi
  while [[ "$p" == */* ]]; do
    p="${p%/*}"
    if [[ -L "$STACK_DIR/$p" || ( -e "$STACK_DIR/$p" && ! -d "$STACK_DIR/$p" ) ]] &&
       ! git_r -C "$STACK_DIR" cat-file -e "$installed_commit:$p" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

# Checks 10 to 14, against the recorded release, so not while none is recorded. A path the
# release deletes and now ignores counts, because the checkout would delete the host's file,
# unless the release turns it host-only beside its X.example: then the install carries the host's
# file across (PF_CARRY). A path it adds that the installed release keeps host-only is moved
# aside instead (PF_UNCARRY).
pf_check_installed() {
  local installed="$1" commit="$2" head changed status path rc=0
  local -a deleted=()
  if ! installed_copy_matches "$commit"; then
    pf_refuse "the installed updater differs from v$installed's host/update-release.sh"
  fi
  head="$(git_r -C "$STACK_DIR" rev-parse HEAD 2>/dev/null)" || head=""
  if [[ "$head" != "$commit" ]]; then
    pf_refuse "HEAD of $STACK_DIR is ${head:0:12}, not the recorded ${commit:0:12}"
  fi
  changed="$(git_r --no-optional-locks -C "$STACK_DIR" status --porcelain --untracked-files=no 2>> "$PF_DIR/detail")" || changed="unreadable"
  if [[ -n "$changed" ]]; then
    pf_refuse "tracked files changed on the host: $(clean "$(cut -c4- <<< "$changed" | tr '\n' ' ')")"
  fi
  git_r -C "$STACK_DIR" diff --no-ext-diff --name-status --no-renames -z "$commit" "$PF_COMMIT" \
    > "$PF_DIR/changes" 2>> "$PF_DIR/detail" || rc=$?
  if pf_timed_out "$rc"; then pf_wait "git did not answer in time in check 13"; return 0; fi
  if (( rc != 0 )); then
    pf_refuse "the files the release changes cannot be listed"
    return 0
  fi
  while IFS= read -r -d '' status && IFS= read -r -d '' path; do
    if [[ "$status" == A ]]; then
      if ! pf_collides "$path" "$commit"; then
        continue
      elif pf_host_only_in "$commit" "$path"; then
        PF_UNCARRY+=("$path")
      else
        pf_refuse "the release adds $(clean "$path"), which already exists on the host; it stays untouched"
      fi
    elif [[ "$status" == D ]]; then
      deleted+=("$path")
    fi
  done < "$PF_DIR/changes"
  (( ${#deleted[@]} )) || return 0
  # check-ignore exits 1 when it ignores none of them; only a higher status is a failure.
  printf '%s\n' "${deleted[@]}" | git_r -C "$PF_TREE" --git-dir="$STACK_DIR/.git" --work-tree="$PF_TREE" \
    check-ignore --no-index --stdin > "$PF_DIR/ignored" 2>> "$PF_DIR/detail" || rc=$?
  if pf_timed_out "$rc"; then pf_wait "git did not answer in time in check 14"; return 0; fi
  if (( rc > 1 )); then
    pf_refuse "git cannot tell whether the files the release deletes would become ignored"
    return 0
  fi
  while IFS= read -r path; do
    if [[ -f "$PF_TREE/$path.example" && -f "$STACK_DIR/$path" && ! -L "$STACK_DIR/$path" ]]; then
      PF_CARRY+=("$path")
    else
      pf_refuse "$(clean "$path") would become ignored, and the install would delete it"
    fi
  done < "$PF_DIR/ignored"
}

# True when COMMIT keeps PATH host-only: it tracks PATH.example but not PATH, and the host holds
# PATH as a plain file.
pf_host_only_in() {
  local commit="$1" p="$2"
  [[ -f "$STACK_DIR/$p" && ! -L "$STACK_DIR/$p" ]] &&
    git_r -C "$STACK_DIR" cat-file -e "$commit:$p.example" 2>/dev/null &&
    ! git_r -C "$STACK_DIR" cat-file -e "$commit:$p" 2>/dev/null
}

# Compose on the files in folder $1 with the host's .env and every profile.
pf_compose() {
  local dir="$1"
  shift
  pf_docker "$PF_TOOL_TIMEOUT" compose -p jelly-stack --project-directory "$dir" \
    -f "$dir/docker-compose.yml" --env-file "$STACK_DIR/.env" --profile '*' "$@"
}

# Write the parser of Compose's model. It prints services, bind mounts and the images to pull,
# never an environment, and fails on a model with no services or no mounts, so a format it cannot
# read never passes. An image a service builds is made on this host: no registry has it, and
# anyone could register its name in one, so it is not pulled for any service.
pf_write_parser() {
  cat > "$PF_DIR/model.py" <<'PY'
import json, posixpath, re, sys

sys.stdout.reconfigure(newline="\n")
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*\Z")


def plain(s):
    return isinstance(s, str) and s != "" and not any(ord(c) < 32 or ord(c) == 127 for c in s)


model = json.load(sys.stdin)
services = model.get("services") or {}
built = {svc.get("image") for svc in services.values() if svc.get("build")}
mounts = 0
for name, svc in services.items():
    image = svc.get("image") or "-"
    container = svc.get("container_name") or name
    if not (NAME.match(name) and NAME.match(container) and plain(image)):
        sys.exit(2)
    print("S", name, container, image, sep="\t")
    if image not in built and not svc.get("build"):
        print("P", name, image, sep="\t")
    for v in svc.get("volumes") or []:
        if v.get("type") == "bind":
            if not (plain(v.get("source")) and plain(v.get("target"))):
                sys.exit(2)
            print("B", name, posixpath.normpath(v["source"]), posixpath.normpath(v["target"]), sep="\t")
            mounts += 1
sys.exit(0 if services and mounts else 2)
PY
}

# Check 17: a bind source must exist on the host or in the release.
pf_check_mounts() {
  local kind svc src dst rel
  while IFS=$'\t' read -r kind svc src dst; do
    [[ "$kind" == B ]] || continue
    rel="${src#"$PF_CONF"/}"
    if [[ "$rel" != "$src" && -e "$PF_TREE/$rel" ]] || [[ -e "$src" ]]; then continue; fi
    pf_refuse "$svc mounts $(clean "$rel"), which exists neither on the host nor in the release"
  done < "$PF_DIR/model"
}

# Pipe Compose's model into the Python file $1, with its output in file $2. Returns 124 when
# Compose timed out: pipefail alone would report the parser's failure on the cut-off model.
pf_model_into() {
  local script="$1" out="$2"
  if pf_compose "$PF_TREE" config --format json 2>> "$PF_DIR/detail" |
     python3 -I "$script" >> "$out" 2>> "$PF_DIR/detail"; then
    return 0
  else
    local -a status=("${PIPESTATUS[@]}")
    if pf_timed_out "${status[0]}"; then return 124; fi
    return 1
  fi
}

# Checks 15 to 18. The mask checker comes from the installed release, so a release cannot weaken
# its own check; only a host with nothing recorded uses the release's.
pf_check_compose() {
  local installed_commit="$1" rc=0
  pf_compose "$PF_TREE" config -q >> "$PF_DIR/detail" 2>&1 || rc=$?
  if pf_timed_out "$rc"; then pf_wait "Compose did not answer"; return 0; fi
  if (( rc != 0 )); then
    pf_refuse "Compose cannot load the release with this host's .env"
    return 0
  fi
  if [[ -n "$installed_commit" ]]; then
    pf_compose "$STACK_DIR" config -q >> "$PF_DIR/detail" 2>&1 || rc=$?
    if pf_timed_out "$rc"; then pf_wait "Compose did not answer"; return 0; fi
    if (( rc != 0 )); then
      pf_refuse "Compose cannot load the installed Compose files, which a rollback needs"
      return 0
    fi
  fi
  pf_write_parser
  pf_model_into "$PF_DIR/model.py" "$PF_DIR/model" || rc=$?
  if pf_timed_out "$rc"; then pf_wait "Compose did not answer"; return 0; fi
  if (( rc != 0 )); then
    pf_refuse "Compose's model has no services or no mounts, or cannot be read"
    return 0
  fi
  pf_check_mounts
  if ! git_r -C "$STACK_DIR" show "${installed_commit:-$PF_COMMIT}:scripts/ci/check-image-mask.py" \
       > "$PF_DIR/mask.py" 2>> "$PF_DIR/detail"; then
    pf_refuse "the backup image mask cannot be checked: no check-image-mask.py"
    return 0
  fi
  pf_model_into "$PF_DIR/mask.py" "$PF_DIR/detail" || rc=$?
  if pf_timed_out "$rc"; then pf_wait "Compose did not answer"; return 0; fi
  if (( rc != 0 )); then
    pf_refuse "a service could reach the backup image without its empty read-only mask"
  fi
}

# Fill PF_ARGS with SERVICE's config mounts, read-only at their targets: what the scratch tree
# holds, and what only the host holds in the folder of the tool's main file CONFIG, such as
# nginx's certificates, because the tool would read its image's defaults there. CONFIG itself
# must come from the release, and live data elsewhere never goes in.
pf_mounts() {
  local service="$1" config="$2" kind svc src dst rel
  PF_ARGS=()
  while IFS=$'\t' read -r kind svc src dst; do
    [[ "$kind" == B && "$svc" == "$service" ]] || continue
    rel="${src#"$PF_CONF"/}"
    if [[ "$rel" != "$src" && -e "$PF_TREE/$rel" ]]; then
      PF_ARGS+=(--mount "type=bind,source=$PF_TREE/$rel,target=$dst,readonly")
    elif [[ "$dst" == "${config%/*}"/* && "$dst" != "$config" ]]; then
      PF_ARGS+=(--mount "type=bind,source=$src,target=$dst,readonly")
    fi
  done < "$PF_DIR/model"
}

# Pull IMAGE into PF_IMAGE within what is left of the run's one pull budget, or wait. A pull that
# ran out of time uses up the budget, so a stuck registry costs the limit once.
pf_pull() {
  local image="$1" left rc=0
  if (( PF_PULL_DEADLINE == 0 )); then PF_PULL_DEADLINE=$(( SECONDS + PF_PULL_TIMEOUT )); fi
  left=$(( PF_PULL_DEADLINE - SECONDS ))
  if (( left > 0 )); then
    pf_long "$left" pull "$image" || rc=$?
    if (( rc == 0 )); then
      PF_IMAGE="$image"
      return 0
    fi
    if pf_timed_out "$rc"; then PF_PULL_DEADLINE=-1; fi
  fi
  pf_wait "could not pull $(clean "$image") within $PF_PULL_TIMEOUT seconds"
}

# True when NAME can be an image name, and Docker cannot read it as an option.
pf_image_name() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/:@-]*$ ]]
}

# 0 when the host has IMAGE, 1 when Docker says it has not, 2 when Docker gives no clear answer.
pf_has_image() {
  local err rc=0
  err="$(pf_docker "$PF_QUERY_TIMEOUT" image inspect "$1" 2>&1 > /dev/null < /dev/null)" || rc=$?
  if (( rc == 0 )); then return 0; fi
  if grep -qi 'no such image' <<< "$err"; then return 1; fi
  return 2
}

# Set PF_IMAGE to what SERVICE's check runs in: the image its container runs while the name is
# unchanged, else the local image of that name, else a pull. A failed pull waits.
pf_image() {
  local service="$1" line container image cfg rc=0
  PF_IMAGE=''
  line="$(awk -F '\t' -v s="$service" '$1 == "S" && $2 == s { print $3 "\t" $4; exit }' "$PF_DIR/model")"
  if [[ -z "$line" ]]; then
    pf_refuse "the release has no service $service to check"
    return 0
  fi
  container="${line%%$'\t'*}"
  image="${line#*$'\t'}"
  if ! pf_image_name "$image"; then
    pf_refuse "service $service has no usable image name"
    return 0
  fi
  cfg="$(pf_docker "$PF_QUERY_TIMEOUT" inspect -f '{{.Config.Image}}' "$container" 2> "$PF_DIR/inspect-error")" || rc=$?
  cat "$PF_DIR/inspect-error" >> "$PF_DIR/detail"
  # Only a container that does not exist yet goes on to a local image or a pull; any other failure
  # would test the config with an image the stack may not run.
  if (( rc != 0 )) && ! grep -qiE 'no such (object|container)' "$PF_DIR/inspect-error"; then
    pf_wait "Docker cannot say which image container $container runs"
    return 0
  fi
  if (( rc == 0 )) && [[ "$cfg" == "$image" ]]; then
    PF_IMAGE="$(pf_docker "$PF_QUERY_TIMEOUT" inspect -f '{{.Image}}' "$container" 2>/dev/null)" || PF_IMAGE=""
    if [[ -n "$PF_IMAGE" ]]; then return 0; fi
  fi
  if pf_docker "$PF_QUERY_TIMEOUT" image inspect "$image" > /dev/null 2>&1; then
    PF_IMAGE="$image"
    return 0
  fi
  pf_pull "$image"
}

# NAME, which config FILE resolves when it loads, as a stub address for the check. A stopped
# container waits, because the real load would fail too, and so does one Docker cannot answer
# for. One that does not exist is fine only when this release adds its service.
pf_host() {
  local name="$1" file="$2" state rc=0
  state="$(pf_docker "$PF_QUERY_TIMEOUT" inspect -f '{{.State.Running}}' "$name" 2> "$PF_DIR/inspect-error")" || rc=$?
  cat "$PF_DIR/inspect-error" >> "$PF_DIR/detail"
  if (( rc == 0 )) && [[ "$state" == true ]]; then
    PF_HOSTS+=(--add-host "$name:127.0.0.1")
  elif (( rc == 0 )) && [[ "$state" == false ]]; then
    pf_wait "container $name is not running"
    PF_HOST_BAD=1
  elif (( rc == 0 )) || ! grep -qiE 'no such (object|container)' "$PF_DIR/inspect-error"; then
    pf_wait "Docker cannot say whether container $name runs"
    PF_HOST_BAD=1
  elif awk -F '\t' -v n="$name" '$1 == "S" && ($2 == n || $3 == n) { f = 1 } END { exit !f }' "$PF_DIR/model"; then
    PF_HOSTS+=(--add-host "$name:127.0.0.1")
  else
    pf_refuse "$file names $name, which no service provides"
    PF_HOST_BAD=1
  fi
}

# Run one check in a throwaway container: no network, nothing to Docker's log, which Promtail
# ships, and no pull. A stop ends the client and never goes to the container's PID 1, which can
# ignore it; the sweep removes the container. MODE is `exits` for a tool that ends, `stays` for
# one that runs on when it works. CONFIG is the path the tool reads: without the release's file
# there, nginx and Squid would pass on the default in their image. Docker's own options come
# before --, the tool's arguments after it.
pf_tool() {
  local tool="$1" service="$2" mode="$3" config="$4" rc=0 secs="$PF_TOOL_TIMEOUT"
  local waits="$PF_WAITS" refused="$PF_REFUSED" name="jsu-check-$$-$1"
  local -a opts=()
  shift 4
  while [[ "$1" != -- ]]; do
    opts+=("$1")
    shift
  done
  shift
  pf_mounts "$service" "$config"
  if [[ "${PF_ARGS[*]}" != *",target=$config,readonly"* ]]; then
    pf_refuse "$tool cannot be checked: $config is not mounted from the release"
    PF_HOSTS=()
    PF_HOST_BAD=0
    return 0
  fi
  # A check that already waits for a container, or refused one, pulls nothing.
  if (( PF_HOST_BAD )); then
    PF_HOSTS=()
    PF_HOST_BAD=0
    return 0
  fi
  pf_image "$service"
  if (( PF_WAITS > waits || PF_REFUSED > refused )) || [[ -z "$PF_IMAGE" ]]; then
    PF_HOSTS=()
    return 0
  fi
  if [[ "$mode" == stays ]]; then
    pf_stays "$tool" "$name" "${opts[@]}" -- "$@"
    PF_HOSTS=()
    return 0
  fi
  pf_long "$secs" run --rm --name "$name" --network none --pull never --log-driver none --sig-proxy=false \
    --security-opt no-new-privileges "${PF_HOSTS[@]}" "${PF_ARGS[@]}" "${opts[@]}" "$PF_IMAGE" "$@" || rc=$?
  PF_HOSTS=()
  case "$mode:$rc" in
    exits:0) ;;
    *:124|*:137) pf_wait "the $tool check did not finish within $secs seconds" ;;
    *:125) pf_wait "Docker could not start the $tool check" ;;
    # HUP, INT or TERM, as a restart of Docker sends: the tool never finished, so nothing is known.
    *:129|*:130|*:143) pf_wait "the $tool check was stopped by a signal" ;;
    *) pf_refuse "$tool rejects the release's config; see $STATE_DIR/preflight-detail" ;;
  esac
}

# A check whose tool runs until it is stopped, as Promtail's dry run does: it passes when the
# container still runs after PF_PROMTAIL_SECONDS. The check then removes the container, which
# ends the client too. It sends the client no signal: a Docker client started with
# --sig-proxy=false may ignore TERM and wait for its container, so a timeout would only kill it.
# The overall limit stays as a backstop for a client that hangs.
pf_stays() {
  local tool="$1" name="$2" rc=0 state alive=0
  local -a opts=()
  shift 2
  while [[ "$1" != -- ]]; do
    opts+=("$1")
    shift
  done
  shift
  timeout -k "$PF_KILL_AFTER" "$PF_TOOL_TIMEOUT" env -i PATH="$PATH" HOME=/root LC_ALL=C docker run --rm \
    --name "$name" --network none --pull never --log-driver none --sig-proxy=false \
    --security-opt no-new-privileges "${PF_HOSTS[@]}" "${PF_ARGS[@]}" "${opts[@]}" "$PF_IMAGE" "$@" \
    >> "$PF_DIR/detail" 2>&1 < /dev/null &
  PF_CHILD=$!
  # In the background, so a stop signal is handled at once, not after the sleep.
  sleep "$PF_PROMTAIL_SECONDS" &
  PF_SLEEP=$!
  wait "$PF_SLEEP" || true
  PF_SLEEP=''
  # A pass needs the client still attached: one that failed at once, for example on a name a
  # leftover container still holds, must not pass on that container.
  if kill -0 "$PF_CHILD" 2>/dev/null; then alive=1; fi
  state="$(pf_docker "$PF_QUERY_TIMEOUT" inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" || state=""
  pf_docker "$PF_QUERY_TIMEOUT" rm -f "$name" > /dev/null 2>&1 || true
  wait "$PF_CHILD" || rc=$?
  PF_CHILD=''
  if (( alive )) && [[ "$state" == true ]]; then
    return 0
  fi
  # Otherwise the client's status says why: the tool ended by itself with its own status, or the
  # container never started, or something killed it, and the client ended at the backstop.
  case "$rc" in
    124|137) pf_wait "the $tool check did not keep running for $PF_PROMTAIL_SECONDS seconds" ;;
    125) pf_wait "Docker could not start the $tool check" ;;
    # HUP, INT or TERM, as a restart of Docker sends: the tool never finished, so nothing is known.
    129|130|143) pf_wait "the $tool check was stopped by a signal" ;;
    *) pf_refuse "$tool rejects the release's config; see $STATE_DIR/preflight-detail" ;;
  esac
}

# Checks 19 to 24. nginx and Squid resolve container names while they load, so each gets them.
pf_check_configs() {
  local name
  PF_HOSTS=()
  PF_HOST_BAD=0
  for name in $(awk '$1 == "server" && $2 ~ /^[A-Za-z][A-Za-z0-9_.-]*:[0-9]+;$/ { sub(/:.*/, "", $2); print $2 }' \
                  "$PF_TREE"/nginx/nginx.conf "$PF_TREE"/nginx/conf.d/*.conf 2>/dev/null | sort -u || true); do
    pf_host "$name" nginx.conf
  done
  pf_tool nginx nginx exits /etc/nginx/nginx.conf --entrypoint nginx -- -t
  for name in $(awk '$1 == "acl" && $3 == "src" { for (i = 4; i <= NF; i++) { if ($i ~ /^#/) break; if ($i ~ /^[A-Za-z][A-Za-z0-9_.-]*$/) print $i } }' \
                  "$PF_TREE/squid/squid.conf" 2>/dev/null | sort -u || true); do
    pf_host "$name" squid.conf
  done
  pf_tool squid squid exits /etc/squid/squid.conf --entrypoint squid -- -k parse -f /etc/squid/squid.conf
  pf_tool promtool prometheus exits /etc/prometheus/prometheus.yml --entrypoint promtool -- \
    check config /etc/prometheus/prometheus.yml
  pf_tool loki loki exits /etc/loki/loki-config.yml -- -config.file=/etc/loki/loki-config.yml -verify-config
  pf_tool blackbox blackbox-exporter exits /etc/blackbox-exporter/config.yml -- \
    --config.file=/etc/blackbox-exporter/config.yml --config.check
  # A release may collect its logs with another program; the others are in every release.
  if awk -F '\t' '$1 == "S" && $2 == "promtail" { f = 1 } END { exit !f }' "$PF_DIR/model"; then
    pf_tool promtail promtail stays /etc/promtail/promtail-config.yml --tmpfs /positions -- \
      -config.file=/etc/promtail/promtail-config.yml -dry-run
  else
    info "$COMPONENT: v$PF_V has no service promtail; its config check is left out"
  fi
}

# Check 25. The install recreates services without a pull, so every image the release names must
# be here before it. The first one that cannot be pulled ends the check: the run waits anyway, and
# the next one goes on from what is here. PF_IMAGES keeps the names for the install.
pf_check_images() {
  local kind svc image rc waits="$PF_WAITS"
  local -A seen=()
  while IFS=$'\t' read -r kind svc image; do
    [[ "$kind" == P && -z "${seen[$image]:-}" ]] || continue
    seen[$image]=1
    if ! pf_image_name "$image"; then
      pf_refuse "service $svc has no usable image name"
      return 0
    fi
    PF_IMAGES+=("$image")
    rc=0
    pf_has_image "$image" || rc=$?
    if (( rc == 1 )); then
      pf_pull "$image"
    elif (( rc != 0 )); then
      pf_wait "Docker cannot say whether image $(clean "$image") is here"
    fi
    if (( PF_WAITS > waits )); then return 0; fi
  done < "$PF_DIR/model"
}

# Test verified release V at COMMIT and set PF_RESULT to passed, refused or waits. INSTALLED and
# INSTALLED_COMMIT are empty while none is recorded. File and host checks all run, so one night shows
# every problem; the Docker checks need them to pass. Call it plainly, so errexit holds inside.
preflight() {
  local v="$1" commit="$2" installed="$3" installed_commit="$4"
  STEP='PREFLIGHT'
  PF_V="$v"; PF_COMMIT="$commit"; PF_REFUSED=0; PF_WAITS=0; PF_EXTRACTED=0; PF_RESULT=''; PF_CONF=''
  PF_PULL_DEADLINE=0; PF_CARRY=(); PF_UNCARRY=(); PF_IMAGES=()
  # Replaced at the end, so a run that stops leaves no older outcome to read as this one's.
  pf_write_result unfinished
  rm -rf -- "$STATE_DIR"/.preflight.*
  PF_DIR="$(mktemp -d "$STATE_DIR/.preflight.XXXXXXXX")"
  PF_TREE="$PF_DIR/tree"
  trap pf_cleanup EXIT
  trap 'exit 143' INT TERM HUP
  ( umask 077; : > "$PF_DIR/detail" )
  pf_sweep
  pf_extract
  if (( PF_EXTRACTED )); then
    pf_check_scripts
    pf_check_cron
    pf_check_units
    pf_check_env
    pf_check_host_files
    pf_check_required
    pf_check_space
    pf_check_tools
    if [[ -n "$installed" ]]; then pf_check_installed "$installed" "$installed_commit"; fi
    if (( PF_REFUSED == 0 && PF_WAITS == 0 )); then pf_check_compose "$installed_commit"; fi
    if (( PF_REFUSED == 0 && PF_WAITS == 0 )); then pf_check_configs; fi
    if (( PF_REFUSED == 0 && PF_WAITS == 0 )); then pf_check_images; fi
  fi
  if (( PF_REFUSED > PF_MAX_LINES )); then
    error "$COMPONENT: preflight refused v$v: $(( PF_REFUSED - PF_MAX_LINES )) more problems; see $STATE_DIR/preflight-detail"
  fi
  if (( PF_REFUSED )); then
    PF_RESULT=refused
  elif (( PF_WAITS )); then
    PF_RESULT=waits
  else
    PF_RESULT=passed
    success "$COMPONENT: v$v passed the preflight"
  fi
  pf_write_result "$PF_RESULT"
  pf_cleanup
}

# Record OUTCOME of the preflight of PF_V, with the time, for --status.
pf_write_result() {
  printf 'v%s %s %s\n' "$PF_V" "$1" "$(date +'%Y-%m-%d %H:%M:%S')" > "$STATE_DIR/.preflight-result.new"
  mv -f "$STATE_DIR/.preflight-result.new" "$STATE_DIR/preflight-result"
}

# =======================================================
#                       INSTALL
# =======================================================

# Installs one release that passed the preflight, then runs the health gate. The old updater does
# all of it, and the release's own updater is installed only after the gate. The transaction file
# says an install is under way: while it exists every other run stops. Any failure before the gate
# passed, an error, TERM or a failed step, ends in ap_exit, which rolls back. HUP and INT are
# ignored, so a closed terminal cannot stop an install halfway.

AP_DIR=''; AP_V=''; AP_WAS=''; AP_OLD=''; AP_NEW=''; AP_T0=''; AP_CHILD=''; AP_FAILED=''
AP_RESULT=''; AP_ROLLBACK=0; AP_TRANSIENT=0; AP_FW=0; AP_SEAL=''
AP_RECREATE=(); AP_RESTART=(); AP_ADDED=()

# Put everything written so far on the disk. ap_mark does it before and after its line, so after a
# power cut the transaction exists, and what it says is done is really there. A sync that fails
# stops nothing.
tx_sync() { sync -f -- "$STATE_DIR" "$STACK_DIR" 2>/dev/null || true; }
ap_mark() { tx_sync; printf '%s\n' "$1" >> "$TRANSACTION"; tx_sync; }
# The words given, each with a space on both sides, so " name " matches one whole name. "$*"
# alone would join them with a newline, the first character of IFS here.
spaced() {
  local IFS=' '
  printf ' %s ' "$*"
}
tx_has() { grep -qxF -- "$1" "$TRANSACTION" 2>/dev/null; }
tx_get() { sed -n "s/^$1=//p" "$TRANSACTION" 2>/dev/null | tail -n 1; }

# A call that can take long, its output in the detail file. It runs in the background, so TERM
# reaches the trap at once and ap_exit can end the call before it rolls back.
ap_long() {
  local secs="$1" rc=0
  shift
  timeout -k "$PF_KILL_AFTER" "$secs" "$@" >> "$AP_DIR/detail" 2>&1 < /dev/null &
  AP_CHILD=$!
  wait "$AP_CHILD" || rc=$?
  AP_CHILD=''
  return "$rc"
}

# Compose on the checkout with the host's .env and every profile.
ap_compose() {
  ap_long "$AP_UP_TIMEOUT" env -i PATH="$PATH" HOME=/root LC_ALL=C docker compose -p jelly-stack \
    --project-directory "$STACK_DIR" -f "$STACK_DIR/docker-compose.yml" --env-file "$STACK_DIR/.env" \
    --profile '*' "$@"
}

# Write the hasher of Compose's model: one line per service with its container and a hash of its
# whole config, and one per bind source. It prints no value from the model.
ap_write_hasher() {
  cat > "$AP_DIR/hash.py" <<'PY'
import hashlib, json, posixpath, re, sys

sys.stdout.reconfigure(newline="\n")
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*\Z")
model = json.load(sys.stdin)
services = model.get("services") or {}
for name, svc in sorted(services.items()):
    container = svc.get("container_name") or name
    if not (NAME.match(name) and NAME.match(container)):
        sys.exit(2)
    digest = hashlib.sha256(json.dumps(svc, sort_keys=True).encode()).hexdigest()
    print("S", name, container, digest, sep="\t")
    for v in svc.get("volumes") or []:
        if v.get("type") == "bind" and isinstance(v.get("source"), str):
            print("B", name, posixpath.normpath(v["source"]), sep="\t")
sys.exit(0 if services else 2)
PY
}

# Compose's model of the checkout as the hasher's lines, in file $1.
ap_model() {
  pf_compose "$STACK_DIR" config --format json 2>> "$AP_DIR/detail" | python3 -I "$AP_DIR/hash.py" > "$1" 2>> "$AP_DIR/detail"
}

# One line per stack container: name, running, health (none without a health check), restarts.
ap_states() {
  local ids
  ids="$(pf_docker "$PF_QUERY_TIMEOUT" ps -aq --filter label=com.docker.compose.project=jelly-stack 2>> "$AP_DIR/detail")" || return 1
  [[ -n "$ids" ]] || return 0
  # shellcheck disable=SC2086  # One argument per container id.
  pf_docker "$PF_QUERY_TIMEOUT" inspect --format \
    '{{.Name}} {{.State.Running}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{.RestartCount}}' \
    $ids 2>> "$AP_DIR/detail" | sed 's|^/||'
}

# Print why the containers in $AP_DIR/now fall short of the baseline: one that ran must run, one
# that was healthy must be healthy again, and none may turn unhealthy. The install's new
# containers must run, and be healthy if they have a health check.
gate_reasons() {
  awk -v added="$(spaced "${AP_ADDED[@]}")" '
    FNR == NR { run[$1] = $2; health[$1] = $3; next }
    { base_run[$1] = $2; base_health[$1] = $3 }
    END {
      n = split(added, a, " ")
      for (i = 1; i <= n; i++) { base_run[a[i]] = "true"; base_health[a[i]] = "new" }
      for (c in base_run) {
        if (base_run[c] != "true") continue
        if (run[c] != "true") { print "container " c " is not running"; continue }
        if ((base_health[c] == "healthy" && health[c] != "healthy") ||
            (base_health[c] == "new" && health[c] != "healthy" && health[c] != "none") ||
            (base_health[c] != "unhealthy" && health[c] == "unhealthy"))
          print "container " c " is not healthy"
      }
    }' "$AP_DIR/now" "$AP_DIR/baseline" | sort
}

# The health gate: the containers within GATE_TRIES rounds of 5 s, then a soak in which no
# restart count may grow, the firewall, its catch-all DROPs, nginx -t, and Grafana's provisioning
# when the install touched Grafana. Each reason is a [WARN]; returns 1 when one holds.
gate() {
  local tries=0 reasons i fp applied stale rules subnet bad=0
  while :; do
    if ! ap_states > "$AP_DIR/now"; then
      reasons='Docker does not answer'
    elif [[ ! -s "$AP_DIR/now" ]]; then
      reasons='Docker lists no container of the stack'
    else
      reasons="$(gate_reasons)"
    fi
    [[ -n "$reasons" ]] || break
    tries=$(( tries + 1 ))
    if (( tries >= GATE_TRIES )); then
      while IFS= read -r i; do warn "$COMPONENT: health gate: $i"; done <<< "$reasons"
      return 1
    fi
    sleep 5
  done
  cp "$AP_DIR/now" "$AP_DIR/soak"
  for (( i = 0; i < SOAK_SECONDS / 5; i++ )); do sleep 5; done
  if ! ap_states > "$AP_DIR/now" || [[ ! -s "$AP_DIR/now" ]]; then
    warn "$COMPONENT: health gate: Docker does not answer, or lists no container of the stack"
    return 1
  fi
  reasons="$(gate_reasons)"
  reasons+=$'\n'"$(awk 'FNR == NR { n[$1] = $4; next } ($1 in n) && $4 > n[$1] { print "container " $1 " restarted during the soak" }' \
                     "$AP_DIR/soak" "$AP_DIR/now")"
  while IFS= read -r i; do
    if [[ -n "$i" ]]; then warn "$COMPONENT: health gate: $i"; bad=1; fi
  done <<< "$reasons"
  # As squid-watchdog.sh judges drift: a running container whose address the rules were not
  # built from. An empty address is a container mid-restart.
  fp="$(bash "$STACK_DIR/host/update-firewall.sh" --fingerprint 2>> "$AP_DIR/detail")" || fp=''
  applied="$(bash "$STACK_DIR/host/update-firewall.sh" --applied 2>> "$AP_DIR/detail")" || applied=''
  stale="$(grep -vE '=( |$)' <<< "$fp" | grep -vxF -f <(printf '%s\n' "$applied") || true)"
  if [[ -n "$stale" ]]; then
    warn "$COMPONENT: health gate: the firewall rules were not built from the current container addresses"
    bad=1
  fi
  # The DROPs update-firewall.sh ends the chain with, one per container subnet.
  rules="$(iptables -w 10 -S DOCKER-USER 2>> "$AP_DIR/detail")" || rules=''
  for subnet in "$(pf_env_value SUBNET_SERVICES)" "$(pf_env_value SUBNET_LAN)" \
                "$(pf_docker "$PF_QUERY_TIMEOUT" network inspect jelly-stack_monitoring \
                     --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>> "$AP_DIR/detail" || true)"; do
    if [[ ! "$subnet" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] ||
       ! grep -qxF -- "-A DOCKER-USER -s $subnet -j DROP" <<< "$rules"; then
      warn "$COMPONENT: health gate: no catch-all DROP for $(clean "$subnet")"
      bad=1
    fi
  done
  if ! pf_docker "$PF_QUERY_TIMEOUT" exec nginx nginx -t >> "$AP_DIR/detail" 2>&1; then
    warn "$COMPONENT: health gate: nginx -t fails"
    bad=1
  fi
  # awk reads the whole log, so nothing in the pipe dies of SIGPIPE. docker logs' status goes to a
  # file, not into the pipe: under pipefail a failed or timed-out call would hide an error line it
  # printed. A failed call without one only warns; a rollback over a slow Docker costs more. The
  # write's || true keeps a full disk from turning a found error into that warning.
  if [[ "$(spaced "${AP_RECREATE[@]}" "${AP_RESTART[@]}")" == *' grafana '* ]]; then
    rm -f "$AP_DIR/grafana-logs-rc"
    if { pf_docker "$PF_QUERY_TIMEOUT" logs --since "$AP_T0" grafana 2>&1
         echo "$?" > "$AP_DIR/grafana-logs-rc" || true; } |
         awk '/logger=provisioning/ && /level=(error|crit)/ { found = 1 } END { exit !found }'; then
      warn "$COMPONENT: health gate: Grafana's provisioning logged an error"
      bad=1
    elif [[ "$(cat "$AP_DIR/grafana-logs-rc" 2>/dev/null)" != 0 ]]; then
      warn "$COMPONENT: health gate: Grafana's log could not be read, so its provisioning was not checked"
    fi
  fi
  return "$bad"
}

# Copy aside the files the release turns host-only (PF_CARRY), and move aside the host's own copy
# of each file it tracks again (PF_UNCARRY), before git checks the release out.
ap_carry_out() {
  local x
  for x in "${PF_CARRY[@]}"; do
    [[ -f "$STACK_DIR/$x" ]] || continue
    mkdir -p "$AP_DIR/carry/$(dirname -- "$x")" && cp -p -- "$STACK_DIR/$x" "$AP_DIR/carry/$x" || return 1
  done
  for x in "${PF_UNCARRY[@]}"; do
    [[ -f "$STACK_DIR/$x" ]] || continue
    mkdir -p "$AP_DIR/uncarry/$(dirname -- "$x")" && cp -p -- "$STACK_DIR/$x" "$AP_DIR/uncarry/$x" || return 1
    ap_keep "$x" "$AP_NEW" "$AP_V" || return 1
  done
}

# Remove the host's file X so git can check out COMMIT's copy of it, which release VERSION tracks.
# A copy that differs from COMMIT's is kept in $STATE_DIR/kept/ first, with a [WARN] that names it.
ap_keep() {
  local x="$1" commit="$2" version="$3"
  [[ -e "$STACK_DIR/$x" ]] || return 0
  if ! cmp -s <(git_r -C "$STACK_DIR" show "$commit:$x" 2>/dev/null) "$STACK_DIR/$x"; then
    mkdir -p "$STATE_DIR/kept/$(dirname -- "$x")" && cp -p -- "$STACK_DIR/$x" "$STATE_DIR/kept/$x" || return 1
    warn "$COMPONENT: v$version tracks $(clean "$x") again; the host's own copy is kept in $STATE_DIR/kept/$(clean "$x")"
  fi
  rm -f -- "$STACK_DIR/$x"
}

# Put the carried files back after the checkout, with their owner and mode.
ap_carry_in() {
  local x
  for x in "${PF_CARRY[@]}"; do
    [[ -f "$AP_DIR/carry/$x" ]] || continue
    mkdir -p "$STACK_DIR/$(dirname -- "$x")" && cp -p -- "$AP_DIR/carry/$x" "$STACK_DIR/$x" || return 1
  done
}

# Check out the release. When git refuses and HEAD and the tracked files are as before, nothing
# changed: [ERROR], no rollback. Anything else is a checkout that stopped halfway, which rolls back.
ap_checkout() {
  local head changed
  ap_carry_out || return 1
  if git_r -C "$STACK_DIR" checkout --quiet --no-overwrite-ignore --detach "$AP_NEW" >> "$AP_DIR/detail" 2>&1; then
    ap_carry_in
    return
  fi
  head="$(git_r -C "$STACK_DIR" rev-parse HEAD 2>/dev/null)" || head=''
  changed="$(git_r --no-optional-locks -C "$STACK_DIR" status --porcelain --untracked-files=no 2>/dev/null)" || changed=unreadable
  if [[ "$head" == "$AP_OLD" && -z "$changed" && ${#PF_UNCARRY[@]} == 0 ]]; then
    error "$COMPONENT: git refused to check out v$AP_V; nothing changed (see $STATE_DIR/apply-detail)"
    rm -f "$TRANSACTION"
  fi
  return 1
}

# Install each cron and unit file of the checkout that differs from the installed one, by rename.
# The replaced copies are kept for a rollback. A changed unit is enabled after a daemon-reload; it
# is not restarted. A file the release removed stays: removing one makes a release a major.
ap_host_files() {
  local f name dst tmp
  local -a units=()
  mkdir -p "$AP_DIR/host-old"
  for f in "$STACK_DIR"/host/cron.d/* "$STACK_DIR"/host/*.service; do
    [[ -f "$f" ]] || continue
    name="${f##*/}"
    if [[ "$f" == */cron.d/* ]]; then dst="$CRON_DIR/$name"; else dst="$UNIT_DIR/$name"; fi
    if cmp -s "$f" "$dst"; then continue; fi
    if [[ -e "$dst" ]]; then
      cp -p -- "$dst" "$AP_DIR/host-old/$name" || return 1
      printf '%s\n' "$dst" >> "$AP_DIR/host-replaced"
    else
      printf '%s\n' "$dst" >> "$AP_DIR/host-added"
    fi
    tmp="${dst%/*}/.$name.new"
    { cp -- "$f" "$tmp" && chmod 0644 "$tmp" && mv -f -- "$tmp" "$dst"; } || return 1
    if [[ "$dst" == "$UNIT_DIR"/* ]]; then units+=("$name"); fi
  done
  (( ${#units[@]} )) || return 0
  systemctl daemon-reload >> "$AP_DIR/detail" 2>&1 || return 1
  for name in "${units[@]}"; do
    systemctl enable "$name" >> "$AP_DIR/detail" 2>&1 || return 1
    printf '%s\n' "$name" >> "$AP_DIR/host-enabled"
  done
}

# Put back the cron and unit files ap_host_files replaced, and remove those it added. A replaced
# unit the install enabled is enabled again as its old [Install] section says; one it never got
# to enable stays as it was. A unit that cannot be enabled again is a [WARN]: the stack is back.
ap_restore_host_files() {
  local dst name tmp reload=0 ok=0
  local -a units=()
  touch "$AP_DIR/host-replaced" "$AP_DIR/host-added" || return 1
  while IFS= read -r dst; do
    [[ -n "$dst" ]] || continue
    name="${dst##*/}"
    tmp="${dst%/*}/.$name.new"
    { cp -p -- "$AP_DIR/host-old/$name" "$tmp" && mv -f -- "$tmp" "$dst"; } || ok=1
    if [[ "$dst" == "$UNIT_DIR"/* ]]; then reload=1; units+=("$name"); fi
  done < "$AP_DIR/host-replaced"
  while IFS= read -r dst; do
    [[ -n "$dst" ]] || continue
    # An added unit was enabled; disabled first, so no link points at a removed file.
    if [[ "$dst" == "$UNIT_DIR"/* ]]; then
      systemctl disable "${dst##*/}" >> "$AP_DIR/detail" 2>&1 || ok=1
      reload=1
    fi
    rm -f -- "$dst" || ok=1
  done < "$AP_DIR/host-added"
  if (( reload )); then systemctl daemon-reload >> "$AP_DIR/detail" 2>&1 || ok=1; fi
  for name in "${units[@]}"; do
    grep -qxF -- "$name" "$AP_DIR/host-enabled" 2>/dev/null || continue
    if ! systemctl reenable "$name" >> "$AP_DIR/detail" 2>&1; then
      warn "$COMPONENT: could not enable $name again; check it with systemctl status $name"
    fi
  done
  return "$ok"
}

# Work out what the release changes in the stack, then recreate and restart it: the services whose
# config hash differs or that are new, with no pull and no build, then the services with a bind
# source at or under a changed path. A service the release drops is left running.
ap_containers() {
  local svc rc=0
  if ! ap_model "$AP_DIR/new"; then
    warn "$COMPONENT: Compose's model of v$AP_V cannot be read"
    return 1
  fi
  mapfile -t AP_RECREATE < <(awk -F '\t' 'FNR == NR { if ($1 == "S") old[$2] = $4; next }
                                         $1 == "S" && old[$2] != $4 { print $2 }' "$AP_DIR/old" "$AP_DIR/new")
  mapfile -t AP_ADDED < <(awk -F '\t' 'FNR == NR { if ($1 == "S") old[$2] = 1; next }
                                       $1 == "S" && !($2 in old) { print $3 }' "$AP_DIR/old" "$AP_DIR/new")
  while IFS= read -r svc; do
    warn "$COMPONENT: service $svc is not in v$AP_V; it is left running"
  done < <(awk -F '\t' 'FNR == NR { if ($1 == "S") new[$2] = 1; next }
                        $1 == "S" && !($2 in new) { print $2 }' "$AP_DIR/new" "$AP_DIR/old")
  mapfile -t AP_RESTART < <(awk -F '\t' -v stack="$STACK_DIR/" -v skip="$(spaced "${AP_RECREATE[@]}")" '
      FILENAME == ARGV[1] { changed[$0] = 1; next }
      $1 == "S" { container[$2] = $3; next }
      $1 == "B" && index($3, stack) == 1 && index(skip, " " $2 " ") == 0 {
        rel = substr($3, length(stack) + 1)
        for (p in changed) if (p == rel || index(p, rel "/") == 1) hit[container[$2]] = 1
      }
      END { for (c in hit) if (c != "squid") print c }' "$AP_DIR/changed" "$AP_DIR/new" | sort)
  # Kept for --recover, which has nothing else to tell what this install touched.
  printf '%s\n' "${AP_RECREATE[@]}" > "$AP_DIR/recreate"
  printf '%s\n' "${AP_RESTART[@]}" > "$AP_DIR/restart"
  printf '%s\n' "${AP_ADDED[@]}" > "$AP_DIR/added"
  if (( ${#AP_RECREATE[@]} )); then
    ap_compose up -d --no-deps --no-build --pull never "${AP_RECREATE[@]}" || rc=$?
    if (( rc != 0 )); then
      if ! pf_docker "$PF_QUERY_TIMEOUT" info > /dev/null 2>&1; then AP_TRANSIENT=1; ap_mark transient=1; fi
      svc="$(spaced "${AP_RECREATE[@]}")"
      warn "$COMPONENT: Compose could not recreate ${svc:1:${#svc}-2}"
      return 1
    fi
  fi
  for svc in "${AP_RESTART[@]}"; do
    if ! pf_docker "$AP_UP_TIMEOUT" restart "$svc" >> "$AP_DIR/detail" 2>&1; then
      warn "$COMPONENT: container $svc does not restart"
      return 1
    fi
  done
}

# When the install touched a container, Squid's config or the firewall script, or when FORCE is
# 1, as in a rollback: restart Squid last and wait for it, then run the checkout's firewall
# script, which closes first and restores the rules it found when it fails.
ap_firewall() {
  local i health
  AP_FW="${1:-0}"
  if (( ${#AP_RECREATE[@]} + ${#AP_RESTART[@]} )) ||
     grep -qxE 'squid/squid\.conf|host/update-firewall\.sh' "$AP_DIR/changed"; then
    AP_FW=1
  fi
  (( AP_FW )) || return 0
  tx_has fw=1 || ap_mark fw=1
  if [[ "$(spaced "${AP_RECREATE[@]}")" != *' squid '* ]] &&
     ! pf_docker "$AP_UP_TIMEOUT" restart squid >> "$AP_DIR/detail" 2>&1; then
    warn "$COMPONENT: Squid does not restart"
    return 1
  fi
  for (( i = 0; i < SQUID_TRIES; i++ )); do
    health="$(ap_states 2>/dev/null | awk '$1 == "squid" { print $2 "-" $3 }')"
    [[ "$health" == true-healthy || "$health" == true-none ]] && break
    sleep 5
  done
  if (( i >= SQUID_TRIES )); then
    warn "$COMPONENT: Squid is not healthy $(( SQUID_TRIES * 5 )) seconds after its restart"
    return 1
  fi
  if ! ap_long "$AP_FIREWALL_TIMEOUT" bash "$STACK_DIR/host/update-firewall.sh"; then
    warn "$COMPONENT: the firewall script failed; it restored the rules it found"
    return 1
  fi
}

# Run step STEP of an install; a failure ends the run, and ap_exit rolls back.
ap_run() {
  local step="$1"
  shift
  STEP="$step"
  ap_mark "step=$step"
  if ! "$@"; then
    AP_FAILED="$step"
    exit 1
  fi
}

# After the gate: install the checkout's updater by rename, then the state and history, then
# remove the transaction. A major installed by hand becomes the floor --rollback stops at.
ap_finish() {
  local tmp="${INSTALLED_COPY%/*}/.update-release.sh.new" floor now prev_v prev_c
  STEP='FINISH'
  if ! tx_has updater=installed; then
    { cp -- "$STACK_DIR/host/update-release.sh" "$tmp" && chmod 0755 "$tmp" && mv -f -- "$tmp" "$INSTALLED_COPY"; } || return 1
    ap_mark updater=installed
  fi
  # recorded=1 says the state and the history are written, so a finish that runs again after a
  # power cut does not add their lines twice.
  if ! tx_has recorded=1; then
    now="$(date +'%Y-%m-%d %H:%M:%S')"
    floor="$(state_get floor)"
    if [[ "${AP_V%%.*}" != "${AP_WAS%%.*}" ]] && newer "$AP_V" "$AP_WAS"; then floor="$AP_V"; fi
    prev_v="$AP_WAS"; prev_c="$AP_OLD"
    if (( AP_ROLLBACK )); then prev_v=''; prev_c=''; fi
    printf 'version=%s\ncommit=%s\nseal=%s\nprevious_version=%s\nprevious_commit=%s\nfloor=%s\nrecorded=%s\n' \
      "$AP_V" "$AP_NEW" "$AP_SEAL" "$prev_v" "$prev_c" "$floor" "$now" > "$STATE_DIR/.$COMPONENT.state.new" || return 1
    mv -f "$STATE_DIR/.$COMPONENT.state.new" "$STATE_DIR/$COMPONENT.state" || return 1
    if (( AP_ROLLBACK )); then
      printf '%s %s rolled back to v%s by hand (was v%s)\n' "$now" "$COMPONENT" "$AP_V" "$AP_WAS" >> "$STATE_DIR/history"
      printf '%s v%s %s ROLLBACK\n' "$COMPONENT" "$AP_WAS" "${now%% *}" >> "$STATE_DIR/failed"
    else
      printf '%s %s installed v%s (was v%s, commit %s)\n' "$now" "$COMPONENT" "$AP_V" "$AP_WAS" "${AP_NEW:0:12}" >> "$STATE_DIR/history"
    fi
    ap_mark recorded=1
  fi
  rm -f "$TRANSACTION"
  if (( AP_ROLLBACK )); then
    success "$COMPONENT: rolled back to v$AP_V (was v$AP_WAS)"
  else
    success "$COMPONENT: v$AP_V installed (was v$AP_WAS)"
  fi
}

# Undo an install that did not pass its gate, in the same order, then run the same gate. A
# failure while Docker did not answer at the recreate leaves the release off the failed list.
ap_rollback() {
  local step="${AP_FAILED:-$STEP}" x ok=0 head now added
  # STEP names the first part of the rollback that failed, for the "manual repair" line.
  STEP='ROLLBACK CHECKOUT'
  ap_mark rollback=started
  head="$(git_r -C "$STACK_DIR" rev-parse HEAD 2>/dev/null)" || head=''
  for x in "${PF_CARRY[@]}"; do ap_keep "$x" "$AP_OLD" "$AP_WAS" || ok=1; done
  if ! git_r -C "$STACK_DIR" checkout --quiet --force --detach "$AP_OLD" >> "$AP_DIR/detail" 2>&1; then
    ok=1
  fi
  # A checkout that stopped before it moved HEAD leaves the release's new files untracked.
  if [[ "$head" != "$AP_NEW" ]]; then
    while IFS= read -r -d '' added; do
      rm -f -- "${STACK_DIR:?}/$added"
    done < <(git_r -C "$STACK_DIR" diff --no-ext-diff --name-only --no-renames --diff-filter=A -z "$AP_OLD" "$AP_NEW" 2>/dev/null)
  fi
  for x in "${PF_UNCARRY[@]}"; do
    if [[ -f "$AP_DIR/uncarry/$x" ]]; then cp -p -- "$AP_DIR/uncarry/$x" "$STACK_DIR/$x" || ok=1; fi
  done
  if (( ok == 0 )); then STEP='ROLLBACK HOSTFILES'; fi
  ap_restore_host_files || ok=1
  if (( ok == 0 )); then
    STEP='ROLLBACK CONTAINERS'
    if ! ap_model "$AP_DIR/old"; then ok=1; fi
  fi
  if (( ok == 0 )); then
    local -a back=() gone=()
    mapfile -t back < <(awk -F '\t' -v want="$(spaced "${AP_RECREATE[@]}")" '$1 == "S" && index(want, " " $2 " ") { print $2 }' "$AP_DIR/old")
    for x in "${AP_ADDED[@]}"; do gone+=("$x"); done
    if (( ${#back[@]} )) && ! ap_compose up -d --no-deps --no-build --pull never "${back[@]}"; then ok=1; fi
    if (( ${#gone[@]} )) && ! pf_docker "$AP_UP_TIMEOUT" rm -f "${gone[@]}" >> "$AP_DIR/detail" 2>&1; then ok=1; fi
    for x in "${AP_RESTART[@]}"; do
      pf_docker "$AP_UP_TIMEOUT" restart "$x" >> "$AP_DIR/detail" 2>&1 || ok=1
    done
  fi
  if (( ok == 0 )); then
    STEP='ROLLBACK FIREWALL'
    AP_ADDED=()
    if (( AP_FW )) || [[ "$step" == FIREWALL ]]; then ap_firewall 1 || ok=1; fi
  fi
  if (( ok == 0 )); then
    STEP='GATE'
    gate || ok=1
  fi
  now="$(date +'%Y-%m-%d %H:%M:%S')"
  if (( ok )); then
    ap_mark rollback=failed
    error "$COMPONENT: rollback to v$AP_WAS failed during $STEP; the stack needs manual repair (docs/repair.md)"
    return 1
  fi
  rm -f "$TRANSACTION"
  # A --rollback that failed: the older release goes on no list, since the nightly run never
  # installs it again anyway, and the current one stays.
  if (( AP_ROLLBACK )); then
    printf '%s %s could not go back to v%s (failed during %s); v%s stays\n' "$now" "$COMPONENT" "$AP_V" "$step" "$AP_WAS" >> "$STATE_DIR/history"
    error "$COMPONENT: going back to v$AP_V failed during $step; v$AP_WAS stays installed"
    return 0
  fi
  printf '%s %s rolled back v%s to v%s (failed during %s)\n' "$now" "$COMPONENT" "$AP_V" "$AP_WAS" "$step" >> "$STATE_DIR/history"
  if (( ! AP_TRANSIENT )); then
    printf '%s v%s %s %s\n' "$COMPONENT" "$AP_V" "${now%% *}" "$step" >> "$STATE_DIR/failed"
  fi
  error "$COMPONENT: v$AP_V failed during $step; rolled back to v$AP_WAS"
}

# The EXIT trap of an install. Before the gate passed it rolls back; after, it finishes. Then it
# keeps the last 64 KiB of the detail file for root and removes the scratch folder.
ap_exit() {
  local rc=$?
  trap - EXIT ERR
  trap '' TERM HUP INT
  # The rollback checks every step itself and goes on after a failure, so neither errexit nor the
  # ERR trap, which subshells inherit under -E, may cut it short.
  set +eE
  if [[ -n "$AP_CHILD" ]]; then
    kill "$AP_CHILD" 2>/dev/null
    wait "$AP_CHILD" 2>/dev/null
    AP_CHILD=''
  fi
  if [[ -f "$TRANSACTION" ]]; then
    if tx_has gate=passed; then
      if ap_finish; then rc=0; else
        error "$COMPONENT: v$AP_V passed its gate, but its state could not be written; nothing runs until that is repaired"
        rc=1
      fi
    else
      ap_rollback
      rc=1
    fi
  fi
  if [[ "$MODE" == check ]]; then save_notices keep || true; fi
  ap_cleanup
  exit "$rc"
}

# Keep the last 64 KiB of the detail file for root, then remove the scratch folder, unless an
# install's transaction stays: its folder holds the replaced host files and the carried host-only
# files a repair needs.
ap_cleanup() {
  if [[ -n "$AP_DIR" && -d "$AP_DIR" ]]; then
    ( umask 077; tail -c 65536 "$AP_DIR/detail" > "$STATE_DIR/.apply-detail.new" ) 2>/dev/null &&
      mv -f "$STATE_DIR/.apply-detail.new" "$STATE_DIR/apply-detail" 2>/dev/null || true
    if [[ "$AP_DIR" != */.apply.* || ! -e "$TRANSACTION" ]]; then rm -rf -- "$AP_DIR"; fi
  fi
  AP_DIR=''
}

# True when the clock is inside the install window; otherwise a [WARN] that release V waits.
in_window() {
  local now
  now="$(date +%H%M)"
  if (( 10#$now < 10#$APPLY_START || 10#$now >= 10#$APPLY_DEADLINE )); then
    warn "$COMPONENT: it is ${now:0:2}:${now:2:2}, outside the install window ${APPLY_START:0:2}:${APPLY_START:2:2}-${APPLY_DEADLINE:0:2}:${APPLY_DEADLINE:2:2}, so v$1 is not installed now"
    return 1
  fi
}

# Install verified release V at COMMIT over WAS at WAS_COMMIT, after a passed preflight. NIGHTLY
# is 1 for the nightly run, which installs nothing past the deadline. Sets AP_RESULT to installed
# or waits; returns 1 when it refuses before anything changed. A failure after that ends the run
# in ap_exit.
apply_release() {
  local v="$1" commit="$2" was="$3" was_commit="$4" nightly="$5" head changed image
  STEP='APPLY'
  AP_RESULT=waits
  if (( nightly )) && ! in_window "$v"; then return 0; fi
  exec 8> "$DOCKER_LOCK"
  if ! flock -w 600 8; then
    warn "$COMPONENT: the update lock stayed held for 10 minutes; v$v is not installed tonight"
    return 0
  fi
  exec 7> "$BACKUP_LOCK"
  if ! flock -n 7; then
    warn "$COMPONENT: image-backup is running; v$v is not installed tonight"
    return 0
  fi
  # Again: the wait for the lock can take up to 10 minutes.
  if (( nightly )) && ! in_window "$v"; then return 0; fi
  # Again, too: the preflight pulled without the lock, and the container update, which may have
  # held it since, removes images nothing uses.
  for image in "${PF_IMAGES[@]}"; do
    if ! pf_has_image "$image"; then
      warn "$COMPONENT: image $(clean "$image") is gone, or Docker does not answer; v$v is not installed"
      return 0
    fi
  done
  head="$(git_r -C "$STACK_DIR" rev-parse HEAD 2>/dev/null)" || head=''
  changed="$(git_r --no-optional-locks -C "$STACK_DIR" status --porcelain --untracked-files=no 2>/dev/null)" || changed=unreadable
  if [[ "$head" != "$was_commit" ]]; then
    error "$COMPONENT: refusing v$v: HEAD of $STACK_DIR moved while the run waited for the lock"
    return 1
  fi
  if [[ -n "$changed" ]]; then
    error "$COMPONENT: refusing v$v: tracked files changed on the host while the run waited for the lock: $(clean "$(cut -c4- <<< "$changed" | tr '\n' ' ')")"
    return 1
  fi
  rm -rf -- "$STATE_DIR"/.apply.*
  AP_DIR="$(mktemp -d "$STATE_DIR/.apply.XXXXXXXX")"
  ( umask 077; : > "$AP_DIR/detail" )
  AP_V="$v"; AP_WAS="$was"; AP_OLD="$was_commit"; AP_NEW="$commit"; AP_FAILED=''; AP_TRANSIENT=0; AP_FW=0
  AP_SEAL="${SEALS[$v]:-}"
  AP_RECREATE=(); AP_RESTART=(); AP_ADDED=()
  AP_T0="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\n' "${PF_CARRY[@]}" > "$AP_DIR/carry-list"
  printf '%s\n' "${PF_UNCARRY[@]}" > "$AP_DIR/uncarry-list"
  ap_write_hasher
  if ! ap_model "$AP_DIR/old"; then
    error "$COMPONENT: Compose's model of the installed v$was cannot be read; v$v is not installed"
    ap_cleanup
    return 1
  fi
  if ! ap_states > "$AP_DIR/baseline"; then
    warn "$COMPONENT: Docker does not answer; v$v is not installed tonight"
    ap_cleanup
    return 0
  fi
  if ! git_r -C "$STACK_DIR" diff --no-ext-diff --name-only --no-renames -z "$was_commit" "$commit" \
       2>> "$AP_DIR/detail" | tr '\0' '\n' > "$AP_DIR/changed"; then
    error "$COMPONENT: the files v$v changes cannot be listed; it is not installed"
    ap_cleanup
    return 1
  fi
  # dir names the folder a repair needs: the replaced host files and the carried host-only files.
  # With seal and mode, --recover can finish or undo the install without the network.
  printf 'version=%s\nwas=%s\nold=%s\nnew=%s\nseal=%s\nmode=%s\nstarted=%s\ndir=%s\n' "$v" "$was" \
    "$was_commit" "$commit" "$AP_SEAL" "$( (( AP_ROLLBACK )) && echo rollback || echo install)" \
    "$(date +'%Y-%m-%d %H:%M:%S')" "$AP_DIR" > "$TRANSACTION"
  trap ap_exit EXIT
  trap 'exit 143' TERM
  trap '' HUP INT
  tx_sync
  ap_run CHECKOUT ap_checkout
  ap_run HOSTFILES ap_host_files
  ap_run CONTAINERS ap_containers
  ap_run FIREWALL ap_firewall
  if grep -qxF 'scripts/fetch-community-dashboards.sh' "$AP_DIR/changed" &&
     ! ap_long 600 bash "$STACK_DIR/scripts/fetch-community-dashboards.sh"; then
    warn "$COMPONENT: the dashboard fetch failed; Grafana keeps the dashboards it has"
  fi
  ap_run GATE gate
  ap_mark gate=passed
  if ! ap_finish; then exit 1; fi
  trap - EXIT TERM HUP INT
  ap_cleanup
  AP_RESULT=installed
}

# --health: the gate on the stack as it runs, every container held to running and, with a health
# check, healthy. Changes nothing.
health_cmd() {
  STEP='HEALTH'
  # Its own folder: an install's folder may hold what a repair needs.
  rm -rf -- "$STATE_DIR"/.health.*
  AP_DIR="$(mktemp -d "$STATE_DIR/.health.XXXXXXXX")"
  ( umask 077; : > "$AP_DIR/detail" )
  AP_RECREATE=(); AP_RESTART=(); AP_ADDED=()
  if ! ap_states > "$AP_DIR/now"; then
    error "$COMPONENT: the health gate failed: Docker does not answer"
    ap_cleanup
    exit 1
  fi
  awk '{ print $1, "true", ($3 == "none" ? "none" : "healthy"), $4 }' "$AP_DIR/now" > "$AP_DIR/baseline"
  if gate; then
    ap_cleanup
    success "$COMPONENT: the health gate passed"
  else
    ap_cleanup
    error "$COMPONENT: the health gate failed (see the [WARN] lines)"
    exit 1
  fi
}

# =======================================================
#                     IMAGE-BACKUP
# =======================================================

# image-backup, the nightly disk image tool, is a second component, switched off until the file
# below names its repository. Its releases are signed tags vX.Y.Z, or have a seal tag. The install
# is a checkout of $IB_DIR while no backup runs, then checks of the script cron runs from there.
IB_SWITCH="$ETC_DIR/image-backup.remote"

# Point every per-component setting at image-backup.
use_image_backup() {
  COMPONENT="image-backup"
  STACK_DIR="$IB_DIR"
  REMOTE_FILE="$IB_SWITCH"
  DEPLOY_KEY="$ETC_DIR/image-backup.deploy_key"
  SEAL_OPTIONAL=1
}

# KEY's value in image-backup's state file, or nothing.
ib_state() {
  sed -n "s/^$1=//p" "$STATE_DIR/image-backup.state" 2>/dev/null | tail -n 1 || true
}

# ", image-backup vX.Y.Z" for the completion line, once the component is on and recorded.
ib_completion() {
  local v
  [[ -e "$IB_SWITCH" ]] || return 0
  v="$(ib_state version)" || v=''
  if [[ -n "$v" ]]; then printf ', image-backup v%s' "$v"; fi
}

# The image-backup part of a nightly run, when it is switched on. It runs in a subshell with that
# component's settings, so its errors and stops never reach the stack's part, which runs after it.
# The notices it raised come back through a file.
ib_nightly_part() {
  local first key file="$STATE_DIR/.notices.image-backup"
  [[ -e "$IB_SWITCH" ]] || return 0
  rm -f -- "$file"
  (
    use_image_backup
    RELEASES=(); SEALS=(); REFS=(); RAISED=()
    ib_nightly || true
    {
      for key in "${!RAISED[@]}"; do printf '%s\t%s\n' "${RAISED[$key]}" "$key"; done
      # A settled notice comes back marked "-".
      for key in "${!SETTLED[@]}"; do printf '%s\t%s\n' - "$key"; done
    } > "$file"
  ) || true
  if [[ -f "$file" ]]; then
    while IFS=$'\t' read -r first key; do
      if [[ -z "$key" ]]; then continue; fi
      if [[ "$first" == - ]]; then SETTLED[$key]=1; else RAISED[$key]="$first"; fi
    done < "$file"
    rm -f -- "$file"
  fi
}

# image-backup's nightly check, with its settings in place: the newest signed release in the
# installed major, under the same skip, failed and hold rules as the stack, then the install. It
# runs inside a condition, so every step checks itself.
ib_nightly() {
  local installed commit major v line chosen='' pending=''
  STEP='IMAGE-BACKUP'
  read_remote || return 1
  check_checkout "$STACK_DIR" || return 1
  installed="$(state_get version)"
  commit="$(state_get commit)"
  if [[ ! "$installed" =~ ^$SEMVER$ || ! "$commit" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    error "$COMPONENT: switched on, but no version is recorded; record the one in $IB_DIR with --record vX.Y.Z --component image-backup"
    return 1
  fi
  list_remote || return 1
  check_seen || return 1
  check_installed_tags "$installed" "$commit" || return 1
  # The hold file, or a skip line that names no release, holds image-backup too; the stack's part
  # logs why.
  [[ ! -e "$ETC_DIR/hold" ]] || return 0
  while IFS= read -r line; do
    skip_line_ok "$line" || return 0
  done < <(policy_lines "$ETC_DIR/skip")
  major="${installed%%.*}"
  for v in $(printf '%s\n' "${!RELEASES[@]}" | sort -t. -k1,1n -k2,2n -k3,3n); do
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
    if [[ "${v%%.*}" == "$major" ]]; then chosen="$v"; else pending="$v"; fi
  done
  if [[ -n "$pending" ]] && check_release "$pending"; then
    notice "major $COMPONENT v$pending" "$PENDING_NIGHTS" \
      "$COMPONENT: v$pending is a major release and needs manual steps; staying on v$installed"
  fi
  [[ -n "$chosen" ]] || return 0
  check_release "$chosen" || return 1
  ib_install "$chosen" "$VERIFIED_COMMIT" "$installed" "$commit"
}

# Check out release V at COMMIT in $IB_DIR while image-backup's lock is free, then check the
# script: bash -n, -h, and --version, which must print V. On a failure, back to WAS at WAS_COMMIT,
# the failed list and an [ERROR].
ib_install() {
  local v="$1" commit="$2" was="$3" was_commit="$4" step='' now head changed
  exec 7> "$BACKUP_LOCK"
  if ! flock -n 7; then
    warn "$COMPONENT: image-backup is running; v$v waits until the next night"
    return 0
  fi
  STEP='IB-INSTALL'
  # The checkout must be the recorded release, untouched: a failure would go back with --force,
  # which would throw away an edit by hand.
  head="$(git_r -C "$IB_DIR" rev-parse HEAD 2>/dev/null)" || head=''
  changed="$(git_r --no-optional-locks -C "$IB_DIR" status --porcelain --untracked-files=no 2>/dev/null)" || changed=unreadable
  if [[ "$head" != "$was_commit" ]]; then
    refuse "$v" "HEAD of $IB_DIR is ${head:0:12}, not the recorded ${was_commit:0:12}"
    exec 7>&-
    return 1
  fi
  if [[ -n "$changed" ]]; then
    refuse "$v" "tracked files changed in $IB_DIR: $(clean "$(cut -c4- <<< "$changed" | tr '\n' ' ')")"
    exec 7>&-
    return 1
  fi
  # cron runs the script directly, so it must be stored executable.
  if ! run_logged CHECKOUT git_r -C "$IB_DIR" checkout --quiet --no-overwrite-ignore --detach "$commit"; then
    step=CHECKOUT
  elif [[ "$(git_r -C "$IB_DIR" ls-tree HEAD -- image-backup 2>/dev/null | awk '{ print $1 }')" != 100755 ]]; then
    step=MODE
  elif ! bash -n "$IB_DIR/image-backup" > /dev/null 2>&1; then
    step=SYNTAX
  elif ! timeout 60 bash "$IB_DIR/image-backup" -h > /dev/null 2>&1; then
    step=HELP
  elif [[ "$(timeout 60 bash "$IB_DIR/image-backup" --version 2>/dev/null)" != "image-backup $v" ]]; then
    step=VERSION
  fi
  now="$(date +'%Y-%m-%d %H:%M:%S')"
  if [[ -z "$step" ]] &&
     ! { printf 'version=%s\ncommit=%s\nseal=%s\nrecorded=%s\n' "$v" "$commit" "${SEALS[$v]:-}" "$now" \
           > "$STATE_DIR/.image-backup.state.new" &&
         mv -f "$STATE_DIR/.image-backup.state.new" "$STATE_DIR/image-backup.state"; } 2>/dev/null; then
    step=STATE
  fi
  if [[ -n "$step" ]]; then
    if git_r -C "$IB_DIR" checkout --quiet --force --detach "$was_commit" > /dev/null 2>&1; then
      error "$COMPONENT: v$v failed during $step; back on v$was"
    else
      error "$COMPONENT: v$v failed during $step, and going back to v$was failed too; check $IB_DIR by hand"
    fi
    printf '%s v%s %s %s\n' "$COMPONENT" "$v" "${now%% *}" "$step" >> "$STATE_DIR/failed"
    printf '%s %s failed v%s during %s, back on v%s\n' "$now" "$COMPONENT" "$v" "$step" "$was" >> "$STATE_DIR/history"
    exec 7>&-
    return 1
  fi
  printf '%s %s installed v%s (was v%s, commit %s)\n' "$now" "$COMPONENT" "$v" "$was" "${commit:0:12}" >> "$STATE_DIR/history"
  success "$COMPONENT: v$v installed (was v$was)"
  exec 7>&-
}

# =======================================================
#                        MODES
# =======================================================

# Print TEXT as one line of printable ASCII, a tab as a space, so a damaged file cannot drive the
# terminal.
plain() {
  local s="${1//$'\t'/ }"
  printf '%s\n' "${s//[^ -~]/?}"
}

# Print each line of FILE, if there is one, after PREFIX as plain text.
plain_lines() {
  local prefix="$1" line
  [[ -f "$2" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    plain "$prefix$line"
  done < "$2"
}

# --status: print, change nothing, take no lock and write no log. Without root it may not read
# the state or settings folder, or a file in them, and says so instead of leaving lines out.
status() {
  local version line path step
  for path in "$STATE_DIR" "$ETC_DIR"; do
    if [[ -d "$path" && ! ( -r "$path" && -x "$path" ) ]]; then
      echo "update-release.sh --status: cannot read $path; run it with sudo" >&2
      return 1
    fi
  done
  for path in "$STATE_DIR/$COMPONENT.state" "$ETC_DIR/skip" "$STATE_DIR/failed" "$STATE_DIR/notices" \
              "$STATE_DIR/preflight-result" "$TRANSACTION" "$STATE_DIR/image-backup.state"; do
    if [[ -e "$path" && ! -r "$path" ]]; then
      echo "update-release.sh --status: cannot read $path; run it with sudo" >&2
      return 1
    fi
  done
  version="$(state_get version)"
  if [[ -n "$version" ]]; then
    plain "$COMPONENT: v$version installed (commit $(state_get commit | cut -c1-12), recorded $(state_get recorded))"
  else
    echo "$COMPONENT: no version recorded"
  fi
  if [[ ! -e "$IB_SWITCH" ]]; then
    echo "image-backup: switched off ($IB_SWITCH does not exist)"
  elif [[ -n "$(ib_state version)" ]]; then
    plain "image-backup: v$(ib_state version) installed (commit $(ib_state commit | cut -c1-12), recorded $(ib_state recorded))"
  else
    echo "image-backup: switched on, but no version is recorded"
  fi
  if [[ -e "$ETC_DIR/hold" ]]; then echo "hold: $ETC_DIR/hold is present; nothing is installed"; fi
  while IFS= read -r line; do
    if skip_line_ok "$line"; then
      echo "skip: $line"
    else
      plain "skip line that names no release, so nothing is installed: $line"
    fi
  done < <(policy_lines "$ETC_DIR/skip")
  if [[ -e "$TRANSACTION" ]]; then
    if tx_has rollback=failed; then
      plain "install: the rollback of v$(tx_get version) to v$(tx_get was) failed; the stack needs manual repair"
    else
      step="$(tx_get step)"
      plain "install: v$(tx_get version) over v$(tx_get was) did not finish (${step:+step }${step:-before its checkout}); run update-release.sh --recover"
    fi
  fi
  plain_lines 'failed: ' "$STATE_DIR/failed"
  plain_lines 'notice since ' "$STATE_DIR/notices"
  plain_lines 'preflight: ' "$STATE_DIR/preflight-result"
  return 0
}

# Stop unless the installed updater is the copy of host/update-release.sh at the installed commit.
check_installed_copy() {
  local commit="$1" version="$2"
  if ! installed_copy_matches "$commit"; then
    error "$COMPONENT: the installed updater $INSTALLED_COPY differs from v$version's host/update-release.sh; reinstall it from a verified release (docs/repair.md)"
    return 1
  fi
}

# --record vX.Y.Z: record a release by hand, as docs/repair.md says. Checks the seal as the
# nightly run does, then requires the checkout at that commit with no tracked file changed, and
# records it. Like nightly, it stops with exit 1 after the [ERROR] or [WARN] that says why. The
# history line goes first, so a run that stops while writing leaves nothing recorded.
record() {
  local v="${1#v}" head changed
  STEP='RECORD'
  if [[ -n "$(state_get version)" ]]; then
    error "$COMPONENT: v$(state_get version) is already recorded; --record is for a host with none recorded"
    exit 1
  fi
  list_remote || exit 1
  check_seen || exit 1
  if [[ -z "${RELEASES[$v]:-}" ]] || { [[ -z "${SEALS[$v]:-}" ]] && (( ! SEAL_OPTIONAL )); }; then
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
  # The updater copy is the stack's; image-backup has none.
  if [[ "$COMPONENT" == jelly-stack ]]; then check_installed_copy "$VERIFIED_COMMIT" "$v" || exit 1; fi
  printf '%s %s recorded v%s (commit %s)\n' "$(date +'%Y-%m-%d %H:%M:%S')" "$COMPONENT" "$v" \
    "${VERIFIED_COMMIT:0:12}" >> "$STATE_DIR/history"
  printf 'version=%s\ncommit=%s\nseal=%s\nrecorded=%s\n' "$v" "$VERIFIED_COMMIT" "${SEALS[$v]:-}" \
    "$(date +'%Y-%m-%d %H:%M:%S')" > "$STATE_DIR/.$COMPONENT.state.new"
  mv -f "$STATE_DIR/.$COMPONENT.state.new" "$STATE_DIR/$COMPONENT.state"
  success "$COMPONENT: recorded v$v as installed (commit ${VERIFIED_COMMIT:0:12})"
}

# --preflight vX.Y.Z: check the seal, then test the release against this host. With nothing
# recorded it tests only the release and the host. Exits 75 when it waits.
preflight_cmd() {
  local v="${1#v}" installed commit
  STEP='PREFLIGHT'
  installed="$(state_get version)"
  commit="$(state_get commit)"
  if [[ -n "$installed" && ! "$commit" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    error "$COMPONENT: $STATE_DIR/$COMPONENT.state records v$installed without a commit; stopping"
    exit 1
  fi
  list_remote || exit 1
  check_seen || exit 1
  if [[ -z "${RELEASES[$v]:-}" || -z "${SEALS[$v]:-}" ]]; then
    error "$COMPONENT: the repository has no sealed release v$v"
    exit 1
  fi
  check_release "$v" || exit 1
  preflight "$v" "$VERIFIED_COMMIT" "$installed" "$commit"
  case "$PF_RESULT" in
    passed) ;;
    waits) exit 75 ;;
    *) exit 1 ;;
  esac
}

# Check sealed release V for a run by hand, then test it against this host. Returns with the
# preflight passed; exits on anything else, 75 when it waits.
manual_checks() {
  local v="$1" installed="$2" commit="$3"
  check_installed_copy "$commit" "$installed" || exit 1
  list_remote || exit 1
  check_seen || exit 1
  check_installed_tags "$installed" "$commit" || exit 1
  if [[ -z "${RELEASES[$v]:-}" || -z "${SEALS[$v]:-}" ]]; then
    error "$COMPONENT: the repository has no sealed release v$v"
    exit 1
  fi
  check_release "$v" || exit 1
  preflight "$v" "$VERIFIED_COMMIT" "$installed" "$commit"
  case "$PF_RESULT" in
    passed) ;;
    waits) exit 75 ;;
    *) exit 1 ;;
  esac
}

# The installed version and commit, or a stop when none is recorded.
INSTALLED_V=''; INSTALLED_C=''
read_installed() {
  INSTALLED_V="$(state_get version)"
  INSTALLED_C="$(state_get commit)"
  if [[ ! "$INSTALLED_V" =~ ^$SEMVER$ || ! "$INSTALLED_C" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    error "$COMPONENT: no version recorded; docs/repair.md says how to record one with --record vX.Y.Z"
    exit 1
  fi
}

# --apply vX.Y.Z: install a sealed release newer than the installed one, a major too, also under
# the hold file. main has started it as a transient unit. Exits 75 when it waits.
apply_cmd() {
  local v="${1#v}"
  STEP='APPLY'
  read_installed
  if ! newer "$v" "$INSTALLED_V"; then
    error "$COMPONENT: v$v is not newer than the installed v$INSTALLED_V; --rollback goes back"
    exit 1
  fi
  manual_checks "$v" "$INSTALLED_V" "$INSTALLED_C"
  apply_release "$v" "$VERIFIED_COMMIT" "$INSTALLED_V" "$INSTALLED_C" 0 || exit 1
  if [[ "$AP_RESULT" == waits ]]; then exit 75; fi
}

# --rollback: install the previous release again, never below the floor a major set, and put the
# current one on the failed list. It runs as an install, with its preflight and its gate.
rollback_cmd() {
  local prev floor
  STEP='ROLLBACK'
  read_installed
  prev="$(state_get previous_version)"
  floor="$(state_get floor)"
  if [[ ! "$prev" =~ ^$SEMVER$ ]]; then
    error "$COMPONENT: no previous release is recorded to go back to"
    exit 1
  fi
  if [[ "$floor" =~ ^$SEMVER$ ]] && newer "$floor" "$prev"; then
    error "$COMPONENT: v$prev is below the floor v$floor, a major installed by hand; --rollback stops there"
    exit 1
  fi
  manual_checks "$prev" "$INSTALLED_V" "$INSTALLED_C"
  AP_ROLLBACK=1
  apply_release "$prev" "$VERIFIED_COMMIT" "$INSTALLED_V" "$INSTALLED_C" 0 || exit 1
  if [[ "$AP_RESULT" == waits ]]; then exit 75; fi
}

# When an install did not finish: the nightly run and --recover finish or undo it and end there;
# any other mode stops. After a failed rollback every mode stops until a repair by hand.
check_transaction() {
  [[ -e "$TRANSACTION" ]] || return 0
  # The transaction is always the stack's, whichever component this run works on.
  if tx_has rollback=failed; then
    error "jelly-stack: the rollback of v$(clean "$(tx_get version)") to v$(clean "$(tx_get was)") failed; the stack needs manual repair (docs/repair.md)"
    exit 1
  fi
  if [[ "$MODE" == check || "$MODE" == recover ]]; then
    recover_install
  fi
  error "jelly-stack: an install of v$(clean "$(tx_get version)") did not finish; run update-release.sh --recover first"
  exit 1
}

# Finish or undo the install the transaction describes, after a power cut, a kill or a crash
# stopped it; then exit. One whose gate passed is finished; any other is rolled back from the
# copies and lists its folder kept, and goes on the failed list, so a release that stops the host
# is not tried again by itself. Needs no network. Exits 0 finished, 1 rolled back or failed, 75
# when the update lock stays held.
recover_install() {
  local x step
  STEP='RECOVER'
  AP_V="$(tx_get version)"; AP_WAS="$(tx_get was)"; AP_OLD="$(tx_get old)"; AP_NEW="$(tx_get new)"
  AP_SEAL="$(tx_get seal)"; AP_DIR="$(tx_get dir)"
  if [[ ! "$AP_V" =~ ^$SEMVER$ || ! "$AP_WAS" =~ ^$SEMVER$ || ! "$AP_OLD" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ||
        ! "$AP_NEW" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ || "$AP_DIR" != "$STATE_DIR"/.apply.* || ! -d "$AP_DIR" ]]; then
    AP_DIR=''
    error "$COMPONENT: $TRANSACTION does not describe an install this updater can finish or undo; the stack needs manual repair (docs/repair.md)"
    exit 1
  fi
  exec 8> "$DOCKER_LOCK"
  if ! flock -w 600 8; then
    warn "$COMPONENT: the update lock stayed held for 10 minutes; the unfinished install of v$AP_V waits"
    exit 75
  fi
  # As an install: no undo while the image is taken, which would copy a half-undone stack.
  exec 7> "$BACKUP_LOCK"
  if ! flock -n 7; then
    warn "$COMPONENT: image-backup is running; the unfinished install of v$AP_V waits"
    exit 75
  fi
  # The killed run's git may have left its lock. Removed only when no git runs, so a live one
  # never loses it.
  if [[ -e "$STACK_DIR/.git/index.lock" ]]; then
    if pgrep -x git > /dev/null 2>&1; then
      error "$COMPONENT: a git process holds $STACK_DIR/.git/index.lock; the unfinished install of v$AP_V waits"
      exit 1
    fi
    rm -f -- "$STACK_DIR/.git/index.lock"
    warn "$COMPONENT: removed a stale .git/index.lock in $STACK_DIR"
  fi
  # As ap_exit: every step from here checks itself, and nothing may cut the repair short. Before
  # the lists are read: an empty one makes grep fail, and a subshell would print the ERR trap's
  # line into the list.
  trap - ERR
  trap '' TERM HUP INT
  set +eE
  # Read the lists back, leaving out the empty line an empty list was written as.
  mapfile -t AP_RECREATE < <(grep -v '^$' "$AP_DIR/recreate" 2>/dev/null)
  mapfile -t AP_RESTART < <(grep -v '^$' "$AP_DIR/restart" 2>/dev/null)
  mapfile -t AP_ADDED < <(grep -v '^$' "$AP_DIR/added" 2>/dev/null)
  mapfile -t PF_CARRY < <(grep -v '^$' "$AP_DIR/carry-list" 2>/dev/null)
  mapfile -t PF_UNCARRY < <(grep -v '^$' "$AP_DIR/uncarry-list" 2>/dev/null)
  AP_FW=0; AP_ROLLBACK=0; AP_TRANSIENT=0
  AP_T0="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  if tx_has fw=1; then AP_FW=1; fi
  if tx_has mode=rollback; then AP_ROLLBACK=1; fi
  if tx_has transient=1; then AP_TRANSIENT=1; fi
  step="$(tx_get step)"
  if tx_has gate=passed; then
    warn "$COMPONENT: the install of v$AP_V stopped after its gate; finishing it"
    if ! ap_finish; then
      error "$COMPONENT: v$AP_V passed its gate, but its state could not be written; nothing runs until that is repaired"
      ap_cleanup
      exit 1
    fi
    ap_cleanup
    exit 0
  fi
  warn "$COMPONENT: the install of v$AP_V stopped during ${step:-CHECKOUT}; undoing it"
  AP_FAILED="${step:-CHECKOUT}"
  for x in "${PF_CARRY[@]}"; do
    [[ -f "$AP_DIR/carry/$x" && ! -e "$STACK_DIR/$x" ]] && cp -p -- "$AP_DIR/carry/$x" "$STACK_DIR/$x"
  done
  ap_rollback
  ap_cleanup
  exit 1
}

# End a nightly run that stops early, after the [ERROR] or [WARN] that says why. Its notices are
# saved with the ones it never reached, so no night count starts over.
stop_run() {
  # The reason is logged already; a notices file it cannot write must not add an [ERROR].
  save_notices keep || true
  exit 1
}

# The nightly check: find the newest sealed release the policy allows, check it, test it against
# this host, report it. The hold file, or a skip line that names no release, holds everything:
# nothing is checked or chosen. A refused or waiting release gets no completion line.
nightly() {
  local installed commit major v line newest="" chosen="" pending="" ready="" held=""
  # image-backup first, in a subshell, so neither component can stop the other.
  ib_nightly_part
  STEP='CHECK'
  installed="$(state_get version)"
  commit="$(state_get commit)"
  if [[ ! "$installed" =~ ^$SEMVER$ || -z "$commit" ]]; then
    error "$COMPONENT: no version recorded; docs/repair.md says how to record one with --record vX.Y.Z"
    exit 1
  fi
  check_installed_copy "$commit" "$installed" || stop_run
  list_remote || stop_run
  check_seen || stop_run
  check_installed_tags "$installed" "$commit" || stop_run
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
      check_release "$pending" || stop_run
      STEP='POLICY'
      notice "major $COMPONENT v$pending" "$PENDING_NIGHTS" \
        "$COMPONENT: v$pending is a major release and needs manual steps; staying on v$installed. Read its Migration notes in CHANGELOG.md"
    fi
    if [[ -n "$chosen" ]]; then
      check_release "$chosen" || stop_run
      if (( NIGHTLY_PREFLIGHT )); then
        preflight "$chosen" "$VERIFIED_COMMIT" "$installed" "$commit"
        if [[ "$PF_RESULT" != passed ]]; then
          save_notices
          if [[ "$PF_RESULT" == waits ]]; then exit 75; fi
          exit 1
        fi
      fi
      STEP='POLICY'
      if (( NIGHTLY_PREFLIGHT && NIGHTLY_APPLY )); then
        apply_release "$chosen" "$VERIFIED_COMMIT" "$installed" "$commit" 1 || stop_run
        if [[ "$AP_RESULT" == waits ]]; then
          save_notices
          exit 75
        fi
        installed="$chosen"
      else
        ready="$chosen"
        info "$COMPONENT: would install v$chosen"
      fi
    fi
  fi

  save_notices
  success "Release check complete: $COMPONENT v$installed installed${ready:+, v$ready ready}${held:+, on hold}$(ib_completion)."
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
    --record|--preflight|--apply)
      mode="${1#--}"
      [[ "${2:-}" =~ ^v$SEMVER$ ]] || usage 64
      ;;
    --rollback|--health|--recover) mode="${1#--}" ;;
    -h|--help) usage 0 ;;
    *) usage 64 ;;
  esac
  if [[ "$mode" == record && $# == 4 ]]; then
    # --record vX.Y.Z --component image-backup: the one place the component is named by hand.
    [[ "$3" == --component && "$4" == image-backup ]] || usage 64
    use_image_backup
  elif [[ "$mode" == record || "$mode" == preflight || "$mode" == apply ]]; then
    (( $# == 2 )) || usage 64
  else
    (( $# <= 1 )) || usage 64
  fi
  MODE="$mode"

  if [[ "$mode" == status ]]; then
    status || exit 1
    return 0
  fi
  # An install by hand runs as a transient unit of the installed copy, so a closed terminal or a
  # dropped SSH session cannot stop it halfway. Inside that unit, systemd sets INVOCATION_ID and
  # the JELLY_STACK_UNIT that systemd-run hands on. INVOCATION_ID alone says only that some unit
  # started this process, as for a CI runner's step or a shell a service started.
  if [[ ( "$mode" == apply || "$mode" == rollback ) &&
        ( "${JELLY_STACK_UNIT:-}" != "jelly-stack-$mode" || -z "${INVOCATION_ID:-}" ) ]]; then
    exec systemd-run --quiet --wait --collect --pipe --unit="jelly-stack-$mode" --property=KillMode=mixed \
      --setenv="JELLY_STACK_UNIT=jelly-stack-$mode" "$INSTALLED_COPY" "$@"
  fi

  trap 'error "update-release stopped during ${STEP} (line ${LINENO})."; exit 1' ERR
  trap '' PIPE
  mkdir -p "$STATE_DIR"
  chmod 700 "$STATE_DIR"
  take_run_lock
  check_setup || exit 1
  if [[ "$mode" != health ]]; then check_transaction; fi
  # Called plainly, not in a condition, so errexit and the ERR trap stay in force inside them. The
  # checks they call with "|| exit 1" run without both, so those test every step themselves.
  case "$mode" in
    record) record "$2" ;;
    preflight) preflight_cmd "$2" ;;
    apply) apply_cmd "$2" ;;
    rollback) rollback_cmd ;;
    health) health_cmd ;;
    # check_transaction has finished or undone an unfinished install; without one, nothing to do.
    recover) return 0 ;;
    *) nightly ;;
  esac
}

main "$@"; exit
