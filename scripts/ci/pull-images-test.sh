#!/bin/bash
# Test of scripts/ci/pull-images.sh, without Docker or a network: stubs stand in for docker,
# systemctl and sleep. Usage: bash scripts/ci/pull-images-test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT
FAILURES=0
A=one/a:1@sha256:$(printf 'a%.0s' {1..64})
B=registry.example/b:2

export STUBS="$S"
mkdir "$S/bin"
# Per image: $S/refuse holds how many pulls are refused before one works; $S/here what is present.
cat > "$S/bin/docker" <<'EOF'
#!/bin/bash
key="$(tr -c 'a-z0-9\n' _ <<< "${*: -1}")"
case "$1 $2" in
  'image inspect') [[ -e "$STUBS/here/$key" ]] ;;
  'info -f') [[ -e "$STUBS/reloaded" ]] && python3 -c 'import json, sys; print(*json.load(open(sys.argv[1]))["registry-mirrors"])' "$STUBS/daemon.json"; exit 0 ;;
  'pull -q')
    echo "$3" >> "$STUBS/pulls"
    left="$(cat "$STUBS/refuse/$key" 2> /dev/null || echo 0)"
    if (( left > 0 )); then
      echo $(( left - 1 )) > "$STUBS/refuse/$key"
      printf 'first line\nError response from daemon: rate limit\n' >&2
      exit 1
    fi
    : > "$STUBS/here/$key" ;;
  *) echo "unexpected: docker $*" >&2; exit 9 ;;
esac
EOF
cat > "$S/bin/systemctl" <<'EOF'
#!/bin/bash
echo "$*" >> "$STUBS/systemctl"
[[ ! -e "$STUBS/no-reload" ]] || exit 1
: > "$STUBS/reloaded"
EOF
# shellcheck disable=SC2016 # the stub expands it
printf '#!/bin/bash\necho "$1" >> "$STUBS/sleeps"\n' > "$S/bin/sleep"
chmod +x "$S"/bin/*
sed "s|^DAEMON=.*|DAEMON=$S/daemon.json|" "$ROOT/scripts/ci/pull-images.sh" > "$S/pull-images.sh"
grep -qxF "DAEMON=$S/daemon.json" "$S/pull-images.sh" || { echo 'FAIL  setup: pull-images.sh has no DAEMON line'; exit 1; }

begin() { CASE=$1 CASE_OK=1; rm -rf -- "${S:?}"/{here,refuse,pulls,systemctl,sleeps,reloaded,no-reload,daemon.json}; mkdir "$S/here" "$S/refuse"; }
refuse() { echo "$2" > "$S/refuse/$(tr -c 'a-z0-9\n' _ <<< "$1")"; }
run() { OUT="$(PATH="$S/bin:$PATH" GITHUB_ACTIONS="${ACTIONS-true}" bash "$S/pull-images.sh" "$@" 2>&1)"; RC=$?; }
is() { [[ "$2" == "$3" ]] || { echo "FAIL  $CASE: $1: got '$2', expected '$3'"; CASE_OK=0; FAILURES=$(( FAILURES + 1 )); }; }
pulls() { sort "$S/pulls" 2> /dev/null | uniq -c | awk '{ print $1, $2 }'; }
end() { if (( CASE_OK )); then echo "PASS  $CASE"; else printf '      %s\n' "${OUT//$'\n'/$'\n'      }"; fi; }

begin 'each image is pulled once, also when it is named twice'
run "$A" "$B" "$A"
is 'exit status' "$RC" 0
is 'pulls' "$(pulls)" "1 $A
1 $B"
is 'waits' "$(cat "$S/sleeps" 2> /dev/null)" ''
end

begin 'the mirror is set before the first pull, and the other settings of Docker stay'
echo '{"features": {"x": true}, "registry-mirrors": ["https://old.example"]}' > "$S/daemon.json"
run "$A"
is 'exit status' "$RC" 0
is 'daemon.json' "$(python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True))' "$S/daemon.json")" \
  '{"features": {"x": true}, "registry-mirrors": ["https://mirror.gcr.io"]}'
is 'systemctl' "$(cat "$S/systemctl")" 'reload docker'
run "$B"
is 'a second run reloads nothing' "$(cat "$S/systemctl")" 'reload docker'
end

begin 'without the mirror the pulls go on, with a word about it'
: > "$S/no-reload"
run "$A"
is 'exit status' "$RC" 0
is 'warning' "$(grep -c '^::warning::' <<< "$OUT")" 1
end

begin 'an image that is here is not asked for'
run "$A"
run "$A"
is 'exit status' "$RC" 0
is 'pulls' "$(pulls)" "1 $A"
end

begin 'only the refused image is tried again'
refuse "$A" 2
run "$A" "$B"
is 'exit status' "$RC" 0
is 'pulls' "$(pulls)" "3 $A
1 $B"
is 'waits' "$(paste -sd' ' "$S/sleeps")" '30 60'
is 'errors' "$(grep -c '::error::' <<< "$OUT")" 0
end

begin 'an image that cannot be had ends it with one line'
refuse "$A" 99
run "$A" "$B"
is 'exit status' "$RC" 1
is 'pulls' "$(pulls)" "4 $A
1 $B"
is 'waits' "$(paste -sd' ' "$S/sleeps")" '30 60 120'
is 'error lines' "$(grep -c '^::error::' <<< "$OUT")" 1
is 'the line names the image and the reason' "$(grep '^::error::' <<< "$OUT" | grep -F "$A" | grep -cF 'rate limit')" 1
is 'the line does not name the other' "$(grep '^::error::' <<< "$OUT" | grep -cF "$B")" 0
end

begin 'no image is a mistake'
run
is 'exit status' "$RC" 64
end

begin 'it refuses to run outside GitHub Actions'
ACTIONS='' run "$A"
is 'exit status' "$RC" 2
is 'daemon.json' "$(ls "$S/daemon.json" 2> /dev/null)" ''
end

echo
if (( FAILURES )); then echo "$FAILURES check(s) of the image download failed."; exit 1; fi
echo 'All checks of the image download passed.'
