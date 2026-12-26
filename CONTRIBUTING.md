# Contributing

jelly-stack is the configuration of a media stack on one Raspberry Pi, with its host scripts and
checks. One maintainer runs it.

<!-- standard:begin workflow -->
## Workflow

Every change reaches `main` through a pull request that the maintainer reviews and merges. This
holds for the maintainer too.

1. Branch from an up-to-date `main`: `fix/`, `feat/`, `docs/` or `chore/` plus a short slug.
2. Write commit messages and the pull request title as Conventional Commits (`feat:`, `fix:`,
   `docs:`, `chore:`, `ci:`, `test:`, `refactor:`).
3. Add a line under `## [Unreleased]` in `CHANGELOG.md`. Three kinds of pull request add none
   there:

   | Pull request | Where its change is listed |
   |---|---|
   | a release, `chore/release-X.Y.Z` | it moves the lines into the new version |
   | the fix of a draft release, `fix/release-X.Y.Z-<slug>` | its line goes into that version's section |
   | a Dependabot update | the next release pull request sums it up |

4. Run the checks in Checks below, and fix what they find.
5. Push the branch and open a pull request against `main`. Before every `gh pr create` and
   `gh pr edit`, run `.github/standard/bin/pr-text` on the title and the body. It refuses
   denylist terms and rule pack hits, and never prints them.

One pull request holds one change.

The maintainer works on this repository only on a machine with the maintainer's git
configuration, never in a hosted environment such as a codespace or a cloud workspace. Guard rails
below says what that configuration does, and what any other clone of this repository needs, such
as one made from a local path.

An outside contributor's pull request is reviewed in the browser and through CI. Hooks run from
the checked-out tree with the maintainer's credentials, even during a fetch, so:

- never check out a fork's pull request branch in a clone with the hooks on;
- clone a fork only with `git clone <fork URL>` or `gh repo clone <fork> <folder> --no-upstream`,
  into a scratch folder, and never add a remote for this repository there.
<!-- standard:end workflow -->

### What the host needs from a change

A merge changes nothing on the host: it installs only sealed releases (Release contract below).
So say in the `CHANGELOG.md` entry what the host needs:

| The change | What it needs |
|---|---|
| adds an `.env` key or a host-only file | a line under `### Migration`. The preflight, the host's test of a release, refuses one whose files or keys are missing |
| needs a step by hand, removes what the host relies on, or migrates data so that the installed release cannot run on it any more | Migration notes; it makes the next release a major |
| migrates data that the installed release still runs on | a minor at least. The notes name the copy taken before it, and say what a way back does |

### Branch names

A phase of a larger plan may use a branch `phase/<n>-<slug>`, such as
`phase/3-dead-man-and-backup-guards`; the hooks accept any branch name but `main` and `master`.

### Pinned images

`docker-compose.yml` pins four images by version and digest.

**cAdvisor and Alloy:** Dependabot proposes a newer version once a week. CI starts both from the new
image. It checks the cAdvisor metrics that the alerts and dashboards read, and that Alloy sends
made-up lines to Loki with the right level and without their secrets. Read the image's release notes
before you merge.

**youtube-manager and its token provider:** a pull request moves them, on the maintainer's machine,
only to a youtube-manager release that is sealed:

1. Write the image line of the release's notes into both services. Take the provider's image from
   `compose.example.yaml` at that release.
2. Run the check with your own file that lists the release key, never one from a repository:

   ```sh
   bash scripts/check-image-pin.sh ALLOWED_SIGNERS
   ```

   It ends with `The pin is good:` and the image. Put its output into the pull request.
3. Read the notes of every release since the pinned one. A step on the host, or a database that the
   pinned release cannot run on any more, makes the next release a major. A database that only
   gains columns, and that the pinned release still runs on, makes it a minor.

CI checks only the form of the pin, because it has no trusted copy of the key. It also starts the
three containers from the pinned images.

<!-- standard:begin guard-rails -->
## Guard rails

GitHub's ruleset on `main` blocks direct pushes, force pushes and its deletion, and the merge
of a pull request whose `all-passed` or `scan` check failed.

The hooks in `.githooks/` guard every commit and push. They refuse:

- **`pre-commit`**, and `pre-merge-commit` for a merge:
  - a commit while `main` or `master` is checked out;
  - a changed copy of the standard, or a staged file above `MAX_BLOB_KB`;
  - staged content, path names, author or committer that hold a denylist term or a rule pack hit.
