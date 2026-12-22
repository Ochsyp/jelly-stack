# Repairs and rare changes on the host

These are the steps that are done by hand, when something failed or a key or address changes.

| You see or want | Go to |
|---|---|
| `the stack needs manual repair` in the log | [Manual repair](#manual-repair) |
| `the installed updater ... differs from` in the log | [Repairing the updater](#repairing-the-updater) |
| The previous release back, after an install that finished | `--rollback`, see [Stopping a release](releases.md#stopping-a-release) |
| 2.2.0 back, after 3.0.0 was installed | [The way back to 2.2.0](#the-way-back-to-220) |
| A new release key, or the old one may have leaked | [A new release key](#a-new-release-key) |
| A host that reads the repository over SSH moved to HTTPS | [Switching the host to HTTPS](#switching-the-host-to-https) |

## Manual repair

When a rollback failed, look at `/var/lib/jelly-stack/apply-detail` and the `[WARN]` lines of the
night, and bring the stack back to the release `--status` names. The line `dir=` in
`/var/lib/jelly-stack/transaction` names the folder that holds what a repair needs. Copy out what
you need first, since the next install deletes that folder:

- `host-old/`: the cron and unit files the install replaced;
- `carry/`: the host-only files it carried across;
- `uncarry/`: the host copies it moved aside.

When Squid or nginx is down because a container it needs is stopped (see
[Rollback](release-checks.md#rollback)):

1. `sudo docker start tdarr`, or the name of that container, prints the name.
2. `sudo docker restart nginx squid` prints both names.
3. `sudo /srv/jelly-stack/host/update-firewall.sh` rebuilds the rules for the new addresses. It
   prints no `[ERROR]`.

At the end `sudo /usr/local/lib/jelly-stack/update-release.sh --health` must pass. Then move the
transaction aside:
`sudo mv /var/lib/jelly-stack/transaction /var/lib/jelly-stack/transaction.repaired`. The next
nightly run then installs the release again, unless you add it to the skip list first (see
[Stopping a release](releases.md#stopping-a-release)).

The last resort is the image the 03:00 backup took the same night.

## Repairing the updater

The log says `the installed updater /usr/local/lib/jelly-stack/update-release.sh differs from
vX.Y.Z's host/update-release.sh` when the copy cron runs is not the one the installed release
carries, for example after someone edited it. Every run stops until it matches. Put back the
copy from the installed release, checked against its seal:

1. `sudo sed -n 's/^version=//p;s/^commit=//p' /var/lib/jelly-stack/jelly-stack.state` prints the
   installed version and then its commit.
2. `sudo git -C /srv/jelly-stack -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile=/etc/jelly-stack/allowed_signers verify-tag seal/vX.Y.Z`
   prints `Good "git" signature for maintainer`.
3. `sudo git -C /srv/jelly-stack rev-parse 'seal/vX.Y.Z^{commit}'` prints the commit of step 1.
4. `sudo git -C /srv/jelly-stack show 'seal/vX.Y.Z:host/update-release.sh' | sudo install -o root -g root -m 0755 /dev/stdin /usr/local/lib/jelly-stack/update-release.sh`
   prints nothing.
5. `sudo /usr/local/lib/jelly-stack/update-release.sh --check` ends with
   `Release check complete`, or waits as [Commands](releases.md#commands) says.

If step 2 or 3 prints anything else, stop and find out why before you go on: the checkout or the
trust anchor is in doubt.

## The way back to 2.2.0

3.0.0 moved youtube-manager from code on the host to a pinned image, and its first start migrated
the database. 2.2.0 needs what the host had before: the code in `/srv/jelly-stack/youtube-manager`
and the image `jelly-stack/youtube-manager:latest`. No registry and no git history has either.

**An install of 3.0.0 that fails** goes back by itself, since both are still there. 2.2.0 runs on
the migrated database.

**Later, by hand, while both are there:**

1. `sudo sed -i 's/^floor=.*/floor=2.2.0/' /var/lib/jelly-stack/jelly-stack.state` prints nothing.
   3.0.0 is a major, so `--rollback` stops above 2.2.0 without this.
2. `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` ends with
   `rolled back to v2.2.0 (was v3.0.0)`.

**Once the old code or the old image is removed, 2.2.0 is no simple way back.** `--rollback` then
cannot start youtube-manager, and puts 3.0.0 back. To go back all the same, first restore the code
from the archive you made before you removed it. Then build the image from it by hand, under its
old name. So remove neither before a first download with 3.0.0 has arrived in full quality.

If the database itself is wrong, stop both containers and restore
`youtube-manager/data/backups/youtube-pre-v3-from-v0-<UTC time>.db`, the copy from before the
migration, as
[youtube-manager's backup guide](https://github.com/Ochsyp/youtube-manager/blob/main/docs/backups.md#restore)
says. Downloads made since then are missing from its history; their files stay.

## A new release key

The host accepts a seal from any key `/etc/jelly-stack/allowed_signers` lists for `maintainer`.
To change keys:

1. Make the new key as you made the old one: Ed25519, with a passphrase, kept offline. Add it for
   `maintainer` to the seal tool's `ALLOWED_SIGNERS` file, and register it on GitHub as a signing
   key.
2. On the host, add its line and keep the old one:
   `echo 'maintainer namespaces="git" ssh-ed25519 AAAA...' | sudo tee -a /etc/jelly-stack/allowed_signers`.
   `awk '{ print $3, $4 }' /etc/jelly-stack/allowed_signers | ssh-keygen -lf -` then prints both
   keys' fingerprints; compare the new one with your own copy through a second channel.
3. Point the seal tool's `SIGNING_KEY` at the new key and seal the next release with it. The tool
   seals every repository with that one key, so the change holds for all of them. Once the host
   has installed the release, delete the old line from `/etc/jelly-stack/allowed_signers`.

A key that may have leaked goes at once: delete its line on the host first, then seal the next
release with the new key. Until that release is installed, a lost `seen-tags` would stop the run,
since the installed release's seal no longer checks; the log then says so.

## Switching the host to HTTPS

A public repository needs no key: a host that reads it over SSH moves to HTTPS and drops its
deploy key. A host of a private repository keeps SSH and the key.

1. `echo 'https://github.com/OWNER/jelly-stack.git' | sudo tee /etc/jelly-stack/remote` prints the
   address back.
2. `sudo /usr/local/lib/jelly-stack/update-release.sh --check` ends with
   `Release check complete`. While a newer sealed release waits for the install window, it ends
   with exit 75 after `vX.Y.Z passed the preflight` and the `[WARN]` that the time is outside the
   window. That counts too: the preflight read the release over HTTPS. The completion line then
   comes with the next nightly run.
3. Delete the deploy key in the repository's settings on GitHub, then move the host's copy out of
   the way: `sudo mv /etc/jelly-stack/deploy_key /root/deploy_key.retired`.
