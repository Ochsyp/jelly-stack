#!/bin/bash

# -------------------------------------------------------
# Container update harness
#
# Runs host/update-containers.sh from a copy whose fixed paths point into a scratch folder,
# against a stub Docker that holds a list of images. It proves which old pinned images the update
# removes, that Squid's logs are rotated, that a failure in either is a [WARN] which stops
# nothing, and that the update builds no image. update-containers-real.sh runs the same script on
# real Docker in CI. Needs no root, no network and no Docker. Exits 1 on a failed check.
#
#   bash scripts/ci/update-containers-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT
mkdir -p "$S/bin" "$S/log" "$S/state" "$S/stack/host"
LOG="$S/log/update-containers.log"

FAILURES=0
CASE='setup'
CASE_OK=1
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; else sed 's/^/      log: /' "$LOG" 2>/dev/null; fi; }

# =======================================================
#                        STUBS
# =======================================================

# docker. $S/images holds the host's images, one "REPOSITORY TAG DIGEST" per line, with "used"
# after it for one a container uses; $S/compose-images what Compose lists. A file list-fails,
# ls-fails or rotate-fails makes that call fail; with rotate-stuck Squid takes the signal and
# renames nothing.
{
  printf '#!/bin/bash\nS=%q\n' "$S"
  cat <<'EOF'
printf '%s\n' "$*" >> "$S/docker.log"
case "$1 ${2:-}" in
  'compose '*)
    if [[ " $* " == *' config --images '* ]]; then
      if [[ -e "$S/list-fails" ]]; then echo 'a variable is missing' >&2; exit 1; fi
      cat "$S/compose-images"
    fi
    ;;
  'image ls')
    if [[ -e "$S/ls-fails" ]]; then echo 'Cannot connect to the Docker daemon' >&2; exit 1; fi
    awk -v r="${!#}" '$1 == r { print $2, $3 }' "$S/images"
    ;;
  'image rm')
    if awk -v i="${!#}" '$1 "@" $3 == i && $4 == "used" { f = 1 } END { exit !f }' "$S/images"; then
      echo 'Error response from daemon: conflict: unable to delete it (must be forced)' >&2
      exit 1
    fi
    awk -v i="${!#}" '$1 "@" $3 != i' "$S/images" > "$S/images.new" && mv -f "$S/images.new" "$S/images"
    echo "Untagged: ${!#}"
    ;;
  'exec -i')
    cat > "$S/curl-config"
    echo '{"HasPendingRestart":false}'
    ;;
  'exec squid')
    # access.log's inode, which moves on with each rotation that works.
    if [[ "$3" == stat ]]; then wc -c < "$S/rotated"; exit 0; fi
    if [[ -e "$S/rotate-fails" ]]; then echo 'squid: ERROR: No running copy' >&2; exit 1; fi
    if [[ ! -e "$S/rotate-stuck" ]]; then printf x >> "$S/rotated"; fi
    ;;
esac
exit 0
EOF
} > "$S/bin/docker"
printf '#!/bin/bash\nexit 0\n' > "$S/bin/sleep"
chmod +x "$S/bin/docker" "$S/bin/sleep"
printf '#!/bin/bash\necho run >> %q\n' "$S/firewall.log" > "$S/stack/host/update-firewall.sh"
printf 'JELLYFIN_URL=https://jellyfin.example.invalid\nJELLYFIN_TOKEN=made-up-token\n' > "$S/stack/.env"

sed -e "s|\"/var/log/|\"$S/log/|; s|^cd /srv/jelly-stack\$|cd \"$S/stack\"|" \
    -e "s|^TRANSACTION=\"/var/lib/jelly-stack/transaction\"\$|TRANSACTION=\"$S/state/transaction\"|" \
    -e "s|^PATH=/usr/local/sbin:|PATH=$S/bin:/usr/local/sbin:|" \
    "$ROOT/host/update-containers.sh" > "$S/update-containers.sh"
for line in "LOGFILE=\"$LOG\"" "cd \"$S/stack\"" "TRANSACTION=\"$S/state/transaction\"" \
            "PATH=$S/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin:\$PATH"; do
  grep -qxF -- "$line" "$S/update-containers.sh" || fail "host/update-containers.sh has no line to point at the scratch folder: ${line%%=*}"
done
(( FAILURES == 0 )) || exit 1

# =======================================================
#                       HELPERS
# =======================================================

APP=registry.example.invalid:5000/owner/app
# A digest of one repeated hex digit.
d() { printf 'sha256:%s' "$(printf "$1%.0s" {1..64})"; }

