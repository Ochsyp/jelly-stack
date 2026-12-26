#!/bin/bash

# -------------------------------------------------------
# Community dashboards fetch
#
# Downloads Grafana's community dashboards into
# grafana/provisioning/dashboards/community/, which the repository leaves empty:
# none of them is committed, whatever its licence. Each download must match its
# pinned SHA-256 before it is adjusted for this stack. Needs curl, sha256sum and
# python3. Run it on a new host, after changing a pin, and in CI.
# -------------------------------------------------------

set -euo pipefail

# The repo root, whatever directory this is started from.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/grafana/provisioning/dashboards/community"

# One dashboard per entry: file name, pinned download, SHA-256 of that download,
# the data source input it was exported with, and the rows to drop ("-" for
# none). grafana.com serves fixed revisions; the GitHub URLs name a commit.
# dotdc's Storage row charts Kubernetes persistent volumes, which this stack
# does not have.
DASHBOARDS=(
  "node-exporter-full-1860.json https://raw.githubusercontent.com/rfmoz/grafana-dashboards/fe0e9d48624527c1d7f75448520b9623238d933d/prometheus/node-exporter-full.json 85cddc9981040148a5d8631ee242192239db58f1805f4a14fa06cfff355939c3 - -"
  "cadvisor-exporter-14282.json https://grafana.com/api/dashboards/14282/revisions/1/download 76a85a0b8af8ad71c2269012b79cb71195d6d348397e191033e32035c817d5cd DS_PROMETHEUS -"
  "blackbox-exporter-7587.json https://grafana.com/api/dashboards/7587/revisions/3/download ce403bb878e22dd250775b7aa8521913e6201741177ca954fa7a4fb1dd898fac DS_SIGNCL-PROMETHEUS -"
  "pihole-exporter-10176.json https://raw.githubusercontent.com/eko/pihole-exporter/a2227436755f9301921573518081b196b450d67e/grafana/dashboard.json cd53b70a0f9e9dd02ead0eb232221f28ca2335a479ba4a2d1743f72dfbb95c70 DS_PROMETHEUS -"
  "prometheus-k8s-addons.json https://raw.githubusercontent.com/dotdc/grafana-dashboards-kubernetes/5d34e0f0c85fcbc530b504b3c07013eed6bdc8ba/dashboards/k8s-addons-prometheus.json 96cca49890606598fd8f0b24e05ef5a861f2fe65f896416082ddcfe1051d3e9d - Storage"
)

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Download $2 as $1. Its site can be away for a moment, so it is tried again for about two minutes;
# then one line names it.
download() {
  local file="$1" url="$2" wait site
  for wait in 0 10 30 60; do
    if (( wait )); then
      echo "$file: no download, next try in $wait s" >&2
      sleep "$wait"
    fi
    curl -fsSL --max-time 60 -o "$TMP/$file" "$url" 2> "$TMP/answer" && return
  done
  site="${url#https://}"
  echo "ERROR: could not download $file from ${site%%/*} in four tries. The last answer: $(tail -n 1 "$TMP/answer")" >&2
  return 1
}

# Prepare every dashboard first, so a failed download installs none of them.
for entry in "${DASHBOARDS[@]}"; do
  read -r file url sha256 input rows <<< "$entry"
  download "$file" "$url" || exit 1
  if ! echo "$sha256  $TMP/$file" | sha256sum -c --status; then
    echo "ERROR: $file does not match its pinned SHA-256." >&2
    exit 1
  fi
  # File provisioning resolves no import inputs, so the placeholder becomes the
  # uid of the provisioned Prometheus data source.
  if [[ "$input" != "-" ]]; then
    sed -i "s/\${$input}/prometheus/g" "$TMP/$file"
  fi
  if grep -q '\${DS_' "$TMP/$file"; then
    echo "ERROR: $file still names a data source input." >&2
    exit 1
  fi
  # A dropped row takes the panels below it, up to the next row, along.
  if [[ "$rows" != "-" ]]; then
    python3 -I - "$TMP/$file" "$rows" <<'EOF'
import json
import sys

path, drop = sys.argv[1], set(sys.argv[2].split(","))
with open(path, encoding="utf-8") as f:
    board = json.load(f)
found = {p.get("title") for p in board["panels"] if p.get("type") == "row"} & drop
if found != drop:
    sys.exit(f"ERROR: {path} has no row named {', '.join(sorted(drop - found))}.")
kept, skip = [], False
for panel in board["panels"]:
    if panel.get("type") == "row":
        skip = panel.get("title") in drop
    if not skip:
        kept.append(panel)
board["panels"] = kept
with open(path, "w", encoding="utf-8") as f:
    json.dump(board, f, indent=2, ensure_ascii=False)
    f.write("\n")
EOF
  fi
  python3 -I -m json.tool "$TMP/$file" > /dev/null
done

for entry in "${DASHBOARDS[@]}"; do
  read -r file _ <<< "$entry"
  install -m 0644 "$TMP/$file" "$DEST/$file"
  echo "Installed $DEST/$file."
done