- **`commit-msg`:** such a term or hit in the message.
- **`pre-push`:**
  - a push to `main` or `master`;
  - every tag push except a `v*` tag under `RELEASE_KIND=legacy`;
  - a branch or tag name with a term or hit;
  - a term or hit in what the pushed commits bring in, which covers rebase, cherry-pick and `am`
    too;
  - a line that the branch adds to `CHANGELOG.md` in a form CI would refuse. A branch without its
    line still goes through, and CI asks for it;
  - under `DOC_CHECK=fail`, a `doc-check` finding that the pushed branch brings;
  - what this repository's own `ci/pre-push` refuses, where there is one.

Two sources say what is private:

- **The denylists** hold names that must never be committed. They never leave the maintainer's
  machine.
- **The rule packs** in `.githooks/rules/` hold patterns: private addresses, local host names,
  MAC addresses, home paths and e-mail addresses. Disk and VM identifiers count where the config
  turns on their packs.

A refusal names the file, the line and the kind of finding, never the value.

The maintainer's git configuration turns the hooks on and loads the denylists for every clone of
this repository's GitHub URL. In any other clone of this repository, such as one made from a
local path, the hooks are off. Turn them on once, right after cloning:

```sh
git config core.hooksPath .githooks
```

Without the maintainer's configuration they may find no denylist; then they say so and run only
the rule packs. Never use `--no-verify`.
<!-- standard:end guard-rails -->

<!-- standard:begin standard -->
## The repository standard

Some files here are copies from repo-standard, the standard that these repositories share:

- the files that `.github/standard/MANIFEST` lists;
- each block between `standard:begin` and `standard:end` markers, such as this one.

Never edit them here. A change to them takes this way:

```mermaid
flowchart LR
  A["Change merged<br>in repo-standard"] --> B["Release vX.Y.Z<br>published"]
  B --> C["Sync: a pull request<br>from chore/standard-X.Y.Z"]
  C --> D["CI checks the copies<br>against the MANIFEST"]
  D --> E["Maintainer reviews<br>and merges"]
```

1. The change is merged in repo-standard, which publishes it in a release `vX.Y.Z`.
2. The maintainer makes a branch `chore/standard-X.Y.Z` from an up-to-date `main`. A sync writes
   that release's copies and blocks into it, for one pull request.
3. CI fails when a copy or block differs from the MANIFEST, or changes on a branch other than
   `chore/standard-*`.
4. The maintainer reviews and merges the pull request.

Some changes need a branch of their own kind:

| A pull request that | comes from |
|---|---|
| switches `VISIBILITY` or `SEAL`, or moves off `RELEASE_KIND=legacy` | a `chore/standard-*` branch, since it changes blocks or copies |
| loosens a check by rule 10 in `.github/standard/README.md`, such as a switch to `RELEASE_KIND=legacy` | a `chore/privacy-*` branch, in a pull request of its own |

`.github/standard/README.md`, Sync, gives the order of the steps when `VISIBILITY` switches.
<!-- standard:end standard -->

## Checks

Run these before every push, from the top of the repository:

```sh
bash scripts/check-local.sh
sh .github/standard/bin/standard-check --local &&
  sh .githooks/privacy-scan --tracked &&
  git tag -l 'v*' | bash .github/standard/bin/release-meta check
```

`scripts/check-local.sh` runs every check that needs no CI runner:

- shell syntax, ShellCheck, yamllint, JSON and cross-file consistency;
- that the updater takes each option the docs give it, and that a host script names each file under
  `/etc/jelly-stack` and `/var/lib/jelly-stack` that the docs name;
- the firewall, updater, preflight, install, guards, container update, image pin, mount watchdog,
  alert path watchdog, image download and check-local skip harnesses;
- Compose, promtool, Loki and actionlint, where they are on PATH;
- with podman or Docker, the host scripts' harnesses once more in `ci/test`'s pinned Debian 12
  image, with mawk, the Pi's awk. The first run pulls that image.

A tool or image that is missing here is skipped and named in its Skipped line. CI sets
`REQUIRE_TOOLS`, so there a missing ShellCheck or yamllint fails.

CI runs three stages of this repository's own, beside the standard's checks:

- **`ci/lint`** runs `scripts/check-local.sh` twice, in the runner's locale and under
  en_US.UTF-8, with the standard's pinned ShellCheck and a pinned yamllint.
