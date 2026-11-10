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
   same branch. Name every step the host needs: a new `.env` key, a host-only file, a container
   to recreate.
4. Run `bash scripts/check-local.sh`. It runs every check that needs no container;
   `.github/workflows/validate.yml` runs the rest in CI (nginx, Squid, Promtail, blackbox,
   LogQL, systemd and a Grafana provisioning smoke test).
5. Push the branch and open a pull request against `main`. CI and the secret scan run on it.
6. Start the next phase only after the pull request is reviewed and merged. Its branch starts from
   the updated `main`.

One pull request holds one phase or one change.

## Deploying

Nothing deploys automatically. After a merge, bring `/srv/jelly-stack` on the host to the merged
`main` and follow the deploy steps in the pull request and its changelog entry.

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
