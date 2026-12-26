#!/bin/bash

# -------------------------------------------------------
# Harnesses inside Debian 12
#
# ci/test runs this inside the pinned debian:12 image, as root, so the host scripts run with the
# Pi's own tools: bookworm's git 2.39.5, the ssh-keygen of OpenSSH 9.2p1 that checks seals, and
# mawk 1.3.4, the awk the Pi runs. ci/lint runs the same harnesses with the runner's gawk, where a
# construct only gawk knows would pass. Every harness runs, also after one failed.
# Exits 1 on a failure.
#
#   bash scripts/ci/debian-harnesses.sh
# -------------------------------------------------------

set -uo pipefail

# 75 (EX_TEMPFAIL) when the tools cannot be installed, mostly for want of a network: the local
# checks name that as skipped, while ci/test fails on any status but 0.
apt-get update -qq &&
  apt-get install -y -qq --no-install-recommends git openssh-client python3 > /dev/null ||
  { echo 'FAIL: apt could not install the tools the harnesses need' >&2; exit 75; }
git --version

# The harnesses would pass on gawk too, so a changed image must not hide that awk is not mawk.
# The output is read whole: head could end awk early, which pipefail would count as a failure.
version="$(awk -W version 2>&1)" || true
version="${version%%$'\n'*}"
echo "awk: $version"
if [[ "$version" != mawk* ]]; then
  echo 'FAIL: awk here is not mawk, the awk the Pi runs' >&2
  exit 1
fi

status=0
# The updater's checks, its preflight and its install, then the other host scripts: the container
# update and the two watchdogs with a harness.
harnesses=(update-release-test preflight-test apply-test update-containers-test mount-watchdog-test
  alert-path-watchdog-test)
for harness in "${harnesses[@]}"; do
  echo "== $harness under $version"
  bash "scripts/ci/$harness.sh" || { echo "FAILED: $harness" >&2; status=1; }
done
# The media search with Debian 12's Python 3.11, the Pi's.
echo "== media-search-test under $(python3 --version)"
python3 scripts/ci/media-search-test.py || { echo "FAILED: media-search-test" >&2; status=1; }
echo "== media-check-test under $(python3 --version)"
python3 scripts/ci/media-check-test.py || { echo "FAILED: media-check-test" >&2; status=1; }
exit "$status"