- **`ci/test`** checks every config the Pi loads with the tool that consumes it: Compose, the
  image-backup mask, promtool, LogQL, blackbox_exporter, Loki, Alloy, nginx, Squid and
  systemd-analyze. Then it runs:
  - promtool's unit tests of the daily check and the failed-sends panel
    (`scripts/ci/heartbeat-test.yml`);
  - the Grafana provisioning smoke test;
  - inside Debian 12, the harnesses of the host scripts that use awk, with mawk, the awk the Pi
    runs.

  Alloy runs from the image `docker-compose.yml` pins, the others at versions bumped by hand to
  match the Pi, each with its digest; Compose and systemd-analyze are the runner's own.
- **`ci/system`** runs the preflight, the mount watchdog and the container update on real Docker
  as root, in the runner's locale and under en_US.UTF-8, on amd64. It also starts youtube-manager,
  its worker and the token provider from their pinned images, cAdvisor, whose metrics it checks, and
  Alloy, whose lines it compares with `scripts/ci/alloy-lines.py`. Real traffic goes through the
  firewall's rules, and what they must stop is tried too.

  Jellyfin moves from root to a normal user and back, as [docs/setup.md](docs/setup.md#jellyfins-user)
  says. Prowlarr runs with the files of `indexer-definitions/` against made-up sources
  (`scripts/ci/indexer-definitions-fake.py`).

`ci/test` and `ci/system` first pull every image their tests need (`scripts/ci/pull-images.sh`):
from Google's public mirror of Docker Hub, then from Docker Hub, with four tries over some minutes.
If an image cannot be had, the stage ends there with one line that names it. Start the job again
later.

`ci/test` and `ci/system` install files as root and start containers, so they refuse to run
outside GitHub Actions. All three also run every Monday (`CI_WEEKLY=yes`).

## Test data

Every value in a test or an example is synthetic:

- addresses in the documentation ranges `192.0.2.0/24`, `198.51.100.0/24` and `203.0.113.0/24`;
  the firewall harness gives each of the stack's three networks one of them;
- the internet in the firewall harness from `233.252.0.0/24` (MCAST-TEST-NET), apart from the
  networks' ranges;
- in the firewall's test on real Docker, the internet from `198.51.100.0/24`, and one computed
  private address for a device at home, because a rule must match it;
- host names under `example.invalid`;
- the test keys and tokens that the harnesses make at run time.

The config enables the `base` rule pack. Its one exemption is the stack's own Docker network
addresses, in the three files that define them: `docker-compose.yml`, `.env.example` and
`squid/squid.conf`. They are design values of the stack, the same on every host. Its accepted
findings cover only old commits: test fixtures with private addresses, and placeholder host names in
the first commit's examples.

## What stays out of the repository

Keep the stack's domain names, the subtitle, indexer and tracker sites, secrets, addresses and
disk IDs out of the repository. They belong in `.env` or in the host-only files of
[docs/setup.md, The files to fill in](docs/setup.md#the-files-to-fill-in), each of which has a
committed `.example`. The only sites the Squid list examples name are the neutral samples `indexers.prowlarr.com` and `.opensubtitles.com`.

Commit no third-party file, whatever its licence. Download it on the host instead, pinned to a
version and checked against a SHA-256 sum, as `scripts/fetch-community-dashboards.sh` does for
Grafana's community dashboards.

<!-- standard:begin releasing -->
## Releasing

GitHub Actions builds each release, and only the maintainer publishes it, in the browser, then
seals it. `SECURITY.md`, Sealed releases, says what the seal is for.

```mermaid
flowchart TD
  A["Pull request chore/release-X.Y.Z<br>with release-prepare's changes"] --> B["Maintainer reviews<br>and squash-merges it"]
  B --> C["release workflow: checks, build,<br>draft release vX.Y.Z"]
  C --> D{"Is the draft right?"}
  D -->|no| E["Fix pull request<br>fix/release-X.Y.Z-slug, rerun"]
  E --> C
  D -->|yes| F["Maintainer publishes it;<br>GitHub creates the tag"]
  F --> G["verify job checks<br>the published release"]
  G --> H["Maintainer seals it:<br>tag seal/vX.Y.Z"]
```

1. On a branch `chore/release-X.Y.Z` from an up-to-date `main`, run
   `.github/standard/bin/release-prepare X.Y.Z`. It writes `VERSION`, the `VERSION_COPY` files
   and the `CHANGELOG.md` section with its links. It prints the pull request's body, which names
   the dependency updates since the last release. Commit, push and open the pull request with
   that body. CI checks the version, the date and the links.

   For a zip, tar or stack release, the dry run of the `release` workflow builds it twice and
   compares the builds. It runs on every pull request that touches the release files:
   `VERSION`, `.gitattributes`, the config, the `release` and `image` workflows,
   `.github/standard/bin/release-*`, the `lib.bash` and `conf` they use, or `ci/release-*`.
2. The maintainer reviews and squash-merges it. The push to `main` that changes `VERSION` runs
   the `release` workflow on that commit:
   - the checks of `ci`;
   - the build;
   - an attestation, in a public repository;
   - a draft release `vX.Y.Z` of that commit.
3. The maintainer checks the draft: notes, assets, target commit, image digest. For a zip, tar or
   stack release, `gh release download` puts the draft's assets into a folder `DIR`. Then
   `.github/standard/bin/release-build --compare DIR`, run at the target commit, compares them
   with a local build, file by file. Then the maintainer clicks **Publish release**, and GitHub
   creates the tag and the immutable release. The `verify` job then checks the published release,
   and the maintainer looks for it to pass.
4. Then the maintainer seals the release with the seal tool, from its install folder. The tool
   comes from a published release of repo-standard, never from a clone:
   - On Linux, in a terminal of the desktop session, run
     `./release-seal check --repo OWNER/NAME --version X.Y.Z`. Read what it prints: each check
     the tool ran, the release's commit and pull request, and the commits since the last seal.
     Then run the same line with `seal` in place of `check`, and type the passphrase of the
     offline signing key into the tool's passphrase prompt.
   - On Windows, double-click this repository's seal shortcut and check the same in the dialog.
     Click **Seal** and type the passphrase there.

   The tool pushes the annotated, SSH-signed tag `seal/vX.Y.Z` on the release's commit, from a
   mirror of its own; `pre-push` refuses `refs/tags/seal/*` from every clone.
5. To fix a draft, merge a pull request from `fix/release-X.Y.Z-<slug>`; its `CHANGELOG.md` line
   goes into `## [X.Y.Z]`. Then run the `release` workflow on `main` (Actions, release, Run
   workflow). Merge nothing else until the draft is published: CI says so on every pull request
   while a release waits.
6. Never delete a published release, and never move or delete a seal: a host stops on a seal
   that moved.
   - A tag ruleset enforces it: target tags, `refs/tags/seal/*`, the rules deletion and update,
     no bypass. It leaves creating a seal open. The maintainer sets it once, when the repository
     starts to seal.
   - To stop a release before its seal, leave it unsealed and tick **Set as a pre-release**, so
     the maintainer's regular audit stops asking for its seal. Then ship X.Y.Z+1.
   - To stop a sealed release, use the hold that the Release contract names, and ship X.Y.Z+1.
   - For a container image, the pre-release tick also moves `latest` back.

No one creates a release tag or a seal by hand, and no script or automation publishes a release,
or edits or deletes a published one.
<!-- standard:end releasing -->

## Release contract

A release is the tag `vX.Y.Z` on its commit on `main`. The `release` workflow also builds the
archive `jelly-stack-X.Y.Z.tar.gz`, which holds `VERSION`; the host does not read it.

The host installs a release only when the maintainer has sealed it: the annotated tag
`seal/vX.Y.Z`, signed with the offline release key, with the message `jelly-stack vX.Y.Z`
(SECURITY.md, Sealed releases). [docs/releases.md](docs/releases.md) gives the host's side and
[docs/release-checks.md](docs/release-checks.md) every check.

- **Every night** the host checks for a new sealed release. Its first one was
  [recorded by hand](docs/repair.md#recording-a-release-by-hand).
- **A patch or minor release** it installs by itself.
- **A major** waits until the maintainer has read its Migration notes and runs `--apply`.

**The hold.** Two files on the host keep the nightly run off a release; `--apply` goes past both.
[Stopping a release](docs/releases.md#stopping-a-release) says which fits when.

- A line `jelly-stack vX.Y.Z` in `/etc/jelly-stack/skip` keeps it off that release.
- The file `/etc/jelly-stack/hold` stops its installs until it is removed.
