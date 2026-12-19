# Security policy

This is a single-maintainer repository. It holds the configuration of a media stack on one
Raspberry Pi; the host installs only releases the maintainer has sealed.

<!-- standard:begin reporting -->
## Reporting a vulnerability

Report a vulnerability through GitHub's private vulnerability reporting: the **Security** tab,
then **Report a vulnerability**. Do not open a public issue.
<!-- standard:end reporting -->

## Trust model

The host installs a release only when the maintainer has sealed it. The seal is an annotated
tag `seal/vX.Y.Z` with the message `jelly-stack vX.Y.Z`, on the commit of the release `vX.Y.Z`,
signed with the maintainer's offline SSH key.

The host checks the seal with `git verify-tag` against `/etc/jelly-stack/allowed_signers`, a
file only root writes and never takes from the repository. It also checks that:

- the seal and `vX.Y.Z` name the same commit, and this commit is on `main`;
- its `VERSION` matches;
- no tag it has seen has moved;
- the version is newer.

A stolen GitHub token or session can publish a release but cannot seal it, so the host never
installs that release. [docs/releases.md](docs/releases.md) has the details.

Until the repository is public and its config sets `SEAL=yes`, the hooks refuse every push of a
seal tag, so no new release reaches the host (CONTRIBUTING.md, Release contract).

<!-- standard:begin sealed-releases -->
## Sealed releases

The maintainer seals each release of this repository, and the maintainer's own hosts install a
release only when it is sealed. Anyone else downloads and installs a release without a seal: the
seal guards the maintainer's hosts and is no condition for using the software.

A seal is an annotated tag `seal/vX.Y.Z` on the commit of the published release `vX.Y.Z`. Its
message is `<repository> vX.Y.Z`, and it is signed with the maintainer's offline SSH key.

The maintainer seals after the publish, with a seal tool that first checks the release:

- it is published and immutable, neither a draft nor a pre-release;
- GitHub Actions drafted it;
- its commit is on `main`, and its `verify` run is green;
- `SEAL=yes` is set once in `.github/standard.conf` at that commit. The tool refuses a release
  made before the repository set `SEAL=yes`.

Each of the maintainer's hosts checks the seal with `git verify-tag` against its own root-owned
list of allowed signers. It also checks:

- the seal's message;
- that the seal and `vX.Y.Z` name the same commit, and that this commit is on `main`;
- that no tag it has seen has moved;
- that the version is newer.

It needs no GitHub token for any of these checks and calls no API.

A host that runs a release pinned in its own files may instead have the seal verified on the
reviewed change that moves the pin, before the pin moves. The Release contract in
`CONTRIBUTING.md` then says how.

How the seal protects the hosts:

- A stolen GitHub token or session can publish a release but cannot seal it, so none of the
  maintainer's hosts installs that release.
- A seal never moves and is never deleted. A tag ruleset on GitHub refuses to delete or move any
  `seal/*` tag, for every login, and the maintainer's regular audit checks that it is in place.
- A release that the maintainer's hosts must not install stays unsealed, or is held on them as
  the Release contract in `CONTRIBUTING.md` says.
<!-- standard:end sealed-releases -->

## Known exposure

The repository is public and holds no secret; the trust stays with the seal. The host can read
it over HTTPS and needs no key. A host that still reads it over SSH holds a read-only deploy key
for this one repository, which exposes nothing a public clone does not. Delete that key on GitHub
once the host reads over HTTPS ([docs/releases.md](docs/releases.md), "Switching the host to
HTTPS"), and at once if the host or its image is lost.

## Data that stays private

- Live values exist only on the host: `.env`, the tunnel credentials, TLS keys and each
  app's own configuration and database. `.gitignore` excludes all of them;
  `.env.example` lists the variable names.
- `examples/` holds sanitised seed configs. Never copy a live host config over them:
  the apps write API keys and session cookies back into their files.
- If a secret is ever committed, rotate it first: the Cloudflare tunnel token, the Jellyfin
  API key, the Pi-hole password or the Discord webhook. Then remove it from history, since
  deleting the file leaves it in earlier commits.

## What this repository's own checks cover

- `ci/test` checks nginx, Squid, Prometheus, blackbox_exporter, Loki, Promtail and Grafana
  provisioning, plus the PromQL and LogQL inside the alert rules. Those tools run at image tags
  bumped by hand to match the Pi; Compose and systemd-analyze are the runner's own.
- `scripts/check-consistency.sh` checks the cron jobs in `host/cron.d/` for the form cron reads.
  It also checks that every script they or a unit run is tracked with its executable bit.
  `host/fstab.example` is not checked.
- `scripts/ci/update-release-test.sh` runs the release updater against a throwaway repository
  with test keys. A good seal passes. Unsigned, foreign, renamed, moved or misplaced tags are
  refused, also when the caller's environment or the checkout's config names another verifier.
  CI runs it on the runner and inside Debian 12, for the git and ssh-keygen the Pi runs; a stub
  stands in for the ssh client. The updater itself checks each release's cron file before it
  installs it, as `scripts/check-consistency.sh` does here.
- `scripts/check-consistency.sh` also checks that every updater option and every
  `/etc/jelly-stack` and `/var/lib/jelly-stack` file the docs name exists in the updater.
  `scripts/ci/bootstrap-helpers-test.sh` tests the bootstrap's helpers, including the one that
  hides secrets in what the owner copies out of the host.

<!-- standard:begin automated-checks -->
## Automated checks

- **Secret scan.** The `secret-scan` workflow runs gitleaks and this repository's rule packs over
  the commits of each pull request and each push to `main`. It scans the whole history every
  Monday and when run by hand.
  - Gitleaks (MIT) is pinned by version and SHA-256, and always runs with its default rules.
  - Positive controls run first, so a scanner that finds nothing fails.
  - Findings are redacted.
  - GitHub's secret scanning and push protection are on as well.
  - GitHub turns the Monday run off after 60 days without activity in this repository; the
    maintainer's audit, below, reports it.
- **Hooks.** The hooks in `.githooks/` check every commit and push on the maintainer's machine.
  They check content, path names, messages, ref names and identities against the rule packs and
  a denylist that never leaves that machine.
- **Audit.** The maintainer regularly audits every repository of the standard on GitHub, and
  checks what reached it, pull request texts and release notes included.
- **CI and releases.** The `ci` workflow runs the tests and checks the standard's copies, the
  privacy rules over the tree, the version, the changelog and the pull request. Unless
  `.github/standard.conf` sets `RELEASE_KIND=legacy`, the `release` workflow builds, attests and
  drafts each release, and verifies it once it is published.
- **Dependencies.** Dependabot watches the ecosystems in `.github/dependabot.yml`, with security
  updates on.

If a secret is ever committed, rotate it first, then remove it from the history.
<!-- standard:end automated-checks -->
