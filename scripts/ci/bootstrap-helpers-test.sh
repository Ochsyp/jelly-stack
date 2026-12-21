#!/bin/bash

# -------------------------------------------------------
# Bootstrap helpers harness
#
# Loads docs/bootstrap-helpers.sh, the shell functions the bootstrap runbook uses on the host,
# and runs each one on made-up files and against stubs of sudo, docker, iptables, flock and
# curl. Needs no root, no Docker and no network, so check-local.sh runs it. Exits 1 on a failed
# check.
# -------------------------------------------------------

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPERS="$ROOT/docs/bootstrap-helpers.sh"

SCRATCH="$(mktemp -d)"
# Every file sits directly in the scratch folder, so it goes without a recursive delete.
cleanup() {
  rm -f -- "${SCRATCH:?}"/*
  rmdir -- "$SCRATCH"
}
trap cleanup EXIT

FAILURES=0
TAB=$'\t'

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$(( FAILURES + 1 )); }

# Compare what a helper printed with what it should print, and show both on a mismatch.
expect() {
  local name="$1" got="$2" want="$3"
  if [[ "$got" == "$want" ]]; then
    pass "$name"
  else
    fail "$name"
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | sed 's/^/      /'
  fi
}

# =======================================================
#                       LOADING
# =======================================================

if [[ ! -f "$HELPERS" ]]; then
  fail "docs/bootstrap-helpers.sh exists"
  echo
  echo "1 bootstrap helper check(s) failed."
  exit 1
fi

# Loading only defines functions and two folder names: it prints nothing and runs nothing.
expect "loading prints nothing" "$(bash -c '. "$1" 2>&1' _ "$HELPERS")" ""

# shellcheck source=docs/bootstrap-helpers.sh
. "$HELPERS"

# In C order, so the sort pins it: other locales put G among the lower-case names.
WANT_FUNCS="G acl_values fw_closed grafana_rules held mask mon_url prom_query prom_ready prom_targets snap_targets stale_mounts substance with_host"
expect "it defines the runbook's helpers and no others" \
  "$(bash -c '. "$1"; compgen -A function | LC_ALL=C sort | tr "\n" " "' _ "$HELPERS")" "$WANT_FUNCS "
expect "its work folders" "$WORK $BAK" "$HOME/jelly-bootstrap /root/jelly-bootstrap"

# =======================================================
#                         MASK
# =======================================================
# Each made-up secret must vanish completely; the lines after them must pass unchanged.

mask_case() {
  expect "mask: $1" "$(printf '%s\n' "$2" | mask)" "$3"
}

mask_case "a password in a URL" \
  'url: https://user:Sup3r-s3cret@example.org/path' 'url: https://user:<hidden>@example.org/path'
mask_case "a webhook path" \
  'https://discord.example/api/webhooks/1234567890/AbCdEf-gh_IJ' 'https://discord.example/api/webhooks/<hidden>'
# The next two inputs are built from fragments at run time: whole, a secret scanner would take
# them for a real login and a real token (.gitleaksignore accepts the old whole forms).
CURL_FLAG='-'u
mask_case "curl -u" \
  "curl -fsS $CURL_FLAG admin:pa55""word http://127.0.0.1:3000/api" 'curl -fsS -u admin:<hidden> http://127.0.0.1:3000/api'
mask_case "a Bearer header" \
  'Authorization: Bearer abc.DEF-123_xyz' 'Authorization: Bearer <hidden>'
mask_case "a Basic header" \
  'authorization: basic dXNlcjpwYXNz' 'authorization: basic <hidden>'
mask_case "a token in .env form" \
  'TUNNEL_TOKEN=abcdef0123' 'TUNNEL_TOKEN=<hidden>'
mask_case "a password in YAML form" \
  '      GF_SECURITY_ADMIN_PASSWORD: "hunter2 and more"' '      GF_SECURITY_ADMIN_PASSWORD: <hidden>'
mask_case "an API key" \
  'api_key = s3cret-value' 'api_key = <hidden>'
mask_case "a passkey" \
  'passkey: 9f8e7d' 'passkey: <hidden>'
mask_case "a --token flag" \
  'cloudflared tunnel run --token some-long-value' 'cloudflared tunnel run --token <hidden>'
mask_case "a header value" \
  'headervalue1=Bearer-ish-text' 'headervalue1=<hidden>'
mask_case "a bare tunnel token" \
  'seen eyJhIjoiMTIzNDU2Nzg5MCIsInQiOiJhYmMifQ== here' 'seen <hidden> here'
JWT_PARTS=(eyJhbGciOiJIUzI1NiJ9 eyJzdWIiOiIxMjM0NTY3ODkwIn0 c2lnbmF0dXJlLXBhcnQ)
mask_case "a bare token with dots" \
  "jwt ${JWT_PARTS[0]}.${JWT_PARTS[1]}.${JWT_PARTS[2]} end" 'jwt <hidden> end'
mask_case "a bare 32-hex key" \
  'GET /api/v3/system?x=0123456789abcdef0123456789ABCDEF HTTP/1.1' 'GET /api/v3/system?x=<hidden> HTTP/1.1'

UNCHANGED=(
  'acl localnet src 192.0.2.0/24'
  'image: grafana/grafana:13.2.4'
  'commit 0123456789abcdef0123456789abcdef01234567'
  'Good "git" signature for maintainer with ED25519 key SHA256:AbCdEf'
  'job_name: blackbox-http'
  'http://prometheus:9090/api/v1/query'
  '31 hex: 0123456789abcdef0123456789abcde'
)
for line in "${UNCHANGED[@]}"; do
  expect "mask leaves alone: $line" "$(printf '%s\n' "$line" | mask)" "$line"
done

# =======================================================
#                      ACL_VALUES
# =======================================================

{
  printf '%s\n' \
    '# acl torrent_domains dstdomain .commented.example' \
    'acl torrent_domains dstdomain .a.example \' \
    '    .b.example \' \
    '# a comment inside the continuation' \
    '' \
    '    .c.example # the rest is a comment' \
    'acl other_domains dstdomain .x.example' \
    '  acl torrent_domains dstdomain -i .d.example' \
    'acl torrent_domains dstdomain "/etc/squid/extra-domains.txt"'
  printf 'acl torrent_domains dstdomain .e.example\r\n'
  printf '%s\n' 'http_access deny all'
} > "$SCRATCH/squid.conf"

want=$(printf '%s\n' .a.example .b.example .c.example .d.example '"/etc/squid/extra-domains.txt"' .e.example)
expect "acl_values: continuations, comments, flags, quotes and CRLF, in file order" \
  "$(acl_values torrent_domains "$SCRATCH/squid.conf" 2>&1)" "$want"
expect "acl_values: another ACL" "$(acl_values other_domains "$SCRATCH/squid.conf" 2>&1)" ".x.example"
expect "acl_values: an ACL the file lacks" "$(acl_values missing "$SCRATCH/squid.conf" 2>&1)" ""

printf '%s\n' 'acl open dstdomain .f.example \' > "$SCRATCH/open.conf"
expect "acl_values: an unfinished continuation is reported" \
  "$(acl_values open "$SCRATCH/open.conf" 2>&1 >/dev/null)" "acl_values: unterminated continuation"

# =======================================================
#                PROM_TARGETS, WITH_HOST
# =======================================================

cat > "$SCRATCH/prometheus.yml" <<'EOF'
scrape_configs:
  - job_name: 'blackbox-http'
    metrics_path: /probe
    static_configs:
      - targets:
          - https://a.example/health
          - "http://b.example:8080/x"
          # - http://commented.example
        labels:
          __param_module: http_auth
      - targets:
          - http://c.example
  - job_name: node
    static_configs:
      - targets: ['node-exporter:9100']
  - job_name: "blackbox-icmp"
    file_sd_configs:
      - files: [/etc/prometheus/targets/icmp.yml]
EOF
want=$(printf '%s\n' "blackbox-http${TAB}http_auth${TAB}https://a.example/health" \
  "blackbox-http${TAB}http_auth${TAB}http://b.example:8080/x" "blackbox-http${TAB}-${TAB}http://c.example")
expect "prom_targets: a prometheus.yml" "$(prom_targets "$SCRATCH/prometheus.yml")" "$want"

{
  printf '%s\r\n' '- labels:' '    __param_module: icmp' '  targets:' '    - http://d.example'
  printf '%s\n' '- targets:' '    - https://e.example/x' '  labels:' "    __param_module: 'tcp_connect'"
} > "$SCRATCH/file_sd.yml"
want=$(printf '%s\n' "fs${TAB}icmp${TAB}http://d.example" "fs${TAB}tcp_connect${TAB}https://e.example/x")
expect "prom_targets: a file_sd file, labels before and after, CRLF" \
  "$(prom_targets "$SCRATCH/file_sd.yml" fs)" "$want"

want=$(printf '%s\n' "j${TAB}m${TAB}https://a.example:8443/x?y=1${TAB}a.example" \
  "j${TAB}-${TAB}http://b.example${TAB}b.example" "j${TAB}-${TAB}http://c.example/p#f${TAB}c.example")
expect "with_host" "$(printf '%s\n' "j${TAB}m${TAB}https://a.example:8443/x?y=1" "j${TAB}-${TAB}http://b.example" \
  "j${TAB}-${TAB}http://c.example/p#f" | with_host)" "$want"

# =======================================================
#                     STUBBED HOST
# =======================================================
# sudo runs its command, except test -f and stat, which read made-up files: $SCRATCH/files lists
# the files that exist, $SCRATCH/inodes maps a path to its inode number.

sudo() {
  case "$1" in
    test) [[ "$2" == -f ]] && grep -qxF -- "$3" "$SCRATCH/files" ;;
    stat) awk -v p="${*: -1}" '$1 == p { print $2; found = 1 } END { exit !found }' "$SCRATCH/inodes" ;;
    *) "$@" ;;
  esac
}

# docker ps lists the containers in $SCRATCH/containers ("name pid"); docker inspect prints a
# container's pid, its address on the monitoring network from $SCRATCH/addresses ("name
# network address"), or its binds from $SCRATCH/mounts ("name source destination").
docker() {
  case "$1" in
    ps) awk '{ print $1 }' "$SCRATCH/containers" ;;
    inspect)
      printf '%s\n' "$*" >> "$SCRATCH/docker-args"
      if [[ "$3" == *NetworkSettings.Networks* ]]; then
        awk -v c="$4" -v f="$3" '$1 == c && index(f, "\"" $2 "\"") { print $3 ($4 == "" ? "" : " " $4) }' "$SCRATCH/addresses"
      elif [[ "$3" == *State.Pid* ]]; then
        awk -v c="$4" '$1 == c { print $2 }' "$SCRATCH/containers"
      else
        awk -v c="$4" '$1 == c { print $2, $3 }' "$SCRATCH/mounts"
      fi ;;
  esac
}

printf '%s\n' 'nginx 101' 'squid 202' 'grafana 303' > "$SCRATCH/containers"
printf '%s\n' \
  'nginx /srv/jelly-stack/nginx/nginx.conf /etc/nginx/nginx.conf' \
  'nginx /srv/jelly-stack/nginx/conf.d /etc/nginx/conf.d' \
  'squid /srv/jelly-stack/squid/squid.conf /etc/squid/squid.conf' \
  'grafana /mnt/media/grafana.ini /etc/grafana/grafana.ini' > "$SCRATCH/mounts"
printf '%s\n' /srv/jelly-stack/nginx/nginx.conf /srv/jelly-stack/squid/squid.conf /mnt/media/grafana.ini \
  > "$SCRATCH/files"
printf '%s\n' \
  '/srv/jelly-stack/nginx/nginx.conf 11' '/proc/101/root/etc/nginx/nginx.conf 11' \
  '/srv/jelly-stack/squid/squid.conf 22' '/proc/202/root/etc/squid/squid.conf 21' \
  '/mnt/media/grafana.ini 33' '/proc/303/root/etc/grafana/grafana.ini 34' > "$SCRATCH/inodes"
expect "stale_mounts: only the stack's single-file bind with an old inode" \
  "$(stale_mounts)" "STALE: squid /etc/squid/squid.conf"

printf '%s\n' '/proc/202/root/etc/squid/squid.conf 22' >> "$SCRATCH/inodes"
sed -i '/^\/proc\/202\/root\/etc\/squid\/squid.conf 21$/d' "$SCRATCH/inodes"
expect "stale_mounts: nothing when every container sees the current file" "$(stale_mounts)" ""

# iptables -S DOCKER-USER prints $SCRATCH/rules.
iptables() { cat "$SCRATCH/rules"; }

printf '%s\n' '-N DOCKER-USER' '-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN' \
  '-A DOCKER-USER -s 192.0.2.0/24 -j DROP' '-A DOCKER-USER -s 198.51.100.0/24 -j DROP' \
  '-A DOCKER-USER -s 203.0.113.0/24 -j DROP' > "$SCRATCH/rules"
out=$(fw_closed); rc=$?
expect "fw_closed: three catch-all DROPs" "$out rc=$rc" "DOCKER-USER: closed rc=0"

printf '%s\n' '-N DOCKER-USER' '-A DOCKER-USER -s 192.0.2.0/24 -j DROP' \
  '-A DOCKER-USER -s 198.51.100.0/24 -d 192.0.2.1/32 -j DROP' '-A DOCKER-USER -s 203.0.113.0/24 -j DROP' \
  > "$SCRATCH/rules"
out=$(fw_closed); rc=$?
expect "fw_closed: a narrower DROP is no catch-all" "$out rc=$rc" \
  "OPEN: DOCKER-USER has 2 catch-all DROP rules, not 3 rc=1"

: > "$SCRATCH/rules"
out=$(fw_closed); rc=$?
expect "fw_closed: an empty chain" "$out rc=$rc" "OPEN: DOCKER-USER has 0 catch-all DROP rules, not 3 rc=1"

# flock -n succeeds unless $SCRATCH/lock-held exists.
flock() { [[ ! -e "$SCRATCH/lock-held" ]]; }

: > "$SCRATCH/lock-held"
out=$(held); rc=$?
expect "held: the docker lock is held" "$out rc=$rc" " rc=0"
rm -f -- "$SCRATCH/lock-held"
out=$(held); rc=$?
expect "held: the docker lock is free" "$out rc=$rc" "STOP: the docker lock is not held rc=1"

# curl prints $SCRATCH/curl-out, or fails when $SCRATCH/curl-fail exists; it logs its last URL.
curl() {
  printf '%s\n' "$*" > "$SCRATCH/curl-args"
  [[ ! -e "$SCRATCH/curl-fail" ]] || return 22
  cat "$SCRATCH/curl-out"
}

# Neither Grafana nor Prometheus publishes a port, so the helpers read them at their address on
# the monitoring network, as host/alert-path-watchdog.sh does, and never at 127.0.0.1.
NO_ADDRESS=': no address on jelly-stack_monitoring (not running, or docker inspect failed)'
printf '%s\n' 'grafana jelly-stack_monitoring 192.0.2.30' 'grafana jelly-stack_proxy_lan 192.0.2.99' \
  'prometheus jelly-stack_monitoring 192.0.2.40' > "$SCRATCH/addresses"
out=$(mon_url prometheus 9090 2>&1); rc=$?
expect "mon_url: the container's address on the monitoring network" "$out rc=$rc" "http://192.0.2.40:9090 rc=0"
out=$(mon_url grafana 3000 2>&1); rc=$?
expect "mon_url: not its address on another network" "$out rc=$rc" "http://192.0.2.30:3000 rc=0"
out=$(mon_url loki 3100 2>/dev/null); rc=$?
expect "mon_url: no address prints no URL" "$out rc=$rc" " rc=1"
expect "mon_url: no address is said on stderr" "$(mon_url loki 3100 2>&1 >/dev/null)" "loki$NO_ADDRESS"
# An empty address, a stopped container's, can also come as these words, from a newer Docker.
printf '%s\n' 'loki jelly-stack_monitoring invalid IP' > "$SCRATCH/addresses"
out=$(mon_url loki 3100 2>&1); rc=$?
expect "mon_url: a stopped container has no address" "$out rc=$rc" "loki$NO_ADDRESS rc=1"

printf '%s\n' '# HELP grafana_alerting_rule_group_rules The number of rules.' \
  'grafana_alerting_rule_group_rules{rule_group="1;jelly-stack",state="active"} 20' \
  'grafana_alerting_rule_group_rules{rule_group="1;jelly-stack",state="paused"} 8' \
  'grafana_alerting_rule_group_rules_other 99' > "$SCRATCH/curl-out"
printf '%s\n' 'grafana jelly-stack_monitoring 192.0.2.30' 'grafana jelly-stack_proxy_lan 192.0.2.99' \
  > "$SCRATCH/addresses"
: > "$SCRATCH/docker-args"
out=$(grafana_rules); rc=$?
expect "grafana_rules: the sum over the rule groups" "$out rc=$rc" "28 rc=0"
expect "grafana_rules: /metrics at Grafana's address on the monitoring network" \
  "$(cat "$SCRATCH/curl-args")" "-fsS -m 10 http://192.0.2.30:3000/metrics"
expect "grafana_rules: the address comes from docker inspect of grafana" \
  "$(grep -c 'jelly-stack_monitoring.* grafana$' "$SCRATCH/docker-args")" "1"

: > "$SCRATCH/curl-fail"
out=$(grafana_rules); rc=$?
expect "grafana_rules: no /metrics" "$out rc=$rc" "no /metrics: count the rules in the UI rc=1"
rm -f -- "$SCRATCH/curl-fail"

: > "$SCRATCH/addresses"
rm -f -- "$SCRATCH/curl-args"
out=$(grafana_rules 2>&1); rc=$?
expect "grafana_rules: no address on the monitoring network" "$out rc=$rc" \
  "grafana$NO_ADDRESS
no /metrics: count the rules in the UI rc=1"
expect "grafana_rules: no address, no curl" "$([[ -e "$SCRATCH/curl-args" ]] && echo called)" ""

# prom_ready: sleep moves the clock instead of waiting, and counts its calls. At the third
# call it runs the case's late_start, which stands for a container that comes up late.
READY='Prometheus Server is Ready.'
sleep() {
  SECONDS=$(( SECONDS + $1 ))
  echo "$1" >> "$SCRATCH/sleeps"
  if (( $(wc -l < "$SCRATCH/sleeps") == 3 )); then late_start; fi
}
late_start() { :; }
ready_case() {
  : > "$SCRATCH/sleeps"
  rm -f -- "$SCRATCH/curl-args"
  out=$(prom_ready 2>&1); rc=$?
  waits=$(wc -l < "$SCRATCH/sleeps" | tr -d ' ')
}
printf '%s\n' "$READY" > "$SCRATCH/curl-out"

printf '%s\n' 'prometheus jelly-stack_monitoring 192.0.2.40' > "$SCRATCH/addresses"
ready_case
expect "prom_ready: answers at once" "$out rc=$rc waits=$waits" "$READY rc=0 waits=0"
expect "prom_ready: asks /-/ready at Prometheus' address" "$(cat "$SCRATCH/curl-args")" \
  "-fs -m 5 http://192.0.2.40:9090/-/ready"

: > "$SCRATCH/curl-fail"
late_start() {
  rm -f -- "$SCRATCH/curl-fail"
  printf '%s\n' 'prometheus jelly-stack_monitoring 192.0.2.41' > "$SCRATCH/addresses"
}
ready_case
expect "prom_ready: answers late" "$out rc=$rc waits=$waits" "$READY rc=0 waits=3"
expect "prom_ready: looks the address up on every try" "$(cat "$SCRATCH/curl-args")" \
  "-fs -m 5 http://192.0.2.41:9090/-/ready"

late_start() { :; }
: > "$SCRATCH/curl-fail"
ready_case
expect "prom_ready: never answers" "$out rc=$rc waits=$waits" \
  "STOP: Prometheus was not ready within 5 minutes (http://192.0.2.41:9090) rc=1 waits=60"
rm -f -- "$SCRATCH/curl-fail"

: > "$SCRATCH/addresses"
ready_case
expect "prom_ready: never has an address" "$out rc=$rc waits=$waits" \
  "STOP: Prometheus was not ready within 5 minutes (prometheus$NO_ADDRESS) rc=1 waits=60"
expect "prom_ready: no address, no curl" "$([[ -e "$SCRATCH/curl-args" ]] && echo called)" ""

for helper in snap_targets "prom_query up"; do
  # shellcheck disable=SC2086 # the helper and its argument
  out=$($helper 2>&1); rc=$?
  expect "$helper: no address on the monitoring network" "$out rc=$rc" "prometheus$NO_ADDRESS rc=1"
  expect "$helper: no address, no curl" "$([[ -e "$SCRATCH/curl-args" ]] && echo called)" ""
done

printf '%s\n' 'prometheus jelly-stack_monitoring 192.0.2.40' > "$SCRATCH/addresses"
if command -v python3 >/dev/null 2>&1; then
  cat > "$SCRATCH/curl-out" <<'EOF'
{"status":"success","data":{"activeTargets":[
 {"labels":{"job":"blackbox-http","instance":"https://b.example"},"scrapeUrl":"http://blackbox:9115/probe?module=http_2xx&target=https%3A%2F%2Fb.example","health":"up"},
 {"labels":{"job":"node","instance":"node-exporter:9100"},"scrapeUrl":"http://node-exporter:9100/metrics","health":"up"},
 {"labels":{"job":"blackbox-icmp","instance":"a.example"},"scrapeUrl":"http://blackbox:9115/probe?target=a.example","health":"down"}]}}
EOF
  want=$(printf '%s\n' "blackbox-http http_2xx https://b.example up" "blackbox-icmp - a.example down")
  expect "snap_targets: the blackbox targets, sorted" "$(snap_targets | tr -d '\r')" "$want"
  expect "snap_targets: asks at Prometheus' address" "$(cat "$SCRATCH/curl-args")" \
    "-fsS http://192.0.2.40:9090/api/v1/targets?state=active"

  cat > "$SCRATCH/curl-out" <<'EOF'
{"status":"success","data":{"resultType":"vector","result":[
 {"metric":{"job":"node","instance":"n:9100"},"value":[1700000000,"1"]},
 {"metric":{},"value":[1700000000,"28"]}]}}
EOF
  want=$(printf '%s\n' "instance=n:9100 job=node 1" " 28")
  expect "prom_query: labels, then the value" "$(prom_query 'up{job="node"}' | tr -d '\r')" "$want"
  expect "prom_query: the query is sent URL-encoded" "$(cat "$SCRATCH/curl-args")" \
    "-fsS --get --data-urlencode query=up{job=\"node\"} http://192.0.2.40:9090/api/v1/query"
else
  echo "SKIP  snap_targets and prom_query: no python3"
fi

# =======================================================
#                     G, SUBSTANCE
# =======================================================

# G runs git as the stack folder's owner; stat and id name the owner and the caller.
out=$(
  stat() { echo root; }
  id() { echo owner; }
  sudo() { echo "sudo $*"; }
  G status
)
expect "G: the sudo call names the owner" "$out" "sudo -u root git -C /srv/jelly-stack status"
out=$(
  stat() { echo owner; }
  id() { echo owner; }
  sudo() { echo "sudo $*"; }
  git() { echo "git $*"; }
  G status
)
expect "G: directly when the caller owns the stack" "$out" "git -C /srv/jelly-stack status"

# G stands in for the checkout: it records its arguments and diffs the host's file against the
# release's, the way `git diff -R` in the checkout shows the host's lines as '-'.
printf '%s\n' '# a comment' 'keep=1' 'old=1' '' > "$SCRATCH/release.conf"
printf '%s\n' '# a changed comment' 'keep=1' 'new=1' '   ' > "$SCRATCH/host.conf"
out=$(
  G() {
    printf '%s\n' "$*" > "$SCRATCH/g-args"
    git diff --no-index -U0 -- "$SCRATCH/host.conf" "$SCRATCH/release.conf"
  }
  substance squid/squid.conf
)
expect "substance: only changed lines that are not comments or blank" "$out" "$(printf '%s\n' '-new=1' '+old=1')"
expect "substance: the diff it asks for" "$(cat "$SCRATCH/g-args")" "diff -R -U0 -- squid/squid.conf"

echo
if (( FAILURES )); then
  echo "$FAILURES bootstrap helper check(s) failed."
  exit 1
fi
echo 'All bootstrap helper checks passed.'
