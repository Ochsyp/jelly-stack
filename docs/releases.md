# Releases and the updater

The host installs only releases the owner sealed. This page says what that means, what the host
checks, and how to see what it does. It grows with the updater: this version of
`host/update-release.sh` checks releases, tests them against the host and reports what it would
install; installing comes in a later version.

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

Root runs git in `/srv/jelly-stack`, so root must own that folder and its `.git`, and no one
else may write `.git` or its config: git refuses a checkout another user owns, and a config
someone else wrote could make root run a program. The updater stops with an `[ERROR]` when
either holds. It also ignores the caller's `PATH`, `GIT_*`, TLS and proxy variables, and pins
the config keys that would start a program. Text taken from the repository, such as a refused
seal's message, reaches the log as one line of printable ASCII.

## What gets installed

- The newest sealed release above the installed one, in the same major version. Releases in
  between are skipped.
- A newer major is only reported, as a `[WARN]` that turns into an `[ERROR]` from the seventh
  night. A major needs manual steps.
- A release with no seal, or a seal with no release, is a `[WARN]` for two nights, then an
  `[ERROR]`. Seal it, or skip it.
- `/etc/jelly-stack/hold` stops everything; from the seventh night it is an `[ERROR]`, so a freeze
  cannot stay quiet.
- `/etc/jelly-stack/skip` lists releases to pass over, one `jelly-stack vX.Y.Z` per line; a `#`
  starts a comment, on its own line or after the words. A line that names no release, such as
  `jelly-stack 1.1.0`, is an `[ERROR]` and holds everything like the hold file until it is
  fixed.
- `/var/lib/jelly-stack/failed` lists releases that failed to install; they are never retried
  until their line is deleted.
- A release whose seal fails a check is an `[ERROR]` that stops the run, every night, and no
  release below it is checked meanwhile. Find out who made it, then add it to the skip list.

To stop a release you have not sealed, do not seal it, and within two nights add it to the skip
list. Its notice ends there, or once a newer release is installed. Never move or delete a seal:
the host stops on a moved tag it has seen. If `seen-tags` is lost, the next run checks the
installed release again and writes its tags back.

## The preflight

Before a release counts as ready, the host tests it on a scratch copy while the stack keeps
running. The nightly run does this for the release it chose; a major, a held or a skipped release
gets no preflight. There are three outcomes:

| Outcome | Means | You see |
|---|---|---|
| Passed | The release fits this host | The completion line says `vX.Y.Z ready` |
| Refused | The release or the host has a problem | One `[ERROR]` per problem, which pages |
| Waiting | The host is busy or Docker does not answer | A `[WARN]`; after two nights the stale alert pages |

A refused or waiting release is not put on the failed list. It is tested again each night, so
fixing the host is all you need to do.

The checks, in order. The file and host checks all run, so one night shows every problem. The
Compose and config checks run only when those pass.

1. The release extracts whole, with no symlink or submodule.
2. Every `.sh` file passes `bash -n`.
3. cron would read its file in `host/cron.d` and find every script it names.
4. `systemd-analyze verify` accepts the units.
5. `.env` has every key of the release's `.env.example` and points `DOCKERCONFDIR` at the stack
   folder. An empty value only warns. Messages name keys, never values.
6. Each host-only file exists: a tracked `X.example` outside `host/` stands for a file `X`, unless
   the release tracks `X` itself.
7. Each path in `host/required-paths` exists.
8. At least 2 GiB are free on the stack's disk and 5 GiB on Docker's.
9. Compose is 2.8.0 or later, and python3 is there.
10. The installed updater is the installed release's copy.
11. HEAD is the recorded commit.
12. No tracked file was changed on the host.
13. The release adds no file the host already has; that file stays untouched.
14. No file the release deletes is one it now ignores, since the install would delete the host's
    copy. Move such a file by hand first.
15. Compose loads the release with the real `.env`.
16. Compose loads the installed files, which a rollback needs.
17. Every host path a service mounts exists on the host or in the release.
18. Every service that reaches the media disk has the empty read-only mask over the backup image.
19. to 24. `nginx -t`, `squid -k parse`, `promtool check config`, Loki's `-verify-config`,
    blackbox's `--config.check` and Promtail's `-dry-run` accept the release's configs. A service
    whose main config is not in the release is refused, because the tool would read the default
    in its image.

At the bootstrap nothing is installed yet, so checks 10 to 14 and 16 are skipped.

The config checks run in throwaway containers named `jsu-check-*`, from the images the stack runs.
They have no network, get the configs read-only, write nothing to Docker's log, and are removed
afterwards, also after a timeout or a stop signal. Only an image whose name the release changed
is pulled. No script from the release runs: check 18 uses the installed release's checker, and
only the bootstrap uses the release's own.

The run waits instead of refusing when a container that Squid or nginx names is stopped, or Docker
cannot say whether it runs, when a changed image cannot be pulled, when Docker or a check does not
answer, or when a signal, such as a restart of Docker, ends a check. All pulls of one run
share a limit of 15 minutes.

Tool messages can quote domains or `.env` values, so they never reach the log or Discord. They go
to `/var/lib/jelly-stack/preflight-detail`, which only root reads.

## Commands

| Command | Does |
|---|---|
| `sudo /usr/local/lib/jelly-stack/update-release.sh --check` | The nightly check, by hand |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --preflight vX.Y.Z` | Test a sealed release against this host; installs nothing. Exit 0 passed, 1 refused, 75 waiting |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --status` | What is installed, held, skipped or failed, and the last preflight; changes nothing |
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
| `/srv/jelly-stack/.git` | The checkout the updater reads; root's alone |
| `/var/lib/jelly-stack/jelly-stack.state` | The installed version and commit |
| `/var/lib/jelly-stack/seen-tags` | Every verified tag and the object it names |
| `/var/lib/jelly-stack/notices` | The night each open warning was first raised |
| `/var/lib/jelly-stack/failed`, `history` | Failed installs, and every record and install |
| `/var/lib/jelly-stack/preflight-result` | The last preflight: version, outcome and time; `unfinished` while one runs or after one stopped |
| `/var/lib/jelly-stack/preflight-detail` | The last preflight's problems and tool output; root only |
| `/var/log/update-release.log` | The log |

## Logs and alerts

The log goes to Loki as `job="jelly-stack-cron", script="update-release"`. Every `[ERROR]` pages
through `jelly-stack-cron-error`. A night without network is a `[WARN]`, but a changed host key,
a refused deploy key or a stale ref lock in the checkout is an `[ERROR]` at once. When git fails
with a message the updater does not know, it knocks on GitHub's port (22 over SSH, 443 over
HTTPS) and sends nothing. No answer counts as a night without network. An answer means git fails
while the network works: a `[WARN]` on the first night, an `[ERROR]` from the second.
`jelly-stack-release-check-stale` warns when no check has completed for 50 hours, two nights, so
one night lost to the network does not page.
