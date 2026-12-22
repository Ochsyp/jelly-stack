#!/bin/bash

# -------------------------------------------------------
# Image pin check harness
#
# Runs scripts/check-image-pin.sh against a made-up youtube-manager repository with its own
# release key, and a stub curl that serves the release's files and the registry. A good pin must
# pass, and each fault must fail for its own reason. Needs git, ssh-keygen and python3, no
# network. Exits 1 on a failed check.
#
#   bash scripts/ci/check-image-pin-test.sh
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT
mkdir -p "$S/bin" "$S/keys" "$S/repo/scripts"
[[ -f "$ROOT/scripts/check-image-pin.sh" ]] || { echo 'FAIL  setup: scripts/check-image-pin.sh is missing'; exit 1; }
cp "$ROOT/scripts/check-image-pin.sh" "$S/repo/scripts/"

FAILURES=0
fail() { echo "FAIL  $CASE: $*"; FAILURES=$(( FAILURES + 1 )); CASE_OK=0; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; else sed 's/^/      /' "$S/out"; fi; }

# No config of this machine: git finds the made-up repository under the real address.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_COUNT=1 GIT_CONFIG_VALUE_0=https://github.com/Ochsyp/youtube-manager.git
export GIT_CONFIG_KEY_0="url.file://$S/ytm.insteadOf"
g() { git -c init.defaultBranch=main -C "$S/ytm" "$@"; }

for key in release other; do ssh-keygen -q -t ed25519 -N '' -C "$key" -f "$S/keys/$key" || exit 1; done
printf 'maintainer namespaces="git" %s\n' "$(cut -d' ' -f1,2 "$S/keys/release.pub")" > "$S/keys/allowed_signers"

