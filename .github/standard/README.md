# The repository standard

This folder, the hooks in `.githooks/`, the workflows, the pull request template and the blocks
between `standard:begin` and `standard:end` markers are copies from repo-standard. Never edit
them here: `standard-check` fails on any byte, mode or block that differs from the `MANIFEST`,
and the next sync would undo the change. Change the standard in repo-standard, release it, and
sync.

- `MANIFEST` names the release the copies come from, and the blob id and mode of each copy and
  block.
- `bin/` holds the tools that the hooks, CI and the release workflow run.
- `tests/` holds their bats suites and the `lib.bash` they share.
- `actions.allow` lists the actions the standard's workflows may use.

## Sync

`tools/sync` of repo-standard runs from a clone at a published release. It writes that release's
copies and blocks into this repository's worktree, on a branch `chore/standard-X.Y.Z` that the
maintainer makes from an up-to-date `main` first. It prints the pull request text. That pull
request changes nothing else, except the config when it switches `VISIBILITY` or `SEAL` or moves
off `RELEASE_KIND=legacy`.

A first adoption runs `tools/sync --init`; repo-standard's `CONTRIBUTING.md`, Adopting a
repository, lists every step and the GitHub settings.

A private repository goes public in this order:

1. A pull request sets `VISIBILITY=public`, and a sync writes the public block texts into it.
2. The maintainer switches the repository to public on GitHub, and turns on the security settings
   and the ruleset that those texts promise.
3. A new commit on that branch reruns its checks. A rerun from the Actions page keeps the old
   private flag.
4. That pull request merges before anything else. Until it does, `main` says private while GitHub
   says public, and both CI on `main` and the maintainer's audit fail.

## Test

```sh
PATH=$(.github/standard/bin/install-tools bats):$PATH &&
  bats .github/standard/tests/
```

`install-tools` installs the pinned bats and prints its folder, which the first line puts on
`PATH`; when it fails, no test runs with another bats.

In Git Bash on Windows, run the suites one file at a time, and leave `lint.bats` to Linux. CI runs
them in the job `standard`.
`lint.bats` uses the ShellCheck on `PATH`, and notes when it is not the version CI runs. On Linux
x86_64, `install-tools bats shellcheck` in the first line puts that version on `PATH` as well.

`lint.bats` also holds every image in `ci/`, `.github/` and a root `Dockerfile` to its sha256
digest; a `FROM` line may name `scratch` or an earlier stage.

## Rules

The rules that the copies hold this repository to. Tools and their error messages point here.

### The config

`.github/standard.conf` is data: only `bin/conf` reads it, and nothing sources it.

- Each line is `KEY=value`, and `#` starts a comment line.
- A key appears once, unless it repeats by design: `PRIVACY_ALLOW`, `PRIVACY_HISTORY_ACCEPT` and
  `VERSION_COPY`.
- `templates/standard.conf` in repo-standard lists every key with its default. Without a
  `PRIVACY_RULES` line, the `base` pack runs.
- `ROLE` is `consumer`, the default, or `source`, which only repo-standard has.
- A profile is the group of a `MANIFEST` entry: `all`, `release`, `mit`, `public`, `private` or
  `seal`. Every repository gets `all` and `release`; the config selects the others from
  `LICENSE`, `VISIBILITY` and `SEAL`.
- `RELEASE_KIND=image` needs `IMAGE_PLATFORMS`. `SEAL=yes` needs `VISIBILITY=public` and a
  `RELEASE_KIND` other than `legacy`.
- The hooks read the config from `HEAD`, so a change to it takes effect once it is committed.

`RELEASE_KIND` says what a release is:

| Value | The release |
|---|---|
| `zip` | a `.zip` archive |
| `tar` | a `.tar.gz` archive |
| `stack` | a `.tar.gz` archive, built as for `tar` |
| `image` | a container image for the platforms of `IMAGE_PLATFORMS` |
| `legacy` | whatever the repository's own `release.yml` and `image.yml` build, until its release adoption |

`CI_SYSTEM_ARCH` names the architectures of the `system` stage: `amd64`, `arm64`, or both,
space-separated; without the line, `amd64`.
- Each one runs as a job of its own, such as `system (arm64)`, on GitHub's Ubuntu runner of that
  architecture, whatever `CI_RUNNER` says.
- On arm64, `install-tools` has no lint tools (shellcheck, actionlint, hadolint, gitleaks), but
  bats and Docker work.
- Each job takes Actions minutes, which a private repository pays for.

### standard-check, rules 1 to 10

- **1.** The config parses. On a pull request or a push, `VISIBILITY` agrees with GitHub.
- **2 to 4.** The copies and blocks:
  - every copy and block of the profiles the config selects equals the `MANIFEST`, byte for
    byte and with its mode;
  - a block sits once, in order, between its markers;
  - no other file sits in the standard's folders, and a block the config does not select is
    absent.

  Under `RELEASE_KIND=legacy`, `release.yml` and `image.yml` are the repository's own: they must
  exist but need not equal the `MANIFEST`, and rule 7 does not count them as copies. Workflows,
  below, says which of its rules they meet. The releasing block is not checked then, present or
  not.