# A case: what Compose lists follows the name. The host has the pin in use, an old pin, a tagged
# image of the same repository, another repository's old digest and the old local image.
begin() {
  CASE="$1"; CASE_OK=1; shift
  rm -f -- "$S/docker.log" "$S/curl-config" "$S/firewall.log" "$S/list-fails" "$S/ls-fails" "$S/rotate-fails" "$S/rotate-stuck" "$LOG"
  : > "$S/rotated"
  printf '%s\n' "$@" > "$S/compose-images"
  printf '%s\n' "$APP <none> $(d 2) used" "$APP <none> $(d 1)" "$APP latest $(d 3)" \
    "other/app <none> $(d 4)" "jelly-stack/youtube-manager latest $(d 5)" > "$S/images"
  cp "$S/images" "$S/before"
}
run() {
  PATH="$S/bin:$PATH" timeout 60 bash "$S/update-containers.sh" > "$S/out" 2>&1
  RC=$?
}
# What every run must leave true: it went on to the firewall, Squid and its last line.
expect_complete() {
  [[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
  [[ "$(tail -n 1 "$LOG" 2>/dev/null)" == *'Jelly Stack update complete.' ]] || fail 'the log does not end with the completion line'
  [[ -s "$S/firewall.log" ]] || fail 'the firewall script never ran'
  grep -qx 'restart squid' "$S/docker.log" || fail 'Squid was not restarted'
  ! grep -q '^\[ERROR\]' "$LOG" || fail "an [ERROR] line: $(grep -m 1 '^\[ERROR\]' "$LOG")"
}
expect_warn() { grep -qE "^\[WARN\] .*$1" "$LOG" || fail "no [WARN] line about: $1"; }
expect_no_warn() { ! grep -q '^\[WARN\]' "$LOG" || fail "a [WARN] line: $(grep -m 1 '^\[WARN\]' "$LOG")"; }
# The host has every image it had before, except each one given.
expect_gone() {
  local want="$S/want" i
  cp "$S/before" "$want"
  for i in "$@"; do awk -v i="$i" '$1 "@" $3 != i' "$want" > "$want.new" && mv -f "$want.new" "$want"; done
  cmp -s "$want" "$S/images" || fail "the host's images differ: $(diff "$want" "$S/images" | tr '\n' ' ')"
}

# =======================================================
#                        CASES
# =======================================================

begin 'an old pin goes; the pin, a tag, another repository and the local image stay' \
  "$APP:1.1.0@$(d 2)" "$APP:1.1.0@$(d 2)" other/app:latest
run
expect_complete
expect_no_warn
expect_gone "$APP@$(d 1)"
grep -qF "$APP@$(d 1)" "$LOG" || fail 'the log does not name the image it removed'
! grep -qE '^image rm .*(-f|--force)' "$S/docker.log" || fail 'it removed an image by force'
up="$(grep -n '^compose up' "$S/docker.log" | cut -d: -f1)"
rm_at="$(grep -n '^image rm' "$S/docker.log" | cut -d: -f1)"
(( ${up:-0} && ${rm_at:-0} > ${up:-0} )) || fail 'it removed the old pin before the containers moved to the new one'
end

begin 'a new pin the install has not used yet goes too' "$APP:1.0.0@$(d 1)"
sed -i "s/ used\$//; s/$(d 1)\$/& used/" "$S/images"
cp "$S/images" "$S/before"
run
expect_complete
expect_no_warn
expect_gone "$APP@$(d 2)"
end

begin 'an old pin a container uses stays, with a [WARN]' "$APP:1.1.0@$(d 2)"
sed -i "s/$(d 1)\$/& used/" "$S/images"
cp "$S/images" "$S/before"
printf '%s\n' "$APP <none> $(d 6)" | tee -a "$S/before" >> "$S/images"
run
expect_complete
expect_warn "$(d 1).*conflict"
expect_gone "$APP@$(d 6)"
end

begin 'Compose cannot list the images: a [WARN], and nothing goes' "$APP:1.1.0@$(d 2)"
touch "$S/list-fails"
run
expect_complete
expect_warn 'old pinned images'
expect_gone
end

begin 'Docker cannot list the images: a [WARN], and nothing goes' "$APP:1.1.0@$(d 2)"
touch "$S/ls-fails"
run
expect_complete
expect_warn "$APP"
expect_gone
end

begin "Squid's logs are rotated once, before Squid restarts" "$APP:latest"
run
expect_complete
expect_no_warn
[[ "$(grep -xE 'exec squid squid -k rotate|restart squid' "$S/docker.log" | paste -sd,)" == 'exec squid squid -k rotate,restart squid' ]] \
  || fail "the calls to Squid were: $(grep squid "$S/docker.log" | paste -sd,)"
end

begin "Squid's logs cannot be rotated: a [WARN], and Squid still restarts" "$APP:latest"
touch "$S/rotate-fails"
run
expect_complete
expect_warn 'No running copy'
end

begin "Squid takes the signal but renames nothing: a [WARN], not a success" "$APP:latest"
touch "$S/rotate-stuck"
run
expect_complete
expect_warn 'access.log is still the old file'
! grep -q "Rotated Squid's logs" "$LOG" || fail 'the log says the logs were rotated'
end

begin 'without a pinned image nothing is asked and nothing goes' "$APP:latest" other/app
run
expect_complete
expect_no_warn
expect_gone
! grep -q '^image \(ls\|rm\)' "$S/docker.log" || fail 'it looked for old pins of an image that is not pinned'
end

begin 'two pins of one repository both stay' "$APP:1.1.0@$(d 2)" "$APP:1.0.0@$(d 1)"
run
expect_complete
expect_no_warn
expect_gone
end

begin "Jellyfin's API key reaches curl on stdin, never on a command line" "$APP:latest"
run
expect_complete
expect_no_warn
! grep -q 'made-up-token' "$S/docker.log" "$S/out" "$LOG" || fail 'the key is on a command line or in the log'
[[ "$(cat "$S/curl-config" 2>/dev/null)" == $'url = "https://jellyfin.example.invalid/System/Info"\nheader = "Authorization: MediaBrowser Token=\\"made-up-token\\""' ]] \
  || fail "curl's config was: $(cat "$S/curl-config" 2>/dev/null)"
end

begin 'every image is pulled and none is built' "$APP:1.1.0@$(d 2)"
run
expect_complete
grep -qx 'compose pull' "$S/docker.log" || fail "the pull is not a plain one: $(grep '^compose.* pull' "$S/docker.log")"
grep -qx 'compose up -d' "$S/docker.log" || fail "the start is not a plain one: $(grep '^compose.* up ' "$S/docker.log")"
end

echo
if (( FAILURES )); then
  echo "$FAILURES container update check(s) failed."
  exit 1
fi
echo 'All container update checks passed.'
