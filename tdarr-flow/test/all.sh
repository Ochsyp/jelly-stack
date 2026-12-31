#!/usr/bin/env bash
# Every test:  WORK=FOLDER TDARR_NODE=FOLDER bash all.sh
#   WORK         a folder for the made-up films and the results, 10 GB free. It may be new
#   TDARR_NODE   the folder of an installed Tdarr node: its blocks and its ffmpeg are used
#   NO_CARD=1    leaves out what needs a graphics card
# Two at the same time: some cases watch the clock and fail on a computer that is too busy.
: "${WORK:?a folder for the films and results}" "${TDARR_NODE:?the folder of an installed Tdarr node}"
mkdir -p "$WORK/results" || exit 1; WORK=$(cd "$WORK" && pwd); TDARR_NODE=$(cd "$TDARR_NODE" && pwd); export WORK TDARR_NODE O="$WORK/results"
cd "$(dirname "$0")" || exit 1
[ -e "$WORK/films-made" ] || { bash films.sh "$WORK/h/src" > "$O/films" 2>&1 && touch "$WORK/films-made"; } || { echo "The films could not be made, see $O/films"; exit 1; }
printf '%s\n' "0 node 0-rules.cjs" "9 node 9-mp4.cjs" "10 node 10-public.cjs" "4 node 4-again.cjs" "1 node 1-settings.cjs" "5f node 5-faults.cjs" "5k node 5-kills.cjs" "3 node 3-films.cjs cpu" "8 node 8-addresses.cjs" "b node byhand.cjs .." "6 node 6-review.cjs" "7 bash 7-saving/all.sh" "2 node 2-matrix.cjs" \
  | xargs -P 2 -I{} bash -c 'set -- $1; n=$1; shift; "$@" > "$O/$n" 2>&1; echo $? > "$O/$n.code"' _ {}
all=0
for f in "$O"/*.code; do n=${f%.code}; bad=$(grep -c -E '^ *BAD|BAD:' "$n"); [ "$bad" = 0 ] && [ "$(cat "$f")" = 0 ] || all=1; echo "$(basename "$n"): $(wc -l < "$n") lines, $bad bad, ended with $(cat "$f"). $(tail -n 1 "$n" | cut -c1-120)"; done
exit $all
