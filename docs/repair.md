# Repairs and rare changes on the host

These are the steps that are done by hand, when something failed or a key or address changes.

| You see or want | Go to |
|---|---|
| `the stack needs manual repair` in the log | [Manual repair](#manual-repair) |
| `the installed updater ... differs from` in the log | [Repairing the updater](#repairing-the-updater) |
| The previous release back, after an install that finished | `--rollback`, see [Stopping a release](releases.md#stopping-a-release) |
| 3.1.0 back, after 4.0.0 was installed | [The way back to 3.1.0](#the-way-back-to-310) |
| 2.2.0 back, after 3.0.0 was installed | [The way back to 2.2.0](#the-way-back-to-220) |
| `no version recorded` or `is not a git checkout root can use` in the log, or a host without sealed releases | [Recording a release by hand](#recording-a-release-by-hand) |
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
3. `sudo /srv/jelly-stack/host/update-firewall.sh` records the addresses that Squid read now. It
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

## Recording a release by hand

The updater needs the trust anchor, the repository's address, root's own checkout and the recorded
version. After a loss, first try the backup image: it holds `/etc/jelly-stack`,
`/var/lib/jelly-stack` and `/srv/jelly-stack/.git`. Without it, build up what is missing. The files
in `/srv/jelly-stack` are there already, and `cat /srv/jelly-stack/VERSION` prints their release
X.Y.Z.

1. **Trust anchor:** `sudo install -d -m 0755 /etc/jelly-stack`, then add the release key's line as
   step 2 of [A new release key](#a-new-release-key) does. Compare the fingerprint through a second
   channel: everything below trusts this key.
2. **Address:** `echo 'https://github.com/OWNER/jelly-stack.git' | sudo tee /etc/jelly-stack/remote`
   prints it back.
3. **Clone:** `sudo git clone "$(cat /etc/jelly-stack/remote)" /root/jelly-stack.new`, then
   `sudo git -C /root/jelly-stack.new checkout --detach vX.Y.Z` prints `HEAD is now at`.
4. **Seal:** steps 2 and 3 of [Repairing the updater](#repairing-the-updater), with
   `/root/jelly-stack.new` as the folder. The commit must be the one
   `sudo git -C /root/jelly-stack.new rev-parse HEAD` prints. Otherwise stop.
5. **Checkout:** move a broken `/srv/jelly-stack/.git` to `/root` first. Then
   `sudo chown root:root /srv/jelly-stack` and
   `sudo mv -T /root/jelly-stack.new/.git /srv/jelly-stack/.git` print nothing.
6. **Missing files:** a release's archive leaves out what the host does not run. Put it back, then
   list what differs:

   ```bash
   cd /srv/jelly-stack && sudo git ls-files -dz | sudo xargs -0r git checkout --
   sudo git status --short --untracked-files=no
   ```

   The list must be empty. For a file on it, `sudo git checkout -- FILE` discards the host's version
   and puts the release's back; then restart the container that reads it.
7. **Owner:** root runs these files, so no one else may own them. Both commands print nothing:

   ```bash
   sudo chown -R root:root /srv/jelly-stack/host /srv/jelly-stack/scripts
   cd /srv/jelly-stack && sudo git ls-files -z | sudo xargs -0 chown -h root:root
   ```

8. **Updater:** `sudo install -d -m 0755 /usr/local/lib/jelly-stack`, then step 4 of
   [Repairing the updater](#repairing-the-updater).
9. **Record:** `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z` ends with
   `recorded vX.Y.Z as installed`. Then `--check` as in step 5 there.

The cron file and the units are in [host.md](host.md#cron-units-and-fstab). Delete
`/root/jelly-stack.new` at the end.

A host with the older layout, with its jobs in root's crontab and no `host/` folder, needs the long
guide that [3.0.1 still had](https://github.com/Ochsyp/jelly-stack/blob/v3.0.1/docs/bootstrap.md).

## The way back to 3.1.0

4.0.0 collects the logs with Alloy, 3.1.0 with Promtail. **An install of 4.0.0 that fails** goes
back by itself, while Promtail still runs. Later, by hand:

1. `sudo sed -i -E 's/^(floor|previous_version)=.*/\1=3.1.0/' /var/lib/jelly-stack/jelly-stack.state`
   prints nothing. 4.0.0 is a major, so `--rollback` stops above 3.1.0 without this. After a later
   patch, such as 4.0.1, it would only go back to 4.0.0.
2. `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` ends with
   `rolled back to v3.1.0` and the release it was before. It creates and starts Promtail again, also
   when you removed its container, and pulls its image if that is gone. Set a Grafana silence first.
3. The rollback leaves Alloy running, so new lines can arrive twice: `sudo docker rm -f alloy`. The
   alert "Container has vanished" then names Alloy, and clears by itself within six hours.

**Promtail goes on reading where it was stopped.** `promtail/positions` in the stack's folder says
how far it had read each file and each container, and neither the install nor removing the container
touches it. So no line is lost, but it reads everything from the time of 4.0.0 again:

- Lines of the host scripts and of app logs in files are in Loki twice, the second time with the time
  of the rollback. An old error in them can alert once more, so keep the silence for 20 minutes.
- Lines of containers keep their own time. Loki refuses the ones that are too old for it, and has
  them from Alloy.

Before you install 4.0.0 or later again, delete `alloy/data/loki.source.file.files` in the stack's
folder.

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
