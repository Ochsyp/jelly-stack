# shellcheck shell=bash
# -------------------------------------------------------
# Bootstrap helpers
#
# Shell functions that docs/bootstrap.md uses on the host. Load them in bash from the verified
# staging clone, never from a copy pasted into the terminal:
#   . <staging clone>/docs/bootstrap-helpers.sh
# Loading only defines the functions and two folder names; nothing runs. They read the host and
# change nothing. scripts/ci/bootstrap-helpers-test.sh tests each one on made-up files.
# -------------------------------------------------------

# shellcheck disable=SC2034  # used by the runbook's commands, not here
WORK="$HOME/jelly-bootstrap"   # work files; no secrets
# shellcheck disable=SC2034
BAK=/root/jelly-bootstrap      # root-only backups; they hold secrets and never leave the host

# git as the owner of /srv/jelly-stack, from any directory; paths are relative to the stack.
G() {
  local owner; owner=$(stat -c %U /srv/jelly-stack)
  if [ "$owner" = "$(id -un)" ]; then git -C /srv/jelly-stack "$@"
  else sudo -u "$owner" git -C /srv/jelly-stack "$@"; fi
}

# Changed lines that are not comments or blank: '-' lines are the host's, '+' lines are the
# release's.
substance() {
  G diff -R -U0 -- "$@" | grep -E '^[-+]' | grep -vE '^(---|\+\+\+) ' | grep -vE '^[-+][[:space:]]*(#|$)'
}

# Hides secrets in anything piped through it: URL passwords, webhook paths, the rest of a line
# after a token, password or key name or a --token style flag, and anything shaped like this
# stack's secrets (a tunnel token starts with eyJ; the arr and Jellyfin API keys are 32 hex
# digits). The Bearer and Basic rule must run before the key-name rule.
mask() {
  sed -E -e 's#(hooks/)[^[:space:]"]+#\1<hidden>#g' \
    -e 's#(://[^/:@[:space:]]*:)[^/[:space:]]+@#\1<hidden>@#g' \
    -e 's#(-u[[:space:]]+[^:[:space:]]+:)[^[:space:]]+#\1<hidden>#g' \
    -e 's#((Bearer|Basic)[[:space:]]+)[^[:space:]",;]+#\1<hidden>#Ig' \
    -e 's#((token|password|passwd|passkey|secret|api[_-]?key|private[_-]?key|headervalue[0-9]*)[^[:space:]=:"]*"?[[:space:]]*[:=][[:space:]]*)[^[:space:]].*#\1<hidden>#I' \
    -e 's#(-(token|password|passwd|secret|api-?key)[^[:alnum:]_<-]+)[^[:space:]].*#\1<hidden>#I' \
    -e 's#eyJ[[:alnum:]_+/=.-]{16,}#<hidden>#g' \
    -e 's#\<[[:xdigit:]]{32}\>#<hidden>#g'
}

# held: succeeds while some process holds the docker lock; says STOP otherwise.
held() {
  if sudo flock -n /var/lock/jelly-stack-docker.lock true; then echo 'STOP: the docker lock is not held'; return 1; fi
}

# fw_closed: DOCKER-USER holds the firewall's three catch-all DROP rules, one per container
# subnet, each with no other match; prints OPEN otherwise.
fw_closed() {
  local n; n=$(sudo iptables -S DOCKER-USER | grep -cE -- '^-A DOCKER-USER -s [0-9./]+ -j DROP$')
  if [ "$n" = 3 ]; then echo 'DOCKER-USER: closed'; else echo "OPEN: DOCKER-USER has $n catch-all DROP rules, not 3"; return 1; fi
}

