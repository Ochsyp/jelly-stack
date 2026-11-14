# Releases and the updater

The host installs only releases the owner sealed. This page says what that means, what the host
checks, and how to see what it does. It grows with the updater: this version of
`host/update-release.sh` checks releases and reports what it would install; installing comes in
a later version.

## How a release reaches the host

1. A release pull request `chore/release-X.Y.Z` sets `VERSION` and the CHANGELOG section. The
   owner merges it.
2. The owner publishes the release on GitHub, on that merge commit. GitHub then creates the tag
   `vX.Y.Z`.
3. The owner seals it: an annotated tag `seal/vX.Y.Z` on the same commit, signed with the offline
   release key, with the message `jelly-stack vX.Y.Z`.
4. At 04:57 the host's updater finds the newest sealed release and checks it.

## What the host checks

The host trusts one file, `/etc/jelly-stack/allowed_signers`: one line, the principal
`maintainer` and the public half of the release key. Root owns it, and the updater never takes it
from the repository. A release counts only when:

- `seal/vX.Y.Z` is an annotated tag whose header names `seal/vX.Y.Z` and a commit;
- its message is `jelly-stack vX.Y.Z`, so a seal for another repository never counts;
- `git verify-tag` finds a good signature by the key `allowed_signers` lists for `maintainer`;
- `vX.Y.Z` and the seal name the same commit, that commit is on `main`, and its `VERSION` says
  `X.Y.Z`;
- no tag the host saw before has moved or gone; such a change stops the run with an `[ERROR]`.

The updater fetches into a scratch namespace, `refs/jsu/`, without `+` or `--force`, and makes
the two tags real tags only after every check passed. It reads the repository from
`/etc/jelly-stack/remote`: GitHub over SSH with this host's read-only deploy key
(`/etc/jelly-stack/deploy_key`) and the pinned host key (`/etc/jelly-stack/known_hosts`), or
HTTPS once the repository is public. It uses no GitHub API and no token, so "Set as a
pre-release" on GitHub is invisible to the host.

## What gets installed

- The newest sealed release above the installed one, in the same major version. Releases in
  between are skipped.
- A newer major is only reported, as a `[WARN]` that turns into an `[ERROR]` from the seventh
  night. A major needs manual steps.
- A release with no seal, or a seal with no release, is a `[WARN]` for two nights, then an
  `[ERROR]`. Seal it, or skip it.
- `/etc/jelly-stack/hold` stops everything; from the seventh night it is an `[ERROR]`, so a freeze
  cannot stay quiet.
- `/etc/jelly-stack/skip` lists releases to pass over, one `jelly-stack vX.Y.Z` per line.
- `/var/lib/jelly-stack/failed` lists releases that failed to install; they are never retried
  until their line is deleted.

To stop a release you have not sealed, do not seal it, and within two nights add it to the skip
list or seal a fixed patch release. Never move or delete a seal: the host stops on a moved tag
it has seen.

## Commands

| Command | Does |
|---|---|
| `sudo /usr/local/lib/jelly-stack/update-release.sh --check` | The nightly check, by hand |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --status` | What is installed, held, skipped or failed; changes nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z` | The bootstrap's last step: check the seal and record the version |

cron runs the installed copy, never the one in the stack folder, so a release cannot change the
code that checks it.

## Files on the host

| Path | What it holds |
|---|---|
| `/etc/jelly-stack/allowed_signers` | The trust anchor |
| `/etc/jelly-stack/remote` | The repository's address |
| `/etc/jelly-stack/deploy_key`, `known_hosts` | Read access over SSH, and GitHub's host key |
| `/etc/jelly-stack/hold`, `skip` | The owner's controls |
| `/var/lib/jelly-stack/jelly-stack.state` | The installed version and commit |
| `/var/lib/jelly-stack/seen-tags` | Every verified tag and the object it names |
| `/var/lib/jelly-stack/notices` | The night each open warning was first raised |
| `/var/lib/jelly-stack/failed`, `history` | Failed installs, and every record and install |
| `/var/log/update-release.log` | The log |

## Logs and alerts

The log goes to Loki as `job="jelly-stack-cron", script="update-release"`. Every `[ERROR]` pages
through `jelly-stack-cron-error`. `jelly-stack-release-check-stale` warns when no check has
completed for 50 hours, two nights, so one night lost to the network does not page.
