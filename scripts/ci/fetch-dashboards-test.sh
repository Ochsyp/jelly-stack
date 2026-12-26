#!/bin/bash
# Test of the downloads in scripts/fetch-community-dashboards.sh, without a network: stubs stand in
# for curl, sha256sum and sleep. Usage: bash scripts/ci/fetch-dashboards-test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$(mktemp -d)" && [[ -d "$S" ]] || { echo 'FAIL  setup: mktemp -d made no scratch folder'; exit 1; }
trap 'rm -rf -- "$S"' EXIT
FAILURES=0

export STUBS="$S"
mkdir -p "$S/bin" "$S/repo/scripts" "$S/repo/grafana/provisioning/dashboards/community"
cp "$ROOT/scripts/fetch-community-dashboards.sh" "$S/repo/scripts/"
# $S/refuse holds how many downloads are refused before they work.
cat > "$S/bin/curl" <<'EOS'
#!/bin/bash
echo "${*: -1}" >> "$STUBS/asked"
left="$(cat "$STUBS/refuse")"
if (( left > 0 )); then
  echo $(( left - 1 )) > "$STUBS/refuse"
  echo 'curl: (22) The requested URL returned error: 503' >&2
  exit 22
fi
while (( $# )); do [[ "$1" != -o ]] || out="$2"; shift; done
echo '{"panels": [{"type": "row", "title": "Storage"}, {"type": "row", "title": "Kept"}]}' > "$out"
EOS
printf '#!/bin/bash\ncat > /dev/null\n[[ ! -e "%s/wrong-sum" ]]\n' "$S" > "$S/bin/sha256sum"
printf '#!/bin/bash\necho "$1" >> "%s/sleeps"\n' "$S" > "$S/bin/sleep"
chmod +x "$S"/bin/*

is() { [[ "$2" == "$3" ]] && echo "PASS  $1" || { echo "FAIL  $1: got '$2', expected '$3'"; FAILURES=$(( FAILURES + 1 )); }; }
run() {
  rm -f -- "$S/asked" "$S/sleeps" "$S"/repo/grafana/provisioning/dashboards/community/*.json
  echo "$1" > "$S/refuse"
  OUT="$(PATH="$S/bin:$PATH" bash "$S/repo/scripts/fetch-community-dashboards.sh" 2>&1)"; RC=$?
}
installed() { find "$S/repo/grafana/provisioning/dashboards/community" -name '*.json' | wc -l; }
sleeps() { paste -sd' ' "$S/sleeps" 2> /dev/null; }

run 0
is 'every download works at once' "$RC $(installed) $(sleeps)" '0 5 '
run 3
is 'a site that answers 503 three times is asked again' "$RC $(installed) $(sleeps)" '0 5 10 30 60'
run 99
is 'a site that stays away: four tries, nothing installed' "$RC $(installed) $(wc -l < "$S/asked")" '1 0 4'
is 'the last line names the dashboard, its site and the answer' "$(tail -n 1 <<< "$OUT")" \
  'ERROR: could not download node-exporter-full-1860.json from raw.githubusercontent.com in four tries. The last answer: curl: (22) The requested URL returned error: 503'
: > "$S/wrong-sum"
run 0
is 'a wrong SHA-256 is refused at once, not tried again' "$RC $(installed) $(wc -l < "$S/asked") $(sleeps)" '1 0 1 '

echo
if (( FAILURES )); then echo "$FAILURES dashboard download check(s) failed."; exit 1; fi
echo 'All dashboard download checks passed.'
