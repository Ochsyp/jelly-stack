## What and why

## Phase

<!-- The phase of the redesign this pull request holds, or "none". -->

## Migration on the host

<!-- What the host needs before or after it installs the release that carries this change: a new
.env key, a new host-only file, a step by hand. "None" when the host needs nothing. A change
that needs a step by hand makes the next release a major. -->

## Checklist

- [ ] One phase or one change in this pull request
- [ ] `CHANGELOG.md` has an entry under Unreleased, with any host step under `### Migration`
- [ ] `bash scripts/check-local.sh` passes
- [ ] CI (`validate.yml` and the secret scan) passes
- [ ] No domain names, personal paths, host names, addresses, disk IDs or secrets in the change
- [ ] No third-party file in the change: it is downloaded on the host, pinned and checked by SHA-256

CONTRIBUTING.md describes the workflow.
