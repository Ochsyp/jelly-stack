# Contributing

Every change reaches `main` through a pull request, so that it is reviewed before it is merged.
This holds for the maintainer too.

## Workflow

1. Start from an up-to-date `main` and create a branch for the change:
   - `phase/<n>-<slug>` for a phase of the redesign, for example `phase/3-dead-man-and-backup-guards`;
   - `fix/<slug>`, `feat/<slug>`, `docs/<slug>` or `chore/<slug>` for anything else.
2. Commit on that branch. Commit messages follow
   [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/), for example
   `fix: alert when a data mount is missing`.
3. Add an entry for the change under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md), on the
   same branch. Under `### Migration`, name every step the host needs before or after the
   install: a new `.env` key, a new host-only file, a step by hand. The preflight refuses a
   release whose host files or `.env` keys are missing, so a new one must be named there. A
   change that needs a step by hand, migrates data or removes what the host relies on makes the
   next release a major, and its Migration notes are required.
4. Run `bash scripts/check-local.sh`. It runs every check that needs no container;
   `.github/workflows/validate.yml` runs the rest in CI (nginx, Squid, Promtail, blackbox,
   LogQL, systemd and a Grafana provisioning smoke test).
5. Push the branch and open a pull request against `main`. CI and the secret scan run on it.
6. Start the next phase only after the pull request is reviewed and merged. Its branch starts from
   the updated `main`.

One pull request holds one phase or one change.

## Releasing

A merge changes nothing on the host. The host installs only releases the maintainer sealed, and
joins once, through the bootstrap in [docs/bootstrap.md](docs/bootstrap.md).
[docs/releases.md](docs/releases.md) gives every step with its checks:

1. A session opens the release pull request `chore/release-X.Y.Z`: `VERSION` and the dated
   CHANGELOG section. The maintainer reviews and squash-merges it.
2. The maintainer publishes the release `vX.Y.Z` on that merge commit, checks it, and seals it by
   hand from their own clone: the annotated tag `seal/vX.Y.Z`, signed with the offline release
   key, with the message `jelly-stack vX.Y.Z`.
3. The host installs a patch or minor release at night by itself. A major waits until the
   maintainer has read its Migration notes and runs `--apply`.

Never delete a published release, and never move or delete a seal. Sessions prepare release pull
requests; they never create a tag or a seal, and never publish, edit or delete a release.

## What stays out of the repository

Keep the stack's domain names, the subtitle, indexer and tracker sites, secrets, addresses and
disk IDs out of the repository. They belong in `.env` or in the host-only files the README lists,
each of which has a committed `.example`. The only sites the Squid list examples name are the
neutral samples `indexers.prowlarr.com` and `.opensubtitles.com`.

Commit no third-party file, whatever its licence. Download it on the host instead, pinned to a
version and checked against a SHA-256 sum, as `scripts/fetch-community-dashboards.sh` does for
Grafana's community dashboards.

## Guard rails

`main` is never committed to or pushed to directly. Two git hooks in `.githooks` enforce this on
each clone, whatever GitHub enforces:

- `pre-commit` refuses a commit while `main` or `master` is checked out;
- `pre-push` refuses a push to `main` or `master`.

Turn them on once after cloning:

```text
git config core.hooksPath .githooks
```

Do not bypass them with `--no-verify`. After a pull request is merged, bring the local `main` up
to date with `git switch main` and `git pull --ff-only`.
