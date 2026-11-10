## What and why

## Phase

<!-- The phase of the redesign this pull request holds, or "none". -->

## Deploy on the host

<!-- Files to copy, .env keys or host-only files to add, containers to recreate, checks to run
afterwards. "None" when the host needs nothing. -->

## Checklist

- [ ] One phase or one change in this pull request
- [ ] `CHANGELOG.md` has an entry under Unreleased, with the deploy steps
- [ ] `bash scripts/check-local.sh` passes
- [ ] CI (`validate.yml` and the secret scan) passes
- [ ] No domain names, personal paths, host names, addresses, disk IDs or secrets in the change
- [ ] No third-party file in the change: it is downloaded on the host, pinned and checked by SHA-256

CONTRIBUTING.md describes the workflow.
