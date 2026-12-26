#!/bin/bash

# -------------------------------------------------------
# Prowlarr's own definitions on real Docker
#
# Starts Prowlarr as docker-compose.yml defines it, with indexer-definitions/ mounted read-only into
# its folder, beside made-up sources. It proves that Prowlarr takes the mount, on a new host and on
# one that already has its own copies of the files, that sources outlive the change and the way
# back, that the command in docs/setup.md sets a source's address, and what each definition makes of
# good and broken answers. It asks no real source. For CI: it needs root and Docker, takes
# Prowlarr's real name and network, and pulls one image. Exits 1 on a failed check.
#
#   sudo env "PATH=$PATH" GITHUB_ACTIONS=true bash scripts/ci/indexer-definitions-real.sh
# -------------------------------------------------------

set -uo pipefail
if [[ ${GITHUB_ACTIONS:-} != true ]]; then
  echo 'FAIL  setup: runs on a GitHub runner only; it takes the name of the real container' >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ "$S" == /?*/?* && -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
MOUNT='/indexer-definitions:/config/Definitions/Custom:ro'

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }
# stack FILE ARGS: Compose on the release's file or, as before.yml, on the same file without the mount.
stack() { docker compose -p indexers-ci --project-directory "$S/stack" -f "$1" --env-file "$S/stack/.env" "${@:2}"; }
cleanup() {
  docker rm -f -v indexer-fake > /dev/null 2>&1
  stack "$ROOT/docker-compose.yml" down -t 5 > /dev/null 2>&1
  rm -rf -- "$S"
}
trap cleanup EXIT
finish() {
  echo
  if (( FAILURES )); then
    docker logs prowlarr 2>&1 | grep -E '\[(Warn|Error|Fatal)\]' | tail -n 20
    echo "$FAILURES check(s) of Prowlarr's definitions on real Docker failed."
    exit 1
  fi
  echo "All checks of Prowlarr's definitions on real Docker passed."
  exit 0
}

value() { sed -nE "s/^$1=//p" "$S/stack/.env"; }
mkdir -p "$S/stack"
chmod 755 "$S"
cp -R "$ROOT/indexer-definitions" "$S/stack/"
DEFS=("$S/stack/indexer-definitions/json-by-imdb.yml" "$S/stack/indexer-definitions/json-by-source.yml")
# The pause between two requests is for real sites; the shortest one saves minutes here.
sed -i 's/^requestDelay: 5$/requestDelay: 2/' "${DEFS[@]}"
sed -e "s|^DOCKERCONFDIR=.*|DOCKERCONFDIR=$S/stack|; s|^DOCKERSTORAGEDIR=.*|DOCKERSTORAGEDIR=$S/mnt|" \
  -e 's|^NO_PROXY=.*|&,madeupx.example.invalid|' "$ROOT/.env.example" > "$S/stack/.env"
grep -vF "$MOUNT" "$ROOT/docker-compose.yml" > "$S/before.yml"
if [[ "$(diff "$S/before.yml" "$ROOT/docker-compose.yml" | grep -c '^>')" == 1 ]]; then
  pass 'docker-compose.yml mounts the definitions read-only'
else
  fail 'docker-compose.yml mounts the definitions read-only'
  finish
fi

