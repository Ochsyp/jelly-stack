#!/bin/bash

# -------------------------------------------------------
# Image pin check
#
# Checks the youtube-manager image docker-compose.yml pins, before a pull request moves the pin:
# that the release is sealed with the offline release key, that the digest is the one the release
# names, and that the registry serves it without a login, for the Pi's arm64 too. It also checks
# that the token provider is the one that release runs with. Every check runs, one line each.
# It is not in CI: CI has no trusted copy of the key. Pulls no image and changes nothing.
#
#   bash scripts/check-image-pin.sh ALLOWED_SIGNERS
#
# ALLOWED_SIGNERS is the maintainer's own file with the release key for the principal maintainer,
# never one from a repository. Needs git, ssh-keygen, curl and python3. Exits 0 when the pin is
# good, 1 when a check fails, 2 when it cannot start.
# -------------------------------------------------------

set -uo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE="$ROOT/docker-compose.yml"
REPO=https://github.com/Ochsyp/youtube-manager
IMAGE=ochsyp/youtube-manager

SIGNERS="${1:-}"
if [[ $# -ne 1 || ! -s "$SIGNERS" ]]; then
  echo "usage: $0 ALLOWED_SIGNERS   (a file that lists the release key)" >&2
  exit 2
fi
SIGNERS="$(realpath -- "$SIGNERS")"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'cannot make a scratch folder' >&2; exit 2; }
trap 'rm -rf -- "$S"' EXIT

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
finish() {
  echo
  if (( FAILURES )); then echo "Do not use this pin: $FAILURES check(s) failed."; exit 1; fi
  echo "The pin is good: $PIN"
  exit 0
}

# The images of $1's repository in Compose file $2, each once.
images_of() {
  awk -v name="$1" '$1 == "image:" && index($2, name) == 1 && substr($2, length(name) + 1) ~ /^[:@]/ { print $2 }' "$2" | sort -u
}
git_s() {
  GIT_TERMINAL_PROMPT=0 git -C "$S/git" -c core.hooksPath=/dev/null -c gpg.ssh.program=ssh-keygen \
    -c gpg.ssh.allowedSignersFile="$SIGNERS" "$@"
}
fetch() { curl -fsSL --proto '=https' --max-time 60 -o "$@"; }

# =======================================================
#                         THE PIN
# =======================================================

PIN="$(images_of "ghcr.io/$IMAGE" "$COMPOSE")"
if [[ -z "$PIN" || "$PIN" == *$'\n'* ]]; then
  fail "docker-compose.yml does not name one image of ghcr.io/$IMAGE: '${PIN//$'\n'/ }'"
  finish
fi
if [[ ! "$PIN" =~ :([0-9]+\.[0-9]+\.[0-9]+)@(sha256:[0-9a-f]{64})$ ]]; then
  fail "the image has no version with a digest: $PIN"
  finish
fi
V="${BASH_REMATCH[1]}"
DIGEST="${BASH_REMATCH[2]}"
pass "docker-compose.yml pins version $V by digest"

# =======================================================
#                         THE SEAL
# =======================================================

COMMIT=''
git init -q --bare "$S/git" || { echo 'git init failed' >&2; exit 2; }
if ! git_s fetch -q --no-tags "$REPO.git" "refs/tags/v$V:refs/pin/release" "refs/tags/seal/v$V:refs/pin/seal" \
     refs/heads/main:refs/pin/main 2> "$S/err"; then
  fail "cannot fetch v$V, seal/v$V and main: $(head -n 1 "$S/err")"
elif [[ "$(git_s cat-file -t refs/pin/seal)" != tag ]]; then
  fail "seal/v$V is not an annotated tag"
else
  body="$(git_s cat-file tag refs/pin/seal)"
  header="$(sed '/^$/q' <<< "$body")"
  sealed="$(sed -n 's/^object //p' <<< "$header")"
  subject="$(sed -n '/^$/{n;p;q}' <<< "$body")"
  signature="$(git_s verify-tag --raw refs/pin/seal 2>&1)" || signature="refused: $signature"
  if ! grep -qx 'type commit' <<< "$header" || ! grep -qxF "tag seal/v$V" <<< "$header"; then
    fail "the object under seal/v$V is another tag, or tags no commit"
  elif [[ "$subject" != "youtube-manager v$V" ]]; then
    fail "the message of seal/v$V is not 'youtube-manager v$V'"
  elif [[ ! "$signature" =~ ^Good\ \"git\"\ signature\ for\ maintainer\ with\ [^\ ]+\ key\ SHA256: ]]; then
    fail "seal/v$V has no good signature by a key ALLOWED_SIGNERS lists for maintainer"
  elif [[ "$(git_s rev-parse 'refs/pin/release^{commit}')" != "$sealed" ]]; then
    fail "v$V and seal/v$V name different commits"
  elif ! git_s merge-base --is-ancestor "$sealed" refs/pin/main; then
    fail "the sealed commit is not on main"
  elif [[ "$(git_s show "$sealed:VERSION")" != "$V" ]]; then
    fail "VERSION at the sealed commit is not $V"
  else
    COMMIT="$sealed"
    pass "seal/v$V is signed by the release key and names commit ${COMMIT:0:12}, which is v$V and on main"
  fi
fi

# =======================================================
#                      THE RELEASE'S DIGEST
# =======================================================

files="$REPO/releases/download/v$V"
if ! fetch "$S/image.json" "$files/image.json" 2> "$S/err" || ! fetch "$S/SHA256SUMS" "$files/SHA256SUMS" 2> "$S/err"; then
  fail "cannot read the release's image.json and SHA256SUMS: $(head -n 1 "$S/err")"
elif ! grep -qxE "$(sha256sum < "$S/image.json" | cut -d' ' -f1) [ *]image\.json" "$S/SHA256SUMS"; then
  fail 'SHA256SUMS does not list this image.json'
elif [[ -z "$COMMIT" ]]; then
  fail 'image.json cannot be compared, because no commit is proven sealed'
else
  # One line for each field that differs from the pin or the seal.
  differs="$(python3 -I - "$S/image.json" "$V" "$COMMIT" "$IMAGE" "$DIGEST" <<'EOF' 2>&1
import json, sys
path, version, commit, image, digest = sys.argv[1:]
have = json.load(open(path, encoding="utf-8"))
want = {"name": "youtube-manager", "version": version, "tag": "v" + version, "commit": commit,
        "image": "ghcr.io/" + image, "digest": digest}
print(", ".join(key for key in want if have.get(key) != want[key]))
EOF
)"
  if [[ -z "$differs" ]]; then pass 'image.json names this commit and this digest'; else fail "image.json names another ${differs##*$'\n'}"; fi
fi

# =======================================================
#                       THE REGISTRY
# =======================================================

# Any reader gets this token; it stands for no account.
token="$(fetch - "https://ghcr.io/token?scope=repository:$IMAGE:pull" 2> /dev/null |
  python3 -I -c 'import json, sys; print(json.load(sys.stdin)["token"])' 2> /dev/null)"
if ! fetch "$S/index" -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.index.v1+json' \
     "https://ghcr.io/v2/$IMAGE/manifests/$DIGEST" 2> "$S/err"; then
  fail "the registry does not serve the digest without a login: $(head -n 1 "$S/err")"
elif [[ "sha256:$(sha256sum < "$S/index" | cut -d' ' -f1)" != "$DIGEST" ]]; then
  fail 'the registry serves something else under the digest'
elif ! python3 -I -c 'import json, sys
found = {(m.get("platform") or {}).get("architecture") for m in json.load(open(sys.argv[1], encoding="utf-8")).get("manifests", [])}
sys.exit(0 if "arm64" in found else 1)' "$S/index"; then
  fail 'the image has no build for arm64'
else
  pass 'the registry serves the digest without a login, with arm64'
fi

# =======================================================
#                       THE PROVIDER
# =======================================================

provider=brainicism/bgutil-ytdlp-pot-provider
ours="$(images_of "$provider" "$COMPOSE")"
if [[ -n "$COMMIT" ]] && git_s show "$COMMIT:compose.example.yaml" > "$S/example.yaml" 2> /dev/null; then
  theirs="$(images_of "$provider" "$S/example.yaml")"
  if [[ -n "$ours" && "$ours" == "$theirs" ]]; then
    pass "the token provider is the one the release runs with: $ours"
  else
    fail "the token provider is '$ours', the release runs with '$theirs'"
  fi
else
  fail 'the token provider cannot be compared with the sealed release'
fi
finish