# curl: serves $S/web/<the address without https:// and its query>, and fails as curl -f does for
# any other. The registry's manifests need the token its token address gave.
{
  printf '#!/bin/bash\nS=%q\n' "$S"
  cat <<'EOF'
out=/dev/stdout prev='' token=''
for a in "$@"; do
  if [[ "$prev" == -o ]]; then out="$a"; fi
  if [[ "$a" == 'Authorization: Bearer made-up-token' ]]; then token=1; fi
  prev="$a"
done
url="${!#}"
printf '%s\n' "$url" >> "$S/curl.log"
url="${url%%\?*}"
if [[ "$out" == - ]]; then out=/dev/stdout; fi
if [[ "$url" != https://* || ! -f "$S/web/${url#https://}" ]]; then echo 'curl: (22) The requested URL returned error: 404' >&2; exit 22; fi
if [[ "$url" == */manifests/* && -z "$token" ]]; then echo 'curl: (22) The requested URL returned error: 401' >&2; exit 22; fi
cat "$S/web/${url#https://}" > "$out"
EOF
} > "$S/bin/curl"
chmod +x "$S/bin/curl"

PROVIDER="brainicism/bgutil-ytdlp-pot-provider:2.0.2@sha256:$(printf 'b%.0s' {1..64})"

# The registry serves the index file $S/index under its own digest, which DIGEST then holds.
serve_index() {
  DIGEST="sha256:$(sha256sum < "$S/index" | cut -d' ' -f1)"
  mkdir -p "$S/web/ghcr.io/v2/ochsyp/youtube-manager/manifests"
  cp "$S/index" "$S/web/ghcr.io/v2/ochsyp/youtube-manager/manifests/$DIGEST"
}
# image.json and SHA256SUMS of release 1.2.3, for commit $1 and digest $2.
publish() {
  local dir="$S/web/github.com/Ochsyp/youtube-manager/releases/download/v1.2.3"
  mkdir -p "$dir"
  printf '{"schema": 1, "name": "youtube-manager", "version": "1.2.3", "tag": "v1.2.3", "commit": "%s", "image": "ghcr.io/ochsyp/youtube-manager", "digest": "%s"}\n' \
    "$1" "$2" > "$dir/image.json"
  (cd "$dir" && sha256sum image.json > SHA256SUMS)
}
# Seal 1.2.3: commit $1, key $2, message $3.
seal() {
  g tag -d seal/v1.2.3 > /dev/null 2>&1
  g -c gpg.format=ssh -c "user.signingkey=$S/keys/$2" tag -s -m "$3" seal/v1.2.3 "$1"
}
# The Compose file: the images of the two services and of the provider.
compose() {
  printf 'services:\n  youtube-manager:\n    image: %s\n  youtube-worker:\n    image: %s\n  bgutil-provider:\n    image: %s\n' \
    "$1" "$2" "$3" > "$S/repo/docker-compose.yml"
}

# A case with a good release and a good pin, for the case to break.
begin() {
  CASE="$1"; CASE_OK=1
  rm -rf -- "${S:?}/ytm" "${S:?}/web" "$S/curl.log"
  git -c init.defaultBranch=main init -q "$S/ytm"
  printf '1.2.3\n' > "$S/ytm/VERSION"
  printf 'services:\n  bgutil-provider:\n    image: %s\n' "$PROVIDER" > "$S/ytm/compose.example.yaml"
  g add -A && g commit -q -m release
  COMMIT="$(g rev-parse HEAD)"
  g tag v1.2.3
  seal "$COMMIT" release 'youtube-manager v1.2.3'
  printf 'later\n' > "$S/ytm/later" && g add -A && g commit -q -m later
  mkdir -p "$S/web/ghcr.io"
  printf '{"token": "made-up-token"}\n' > "$S/web/ghcr.io/token"
  printf '{"manifests": [{"platform": {"architecture": "amd64", "os": "linux"}}, {"platform": {"architecture": "arm64", "os": "linux"}}]}\n' > "$S/index"
  serve_index
  publish "$COMMIT" "$DIGEST"
  PIN="ghcr.io/ochsyp/youtube-manager:1.2.3@$DIGEST"
  compose "$PIN" "$PIN" "$PROVIDER"
}
run() {
  PATH="$S/bin:$PATH" bash "$S/repo/scripts/check-image-pin.sh" "${1-$S/keys/allowed_signers}" > "$S/out" 2>&1
  RC=$?
}
expect_fails() {
  run
  [[ "$RC" == 1 ]] || fail "exit status $RC, expected 1"
  grep -qE "^FAIL  .*$1" "$S/out" || fail "no FAIL line about: $1"
  ! grep -q '^The pin is good' "$S/out" || fail 'it calls the pin good'
  end
}

begin 'a sealed release with its own digest passes'
run
[[ "$RC" == 0 ]] || fail "exit status $RC, expected 0"
! grep -q '^FAIL' "$S/out" || fail 'a FAIL line'
grep -qF "The pin is good: $PIN" "$S/out" || fail 'it does not name the pin'
end

begin 'a seal by another key'
seal "$COMMIT" other 'youtube-manager v1.2.3'
expect_fails 'signature'

begin 'a seal with the message of another repository'
seal "$COMMIT" release 'jelly-stack v1.2.3'
expect_fails 'message'

begin 'a seal on another commit'
seal main release 'youtube-manager v1.2.3'
expect_fails 'different commits'

begin 'a seal that is no signed tag'
g tag -d seal/v1.2.3 > /dev/null && g tag seal/v1.2.3 "$COMMIT"
expect_fails 'annotated'

begin 'a release without a seal'
g tag -d seal/v1.2.3 > /dev/null
expect_fails 'seal/v1\.2\.3'

begin 'the seal of another version under this name'
g -c gpg.format=ssh -c "user.signingkey=$S/keys/release" tag -s -m 'youtube-manager v1.2.3' seal/v1.2.2 "$COMMIT"
g update-ref refs/tags/seal/v1.2.3 "$(g rev-parse refs/tags/seal/v1.2.2)"
expect_fails 'another tag'

begin 'a release that is not on main'
g checkout -q -b side "$COMMIT" && g commit -q --allow-empty -m side
g tag -f v1.2.3 > /dev/null && seal side release 'youtube-manager v1.2.3' && g checkout -q main
publish "$(g rev-parse side)" "$DIGEST"
expect_fails 'main'

begin 'the digest of another image'
publish "$COMMIT" "sha256:$(printf 'c%.0s' {1..64})"
expect_fails 'image\.json.*digest'

begin 'an image.json of another commit'
publish "$(g rev-parse main)" "$DIGEST"
expect_fails 'image\.json.*commit'

begin 'an image.json that SHA256SUMS does not list'
printf ' \n' >> "$S/web/github.com/Ochsyp/youtube-manager/releases/download/v1.2.3/image.json"
expect_fails 'SHA256SUMS'

begin 'two services with different pins'
compose "$PIN" "${PIN/1.2.3/1.2.2}" "$PROVIDER"
expect_fails 'one image'

begin 'a pin without a digest'
compose ghcr.io/ochsyp/youtube-manager:1.2.3 ghcr.io/ochsyp/youtube-manager:1.2.3 "$PROVIDER"
expect_fails 'digest'

begin 'an image without arm64'
printf '{"manifests": [{"platform": {"architecture": "amd64", "os": "linux"}}]}\n' > "$S/index"
serve_index
publish "$COMMIT" "$DIGEST"
PIN="ghcr.io/ochsyp/youtube-manager:1.2.3@$DIGEST"
compose "$PIN" "$PIN" "$PROVIDER"
expect_fails 'arm64'

begin 'a registry that serves something else under the digest'
printf '\n' >> "$S/web/ghcr.io/v2/ochsyp/youtube-manager/manifests/$DIGEST"
expect_fails 'something else under the digest'

begin 'a registry that does not have the digest'
rm -- "$S/web/ghcr.io/v2/ochsyp/youtube-manager/manifests/$DIGEST"
expect_fails 'does not serve the digest'

begin 'a provider the release does not name'
compose "$PIN" "$PIN" "${PROVIDER/2.0.2/2.0.1}"
expect_fails 'provider'

begin 'without the signers file nothing is asked'
run "$S/keys/none"
[[ "$RC" == 2 ]] || fail "exit status $RC, expected 2"
[[ ! -e "$S/curl.log" ]] || fail 'it went to the network'
end

echo
if (( FAILURES )); then
  echo "$FAILURES image pin check(s) failed."
  exit 1
fi
echo 'All image pin checks passed.'
