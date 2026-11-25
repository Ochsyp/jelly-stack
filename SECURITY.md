# Security policy

This is a single-maintainer repository.

## Reporting a problem

Report a vulnerability privately with **Report a vulnerability** on the repository's
Security tab, not in an issue. Never paste tokens, keys or logs that contain them into
issues, pull requests or commits.

## Secrets

- Live values exist only on the host: `.env`, the tunnel credentials, TLS keys and each
  app's own configuration and database. `.gitignore` excludes all of them;
  `.env.example` lists the variable names.
- `examples/` holds sanitised seed configs. Never copy a live host config over them:
  the apps write API keys and session cookies back into their files.
- If a secret is ever committed, rotate it first (Cloudflare tunnel token, Jellyfin
  API key, Pi-hole password, Discord webhook), then remove it from history: deleting
  the file leaves it in earlier commits.

## Sealed releases

The host installs a release only when the maintainer has sealed it: an annotated tag
`seal/vX.Y.Z` with the message `jelly-stack vX.Y.Z`, signed with the maintainer's offline SSH
key, on the commit of the release `vX.Y.Z`. The host checks the seal with `git verify-tag`
against `/etc/jelly-stack/allowed_signers`, a file only root writes and never takes from the
repository. It also checks that the seal and `vX.Y.Z` name the same commit, that this commit is
on `main`, that its `VERSION` matches, that no tag it has seen has moved, and that the version
is newer. A stolen GitHub token or session can publish a release but cannot seal it, so the host
never installs that release. [docs/releases.md](docs/releases.md) has the details.

While the repository is private, the host reads it over SSH with a deploy key that reads this
one repository and cannot push. The repository holds no secret, and the trust stays with the
seal, so a leaked deploy key exposes only what a public repository would. If the host or its
image is lost, delete the deploy key on GitHub. The key goes away once the repository is public.

## Automated checks

- gitleaks scans the commits each push and pull request adds, and the whole history every
  week (`.github/workflows/secret-scan.yml`). GitHub pauses the weekly run after 60 days
  without activity; re-enable it under Actions.
- `.github/workflows/validate.yml` checks nginx, Squid, Prometheus, blackbox_exporter,
  Loki, Promtail and Grafana provisioning, plus the PromQL and LogQL inside the alert
  rules, with those tools at image tags bumped by hand to match the Pi. Compose and
  systemd-analyze are the runner's own. `scripts/check-consistency.sh` checks the cron jobs
  in `host/cron.d/` for the form cron reads, and that every script they or a unit run is
  tracked with its executable bit; `host/fstab.example` is not checked.
- `scripts/ci/update-release-test.sh` runs the release updater against a throwaway repository
  with test keys: a good seal passes, and unsigned, foreign, renamed, moved or misplaced tags are
  refused, also when the caller's environment or the checkout's config names another verifier.
  CI runs it on the runner and inside Debian 12, for the git and ssh-keygen the Pi runs; a stub
  stands in for the ssh client. The updater itself checks each release's cron file before it
  installs it, as `scripts/check-consistency.sh` does here.
- `scripts/check-consistency.sh` also checks that every updater option and every
  `/etc/jelly-stack` and `/var/lib/jelly-stack` file the docs name exists in the updater.
  `scripts/ci/bootstrap-helpers-test.sh` tests the bootstrap's helpers, including the one that
  hides secrets in what the owner copies out of the host.
- Dependabot keeps the pinned GitHub Actions up to date.