# Start Prowlarr with Compose file $1, wait until it answers, and put the made-up sources beside it.
start() {
  if ! stack "$1" up -d --no-deps prowlarr > "$S/up.log" 2>&1; then tail -n 20 "$S/up.log"; return 1; fi
  local i
  for i in $(seq 60); do
    docker exec prowlarr curl -fsS --noproxy '*' -o /dev/null http://127.0.0.1:9696/ping 2> /dev/null && break
    sleep 2
  done
  (( i < 60 )) || return 1
  docker rm -f indexer-fake > /dev/null 2>&1
  docker run -d --name indexer-fake --network indexers-ci_jelly_internal --network-alias madeupx.example.invalid \
    -v "$ROOT/scripts/ci:/t:ro" -v "$S/stack/prowlarr:/prowlarr:ro" --entrypoint python3 \
    "$(docker inspect -f '{{.Config.Image}}' prowlarr)" -I /t/indexer-definitions-fake.py 8080 > /dev/null || return 1
  sleep 2
}
checks() {
  local rc=0
  docker exec indexer-fake python3 -I /t/indexer-definitions-checks.py "$1" || rc=$?
  (( rc == 0 )) || FAILURES=$(( FAILURES + 1 ))
}
# A host's folder before Prowlarr's first start, with the one folder docs/setup.md has you make.
new_host() {
  stack "$ROOT/docker-compose.yml" down -t 5 > /dev/null 2>&1
  rm -rf -- "${S:?}/stack/prowlarr"
  install -d -o "$(value PUID)" -g "$(value PGID)" "$S/stack/prowlarr/Definitions"
}
inside() { docker exec prowlarr sh -c 'cd /config/Definitions/Custom && cat json-by-imdb.yml json-by-source.yml' 2> /dev/null; }
outside() { cat "${DEFS[@]}"; }

echo '--- a host that has its own copies of the files and both sources'
new_host
install -d "$S/stack/prowlarr/Definitions/Custom"
for f in "${DEFS[@]}"; do
  { cat "$f"; echo '# the copy'; } > "$S/stack/prowlarr/Definitions/Custom/${f##*/}"
done
if start "$S/before.yml"; then pass 'Prowlarr starts without the mount'; else fail 'Prowlarr starts without the mount'; finish; fi
checks add
if start "$ROOT/docker-compose.yml"; then pass 'Prowlarr starts with the mount over the copies'; else fail 'Prowlarr starts with the mount over the copies'; finish; fi
if [[ "$(inside)" == "$(outside)" ]]; then pass 'it reads the files of the release'; else fail 'it reads the files of the release'; fi
checks answer
if start "$S/before.yml" && [[ "$(inside)" == *'# the copy'* ]]; then pass 'the way back reads the copies again'; else fail 'the way back reads the copies again'; fi
checks answer

echo '--- a new host'
new_host
if start "$ROOT/docker-compose.yml"; then pass 'Prowlarr starts with the mount'; else fail 'Prowlarr starts with the mount'; finish; fi
if docker exec prowlarr touch /config/Definitions/Custom/x 2> /dev/null; then fail 'Prowlarr cannot write into the mount'; else pass 'Prowlarr cannot write into the mount'; fi
if docker exec -u hotio prowlarr touch /config/Definitions/x 2> /dev/null; then pass 'it can write beside it, where it keeps its other definitions'; else fail 'it can write beside it, where it keeps its other definitions'; fi
# A host may get its copies after the release: they lie under the mount and change nothing.
cp "$ROOT/docker-compose.yml" "$S/stack/prowlarr/Definitions/Custom/json-by-imdb.yml"
if [[ "$(inside)" == "$(outside)" ]]; then pass 'a copy that comes later changes nothing'; else fail 'a copy that comes later changes nothing'; fi
checks full

echo '--- the command of docs/setup.md'
checks add
checks placeholder
command="$(sed -n "/^ *sudo docker exec -i prowlarr bash -s -- /,/^ *EOF$/p" "$ROOT/docs/setup.md" | sed -e 's/^  *//' -e 1d -e '$d')"
# answers NAME ADDRESS WANT TEXT: the command prints a line like the pattern WANT.
answers() {
  local got
  got="$(docker exec -i prowlarr bash -s -- "$1" "$2" <<< "$command" 2>&1)"
  # shellcheck disable=SC2053 # WANT is a pattern
  if [[ -n "$got" && "$got" == $3 ]]; then pass "$4"; else fail "$4: $got"; fi
}
answers 'By idd' http://madeupx.example.invalid:8080/ 'no source is called By idd' 'it says so when no source has the name'
answers 'By id' http://madeupx.example.invalid:8080/nothing-here/ '*Unable to connect*' 'it gives the reason when the address is wrong'
answers 'By id' http://madeupx.example.invalid:8080/ 'By id: on' 'it switches a source on at its address'
checks answer
finish