# acl_values NAME FILE: the values of every `acl NAME <type> ...` line of a squid.conf, one per
# line, in file order, read the way Squid 6 reads them: leading blanks dropped, comment and
# empty lines skipped even inside a continuation, a line ending in a backslash joined to the
# next one, -flags skipped, and a word that starts with # ending the line.
acl_values() {
  awk -v name="$1" '
    { sub(/\r.*$/, ""); sub(/^[ \t]+/, "") }
    /^#/ || $0 == "" { next }
    { line = buf $0; buf = "" }
    line ~ /\\$/ { buf = substr(line, 1, length(line) - 1); next }
    { n = split(line, f, /[ \t]+/)
      if (f[1] == "acl" && f[2] == name)
        for (j = 4; j <= n && f[j] !~ /^#/; j++) if (f[j] != "" && f[j] !~ /^-/) print f[j] }
    END { if (buf != "") print "acl_values: unterminated continuation" > "/dev/stderr" }' "$2"
}

# prom_targets FILE [JOB]: one line per URL target of a prometheus.yml or file_sd file:
# job<TAB>module label of its group, or -<TAB>url. JOB names the job of a file_sd file.
prom_targets() {
  awk -v job="${2:-}" -v sq="'" '
    function flush(  k) { for (k = 1; k <= n; k++) print job "\t" (mod == "" ? "-" : mod) "\t" u[k]; n = 0; mod = "" }
    function value(s) { sub(/^[^:]*:[ \t]*/, "", s); gsub("[\"" sq " \t]", "", s); return s }
    { sub(/\r$/, "") }
    /^[ \t]*#/ { next }
    /^[ \t]*-[ \t]*job_name:/ { flush(); job = value($0); next }
    /^[ \t]*-[ \t]*(targets|labels):/ { flush() }
    /^[ \t]*[a-z_]+_configs:/ { flush() }
    /__param_module:/ { mod = value($0) }
    $0 ~ "^[ \t]*-[ \t]*[\"" sq "]?https?://" { url = $0
      sub("^[ \t]*-[ \t]*[\"" sq "]?", "", url); sub("[\"" sq "]?[ \t]*$", "", url); u[++n] = url }
    END { flush() }' "$1"
}

# with_host: appends the URL's host to job<TAB>module<TAB>url lines as a fourth field.
with_host() { awk -F'\t' -v OFS='\t' '{ h = $3; sub(/^[a-z]+:\/\//, "", h); sub(/[\/:?#].*$/, "", h); print $0, h }'; }

# mon_url CONTAINER PORT: http://<address>:PORT, the container's address on the monitoring network,
# as host/alert-path-watchdog.sh finds it. That network is internal, so a published port would
# never answer on the host. Without an address it says so on stderr and fails.
mon_url() {
  local ip
  ip=$(sudo docker inspect -f '{{with index .NetworkSettings.Networks "jelly-stack_monitoring"}}{{.IPAddress}}{{end}}' "$1" 2>/dev/null)
  case "$ip" in
    [0-9]*) echo "http://$ip:$2" ;;
    *) echo "$1: no address on jelly-stack_monitoring (not running, or docker inspect failed)" >&2; return 1 ;;
  esac
}

# prom_ready: waits up to 5 minutes until Prometheus is ready and prints its answer; says STOP
# otherwise. It looks the address up on every try, since a recreated container can get another.
prom_ready() {
  local end=$((SECONDS + 300)) url answer
  while :; do
    if url=$(mon_url prometheus 9090 2>&1) && answer=$(curl -fs -m 5 "$url/-/ready"); then
      printf '%s\n' "$answer"; return 0
    fi
    [ "$SECONDS" -lt "$end" ] || break
    sleep 5
  done
  echo "STOP: Prometheus was not ready within 5 minutes ($url)"; return 1
}

# snap_targets: the live blackbox targets, as job module instance health.
snap_targets() {
  local url; url=$(mon_url prometheus 9090) || return 1
  curl -fsS "$url/api/v1/targets?state=active" | python3 -I -c '
import json, sys, urllib.parse as up
for t in json.load(sys.stdin)["data"]["activeTargets"]:
    job = t["labels"].get("job", "")
    if job.startswith("blackbox-"):
        q = up.parse_qs(up.urlsplit(t["scrapeUrl"]).query)
        print(job, q.get("module", ["-"])[0], t["labels"]["instance"], t["health"])' | sort
}

# prom_query PROMQL: one line per result, labels then value.
prom_query() {
  local url; url=$(mon_url prometheus 9090) || return 1
  curl -fsS --get --data-urlencode "query=$1" "$url/api/v1/query" | python3 -I -c '
import json, sys
for r in json.load(sys.stdin)["data"]["result"]:
    print(" ".join(k + "=" + v for k, v in sorted(r["metric"].items())), r["value"][1])'
}

# grafana_rules: the number of alert rules Grafana has scheduled, from its own /metrics, which
# nginx hides.
grafana_rules() {
  local url m
  url=$(mon_url grafana 3000) && m=$(curl -fsS -m 10 "$url/metrics") || { echo 'no /metrics: count the rules in the UI'; return 1; }
  printf '%s\n' "$m" | awk '/^grafana_alerting_rule_group_rules[{ ]/ { s += $NF } END { print s + 0 }'
}

# stale_mounts: each running container whose single-file bind from /srv/jelly-stack no longer
# shows the file on disk. Prints nothing when every container sees the current files.
stale_mounts() {
  local c pid
  for c in $(sudo docker ps --format '{{.Names}}'); do
    pid=$(sudo docker inspect -f '{{.State.Pid}}' "$c")
    sudo docker inspect -f '{{range .Mounts}}{{if eq .Type "bind"}}{{.Source}} {{.Destination}}{{println}}{{end}}{{end}}' "$c" |
    while read -r src dst; do
      case "$src" in /srv/jelly-stack/*) ;; *) continue ;; esac
      sudo test -f "$src" || continue
      [ "$(sudo stat -L -c %i "/proc/$pid/root$dst")" = "$(sudo stat -L -c %i "$src")" ] || echo "STALE: $c $dst"
    done
  done
}