- **5.** `LICENSE` exists exactly when `LICENSE=MIT`.
- **6.** The files the repository owns have their form:
  - `VERSION` is one line `X.Y.Z` or `X.Y.Z-dev`, without leading zeros;
  - each `VERSION_COPY` file holds its line for that version;
  - `.github/dependabot.yml` has a `github-actions` entry for `/`, with
    `open-pull-requests-limit: 0` in a repository that uses the standard (repo-standard's own
    entry has no limit);
  - each stage in `CI_STAGES` has its `ci/STAGE` or `ci/STAGE.ps1`;
  - `tests/helpers.bash`, where it exists, sources `.github/standard/tests/lib.bash`;
  - no tracked file holds gitleaks' inline allow marker.
- **7.** On a pull request, a copy or block changes only on a `chore/standard-*` branch of this
  repository.
- **8.** A path the standard removed does not come back: `.github/workflows/tests.yml`,
  `.github/workflows/validate.yml`, `.githooks/denylist.sh` and `.gitleaks.toml`.
- **9.** In repo-standard only: its own documents hold the blocks its config selects, and the
  `MANIFEST` equals the one rebuilt from the commit in CI, and from the index locally. A
  `MANIFEST` that differs is an error on the release pull request and a notice otherwise.
- **10.** On a pull request, a change that loosens a check comes in a `chore/privacy-*` pull
  request of its own, from this repository, that changes only `.github/standard.conf`,
  `.gitleaksignore` and `CHANGELOG.md`. Loosening means:
  - a new `PRIVACY_ALLOW` or `PRIVACY_HISTORY_ACCEPT` line;
  - a dropped rule pack or CI stage;
  - a changed `ROLE`;
  - a raised `MAX_BLOB_KB`;
  - a switch to `RELEASE_KIND=legacy`;
  - any change to `.gitleaksignore`.

### The ci/ interface

`bin/run-stage STAGE` runs this repository's own `ci/STAGE` from the top of the repository, then
`ci/STAGE.ps1` under Windows PowerShell 5.1 (`-NoProfile -ExecutionPolicy Bypass`, with `TEMP`
and `TMP` set to `RUNNER_TEMP`). The stages are `lint`, `test` and `system`, as `CI_STAGES` lists
them. The stage's script must fail on a failed test and on a skipped one: CI runs every test.

### Workflows

`tests/workflows.bats` holds every workflow to these rules:
- each action is pinned to a commit SHA, with its version as a comment;
- only actions that `actions.allow` lists;
- every checkout sets `persist-credentials: false`;
- no workflow runs on `pull_request_target` or `workflow_run`;
- no `${{ }}` expression inside a `run:` script, so values reach scripts through `env:`;
- top-level `permissions` on every workflow, except one that only other workflows call;
- `timeout-minutes` on every job that runs steps;
- `GH_TOKEN` only in the env of a step that runs gh or a release tool;
- container and service images by digest.

It also checks the contracts of `ci.yml`, `secret-scan.yml` and `release.yml`. A legacy
`release.yml` or `image.yml` (`RELEASE_KIND=legacy`) meets the general rules except
`actions.allow`, and `tools/status` only warns about an extra allow-list entry while
`RELEASE_KIND=legacy`.

### The changelog and releases

`CHANGELOG.md` follows Keep a Changelog 1.1.0, and versions follow Semantic Versioning 2.0.0:
- A header names both. Then come a
  `## [Unreleased]` section and one `## [X.Y.Z] - YYYY-MM-DD` section per release, newest first.
- The subsections come in this order: Migration, Added, Changed, Deprecated, Removed, Fixed,
  Security.
- A link block closes the file.

`CONTRIBUTING.md`, Workflow, step 3, says which pull requests add a line under
`## [Unreleased]`, and which three kinds do not.

`bin/release-meta` tells whether a release is unreleased, pending or released, from `VERSION`,
`CHANGELOG.md` and the tags `vX.Y.Z`. `CONTRIBUTING.md`, Releasing, gives the steps; under
`RELEASE_KIND=legacy`, the repository's own release text does, where it has one.

The archive of a zip, tar or stack release holds `NAME-X.Y.Z/VERSION` with the one line `X.Y.Z`
of its version:
- `bin/release-build` refuses a build without it, the dry run of CONTRIBUTING.md, Releasing,
  step 1, included;
- the `verify` job fails a published release without it.

So a `ci/release-build` that packs a list of its own adds `VERSION` to it.

The tools read a zip with `unzip`. Git Bash has had none since 2026, so on Windows they use
Windows' own `tar.exe`. `release-build --compare` of a zip needs `unzip`, so it runs on Linux.

### Documents

`docs/writing.md` holds the writing rules, and `bin/doc-check` checks the documents against them.
`DOC_CHECK` sets whether a finding warns or fails (`docs/writing.md`, Warn, then fail). On a pull
request CI shows only the findings that it brings (`docs/writing.md`, Only what a branch changed).

### The secret scan

`secret-scan.yml` runs `bin/secret-scan`. `SECURITY.md`, Automated checks, says what it runs;
here is what it adds:
1. It scans the commits of the pull request or push, or the whole history on a schedule, a
   dispatch or a first push.
2. `.gitleaks.toml` is refused.
3. An accepted finding names a commit that the base already holds.
