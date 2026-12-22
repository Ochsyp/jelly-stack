# Releases and the updater

The host installs only releases the owner sealed. This page says what that means, what the host
checks, how it installs a release and undoes a failed one, and how to see what it does.

## How a release reaches the host

1. A release pull request `chore/release-X.Y.Z` sets `VERSION` and the CHANGELOG section. The
   owner merges it.
2. GitHub Actions builds the release and drafts it on that merge commit. The owner checks the
   draft and publishes it; GitHub then creates the tag `vX.Y.Z`.
3. The owner seals it with the standard's seal tool: an annotated tag `seal/vX.Y.Z` on the same
   commit, signed with the offline release key, with the message `jelly-stack vX.Y.Z`.
4. At 04:57 the host's updater finds the newest sealed release and checks it.

CONTRIBUTING.md, Releasing, gives each step; "Making a release" below adds what is this host's
own. A host joins once, through the bootstrap in [bootstrap.md](bootstrap.md); after that it
changes only through sealed releases.

## What the host checks

The host trusts one file, `/etc/jelly-stack/allowed_signers`. It holds one line: the principal
`maintainer` and the public half of the release key. A second such line is there only while keys
change (see "A new release key"). Root owns it, and the updater never takes it
from the repository. A release counts only when:

- `seal/vX.Y.Z` is an annotated tag whose header names `seal/vX.Y.Z` and a commit;
- its message is `jelly-stack vX.Y.Z`, so a seal for another repository never counts;
- `git verify-tag` finds a good signature by the key `allowed_signers` lists for `maintainer`;
- `vX.Y.Z` and the seal name the same commit, that commit is on `main`, and its `VERSION` says
  `X.Y.Z`;
- no tag the host saw before has moved or gone; such a change stops the run with an `[ERROR]`.

The updater fetches into a scratch namespace, `refs/jsu/`, without `+` or `--force`, and makes
the two tags real tags only after every check passed. It reads the repository from
`/etc/jelly-stack/remote`: GitHub over HTTPS, or over SSH with a read-only deploy key
(`/etc/jelly-stack/deploy_key`) and the pinned host key (`/etc/jelly-stack/known_hosts`), which a
private repository needs. It uses no GitHub API and no token, so "Set as a
pre-release" on GitHub is invisible to the host.

Root runs git in `/srv/jelly-stack`, so root must own that folder and its `.git`, and no one
else may write `.git` or its config. Git refuses a checkout another user owns, and a config
someone else wrote could make root run a program. The updater stops with an `[ERROR]` when
either holds.

It also ignores the caller's `PATH`, `GIT_*`, TLS and proxy variables, and pins
the config keys that would start a program. Text taken from the repository, such as a refused
seal's message, reaches the log as one line of printable ASCII.

## What gets installed

- The newest sealed release above the installed one, in the same major version. Releases in
  between are skipped.
- A newer major is only reported, as a `[WARN]` that turns into an `[ERROR]` from the seventh
  night. A major needs manual steps.
- A release with no seal, or a seal with no release, is a `[WARN]` for two nights, then an
  `[ERROR]`. Seal it, or skip it.
- `/etc/jelly-stack/hold` stops every nightly install; `--apply` still installs. From the seventh
  night it is an `[ERROR]`, so a freeze cannot stay quiet.
- `/etc/jelly-stack/skip` lists releases to pass over, one `jelly-stack vX.Y.Z` per line; a `#`
  starts a comment, on its own line or after the words. A line that names no release, such as
  `jelly-stack 1.1.0`, is an `[ERROR]` and holds everything like the hold file until it is
  fixed.
- `/var/lib/jelly-stack/failed` lists releases that failed to install; they are never retried
  until their line is deleted.
- A release whose seal fails a check is an `[ERROR]` that stops the run, every night, and no
  release below it is checked meanwhile. Find out who made it, then add it to the skip list.

"Stopping a release" below says how to keep a release off the host. Never move or delete a seal:
the host stops on a moved tag it has seen. If `seen-tags` is lost, the next run checks the
installed release again and writes its tags back.

## Making a release

CONTRIBUTING.md, Releasing, gives the steps: the release pull request, the draft that GitHub
Actions builds, the check and the publish, then the seal. The standard's seal tool checks the
release before it seals, and pushes `seal/vX.Y.Z` itself; no one tags or seals by hand. What this
host adds:

- Seal within two nights of publishing. The host warns about a release without a seal, and from
  the third night that is an `[ERROR]`. The maintainer's audit warns after the publish and fails
  after 24 hours.
- The next night the host checks the seal again and, for a patch or minor release, installs it
  (see "The install"). A major waits for `--apply`, after you read its `### Migration` notes.
- A seal on the wrong commit is never moved or deleted: add the release to the host's skip list
  and ship X.Y.(Z+1).

The releases up to 2.0.1 were sealed by hand with the same offline key. Their seals stay valid,
and the host checks them like any other.

## Stopping a release

- **Published, not sealed:** do not seal it, and tick **Set as a pre-release** on GitHub, so the
  maintainer's audit stops asking for its seal. On the host, add `jelly-stack vX.Y.Z` to
  `/etc/jelly-stack/skip` within two nights; its notice then ends. Then ship X.Y.(Z+1). Leave the
  GitHub release and its tag in place.
- **Sealed, not installed yet:** before 04:55, create `/etc/jelly-stack/hold` with
  `sudo touch /etc/jelly-stack/hold`, or add the release to the skip list. Both bind the nightly
  run only: `--apply` goes past them. Then ship X.Y.(Z+1), and remove the hold file once it is
  sealed.
- **Installed:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` goes back to the
  previous release and puts this one on the failed list, so it is not installed again. Then ship
  X.Y.(Z+1).

A release on the skip list or the failed list stays there until you delete its line.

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
   `Release check complete`, or waits as [Commands](#commands) says.

If step 2 or 3 prints anything else, stop and find out why before you go on: the checkout or the
trust anchor is in doubt.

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

## The preflight

Before a release counts as ready, the host tests it on a scratch copy while the stack keeps
running. The nightly run does this for the release it chose; a major, a held or a skipped release
gets no preflight. There are three outcomes:

| Outcome | Means | You see |
|---|---|---|
| Passed | The release fits this host | The completion line says `vX.Y.Z ready` |
| Refused | The release or the host has a problem | One `[ERROR]` per problem, which pages |
| Waiting | The host is busy or Docker does not answer | A `[WARN]`; after two nights the stale alert pages |

A refused or waiting release is not put on the failed list. It is tested again each night, so
fixing the host is all you need to do.

The checks, in order. The file and host checks all run, so one night shows every problem. The
Compose and config checks run only when those pass.

1. The release extracts whole, with no symlink or submodule.
2. Every `.sh` file passes `bash -n`.
3. cron would read its file in `host/cron.d` and find every script it names.
4. `systemd-analyze verify` accepts the units.
5. `.env` has every key of the release's `.env.example` and points `DOCKERCONFDIR` at the stack
   folder. An empty value only warns. Messages name keys, never values.
6. Each host-only file exists: a tracked `X.example` outside `host/` stands for a file `X`, unless
   the release tracks `X` itself.
7. Each path in `host/required-paths` exists.
8. At least 2 GiB are free on the stack's disk and 5 GiB on Docker's.
9. Compose is 2.8.0 or later, and python3 is there.
10. The installed updater is the installed release's copy.
11. HEAD is the recorded commit.
12. No tracked file was changed on the host.
13. The release adds no file the host already has; that file stays untouched. A file the
    installed release keeps host-only, beside its `X.example`, is the exception: the install
    keeps the host's copy in `/var/lib/jelly-stack/kept/` when it differs, then checks out the
    release's.
14. No file the release deletes is one it now ignores, since the install would delete the host's
    copy. A file it turns host-only is the exception: it stops tracking `X`, ignores it and adds
    `X.example`. The install then carries the host's `X` across with its mode, and a rollback
    puts the tracked one back.
15. Compose loads the release with the real `.env`.
16. Compose loads the installed files, which a rollback needs.
17. Every host path a service mounts exists on the host or in the release.
18. Every service that reaches the media disk has the empty read-only mask over the backup image.
19. to 24. `nginx -t`, `squid -k parse`, `promtool check config`, Loki's `-verify-config`,
    blackbox's `--config.check` and Promtail's `-dry-run` accept the release's configs. A service
    whose main config is not in the release is refused, because the tool would read the default
    in its image.
25. Every image the release names is on the host. The preflight pulls what is missing, once the
    other checks passed; an image built on the host is never pulled.

At the bootstrap nothing is installed yet, so checks 10 to 14 and 16 are skipped.

The config checks run in throwaway containers named `jsu-check-*`, from the images the stack runs.
They have no network, get the configs read-only, write nothing to Docker's log, and are removed
afterwards, also after a timeout or a stop signal. No script from the release runs: check 18 uses
the installed release's checker, and only the bootstrap uses the release's own.

The run waits instead of refusing when:

- a container that Squid or nginx names is stopped, or Docker cannot say whether it runs;
- an image cannot be pulled;
- Docker or a check does not answer;
- a signal, such as a restart of Docker, ends a check.

All pulls of one run share a limit of 15 minutes. An image that is on the host is not pulled
again, so its tag stays where the last container update put it. `--rollback` runs the preflight
too, and so pulls an older image that is gone.

Tool messages can quote domains or `.env` values, so they never reach the log or Discord. They go
to `/var/lib/jelly-stack/preflight-detail`, which only root reads.

## The install

A release that passed the preflight is installed by the updater already installed, never by the
release's own; that one is installed only once the stack passed the health gate. The nightly run
does this for the release it chose. In order:

1. The nightly run, by cron or by hand with `--check`, installs only from 04:55 to 06:15, so
   every restart and the gate fall inside the 04:55-07:00 mute window. It waits for the stack's
   update lock up to 10 minutes and installs nothing while image-backup runs. Each case is a
   `[WARN]`, exit 75, and the next night tries again.
2. HEAD and the tracked files must still be what the preflight saw, and the images still there: the
   container update can remove one before the install has the lock. A missing image is a `[WARN]`,
   exit 75, and the next night tries again.
3. It notes each container's state, health and restart count, the baseline of the gate, and
   writes `/var/lib/jelly-stack/transaction`.
4. `git checkout --no-overwrite-ignore --detach` to the release. When git refuses before it
   changed anything, that is an `[ERROR]` and nothing else happens.
5. Each `host/cron.d/*` and `host/*.service` file that differs from the installed one goes in by
   rename; a changed unit gets a `daemon-reload` and is enabled, not restarted. A file the release
   removed stays.
6. Services whose Compose config changed, or that are new, are recreated with
   `up -d --no-deps --no-build --pull never`: the preflight already chose the images. Services
   with a bind mount at or under a changed path are restarted. A service the release drops is
   left running, with a `[WARN]`.
7. When a container was recreated or restarted, or `squid.conf` or the firewall script changed:
   Squid restarts last and must turn healthy within 120 s, then the release's
   `host/update-firewall.sh` runs.
8. A changed `scripts/fetch-community-dashboards.sh` runs; a failure only warns.
9. The health gate, at most 300 s and then a 60 s soak. It passes when:
   - every container that ran runs again, and one that was healthy is healthy again;
   - a new one runs;
   - no restart count grows in the soak;
   - the firewall's rules match the containers' addresses;
   - the catch-all DROP stands for every container subnet;
   - `nginx -t` passes;
   - Grafana's provisioning logged no error, when Grafana was touched.

   A container that was unhealthy before does not count against the release. When Docker cannot
   return Grafana's log, the gate passes with a `[WARN]` that it could not check the provisioning.
10. The release's updater is installed, the state and `history` are written, the transaction is
    removed, and the log says `vX.Y.Z installed (was vW)`.

While the transaction exists:

- the container update logs an `[ERROR]` and does nothing;
- the Squid, Pi-hole exporter and mount watchdogs stay silent; the alert path watchdog runs on, so
  that a Grafana that stays down is still reported;
- every run of the updater but the nightly one, `--recover`, `--health` and `--status` stops with
  an `[ERROR]`.

## Rollback

A failure in steps 4 to 9, an error, or TERM ends in a rollback; HUP and INT are ignored during
an install. The rollback:

- checks out the old commit and puts back the cron and unit files;
- recreates the same services from the old files, and removes the containers the release added;
- restarts the same ones, runs the old firewall script and then the same gate.

When it passes, the log says `vX.Y.Z failed during STEP; rolled back to vW`, which pages. The
release goes on the failed list, unless Docker did not answer when the install tried to recreate.
When the rollback's own gate fails, the log says `the stack needs manual repair`, the transaction
stays, and no run installs anything until you repaired the stack (see below).

Squid does not start while a container its config names is stopped, such as Tdarr. In releases up
to 2.1.0 nginx needs Tdarr too. So a rollback needs them running:

- `--rollback` checks this first. It ends with the `[WARN]` `container tdarr is not running` and
  exit 75, and changes nothing. Run `sudo docker start tdarr`, then try again.
- When such a container stops while an install runs, the rollback fails too, and "Manual repair"
  below applies.

No rollback undoes data a container migrated while the new release ran, or what the 05:07
container update does to `:latest` images. An older pinned image that is gone is pulled again
(see "Pinned images"). A release that migrates data is a major and is installed by hand.

Grafana also keeps the alert rules, contact points and data sources the failed release added: it
does not delete one because its file no longer names it. A kept rule still runs and can alert; a
silence in Grafana quiets it until a later release that has the same rule takes it over.

A replaced unit is enabled again only when the install had enabled it; when that fails, it is a
`[WARN]`, since the stack is back.

### The way back to 2.2.0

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

## Pinned images

Most images track `:latest`, and the 05:07 container update pulls them. youtube-manager and its
token provider are pinned by version and digest instead. Only a release of this repository moves
them, together with the database change or the plugin that needs them.

- The preflight pulls a new pin (check 25), and the install recreates its containers.
- After it recreated the containers, the container update removes every other untagged digest of a
  pinned repository, because Docker's own prune can leave those behind. It never removes the pinned
  image, a tagged one or one a container uses. An image it cannot remove is a `[WARN]`.
- That can also remove a new pin whose install still waits. The next preflight pulls it again.

[CONTRIBUTING.md](https://github.com/Ochsyp/jelly-stack/blob/main/CONTRIBUTING.md#pinned-images) says how a pin moves.

## After a power cut

An install that a power cut, a kill or a crash stopped leaves its transaction. At boot,
`update-release-recover.service` runs `update-release.sh --recover` after Docker and the
firewall unit; the next nightly run does the same when the unit did not. Either one waits for the
stack's update lock and then:

- finishes the install when its gate had passed: the new updater, the state and `history`;
- otherwise undoes it from the copies the install kept, as a rollback does. It puts the release
  on the failed list, so a release that stops the host is not tried again by itself;
- removes a `.git/index.lock` the stopped git left, but only when no git process runs.

It needs no network, and waits while image-backup runs. A nightly run that recovered installs
nothing more that night. After a failed rollback, `--recover` stops too: that needs a repair by
hand. The undo's gate compares with the containers as they ran before the install. After a
reboot, a container that Docker does not start again by itself fails it, and the repair is by
hand.

## Manual repair

When a rollback failed, look at `/var/lib/jelly-stack/apply-detail` and the `[WARN]` lines of the
night, and bring the stack back to the release `--status` names. The line `dir=` in
`/var/lib/jelly-stack/transaction` names the folder that holds what a repair needs. Copy out what
you need first, since the next install deletes that folder:

- `host-old/`: the cron and unit files the install replaced;
- `carry/`: the host-only files it carried across;
- `uncarry/`: the host copies it moved aside.

When Squid or nginx is down because a container it needs is stopped (see "Rollback"):

1. `sudo docker start tdarr`, or the name of that container, prints the name.
2. `sudo docker restart nginx squid` prints both names.
3. `sudo /srv/jelly-stack/host/update-firewall.sh` rebuilds the rules for the new addresses. It
   prints no `[ERROR]`.

At the end `sudo /usr/local/lib/jelly-stack/update-release.sh --health` must pass. Then move the
transaction aside:
`sudo mv /var/lib/jelly-stack/transaction /var/lib/jelly-stack/transaction.repaired`. The next
nightly run then installs the release again, unless you add it to the skip list first (see
"Stopping a release"). The last resort is the image the 03:00 backup took the same night.

## image-backup

The updater can keep image-backup, the nightly disk image tool, up to date as a second component.
It is off until `/etc/jelly-stack/image-backup.remote` names image-backup's repository; without
that file nothing changes. Once on, each nightly run, before the stack's part:

- takes the newest release in the installed major. It counts when the release tag `vX.Y.Z` is
  itself an annotated tag signed with the release key, with the message `image-backup vX.Y.Z`,
  or when a `seal/vX.Y.Z` tag says so. A major is only reported; the skip list, the failed list
  and the hold file apply;
- checks it out in `/opt/image-backup`, only while no backup holds `/run/image-backup.lock`
  (otherwise it waits a night);
- runs `bash -n` on the script, then `image-backup -h`, then `image-backup --version`, which must
  print `image-backup X.Y.Z`. On a failure it checks out the previous release again, puts the new
  one on the failed list and logs an `[ERROR]`.

An image-backup failure never stops the stack's part, and the other way round. The completion
line names both components.

### Switching on image-backup

Do this after the first release of image-backup's fresh public repository, outside 02:55-04:30
so no backup runs. Its history is new, so the old checkout cannot fetch it: you clone afresh. In
the commands, OWNER stands for the repository's account and X.Y.Z for its release.

1. Move the old checkout aside: `sudo mv /opt/image-backup /opt/image-backup.old`. Then
   `ls -d /opt/image-backup.old` prints that folder.
2. Clone the repository without a checkout:
   `sudo git clone --no-checkout https://github.com/OWNER/image-backup.git /opt/image-backup`.
   It ends with `done.`.
3. Check the release's signature:
   `sudo git -C /opt/image-backup -c gpg.ssh.allowedSignersFile=/etc/jelly-stack/allowed_signers verify-tag vX.Y.Z`.
   It prints `Good "git" signature for maintainer with ED25519 key SHA256:` and the key.
4. Check out the release while no backup runs:
   `sudo flock -n /run/image-backup.lock git -C /opt/image-backup checkout --detach vX.Y.Z`. It
   prints `HEAD is now at`; nothing means a backup runs, so try again later.
5. Check the script: `/usr/local/sbin/image-backup --version` prints `image-backup X.Y.Z`.
6. Name the repository:
   `echo 'https://github.com/OWNER/image-backup.git' | sudo tee /etc/jelly-stack/image-backup.remote`.
   It prints the address back.
7. Record the release:
   `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z --component image-backup`.
   It ends with `image-backup: recorded vX.Y.Z as installed`.
8. Check: `sudo /usr/local/lib/jelly-stack/update-release.sh --status` prints
   `image-backup: vX.Y.Z installed`.

Keep `/opt/image-backup.old` until the next morning's backup has succeeded. A repository that is
private needs `git@github.com:OWNER/image-backup.git` in step 6, and a read-only deploy key
in `/etc/jelly-stack/image-backup.deploy_key`; then step 2 uses that key too.

## Commands

| Command | Does |
|---|---|
| `sudo /usr/local/lib/jelly-stack/update-release.sh --check` | The nightly check, by hand. Exit 0: `Release check complete`. Exit 75: a release waits, for example for the install window; a `[WARN]`, no completion line |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --preflight vX.Y.Z` | Test a sealed release against this host; installs nothing. Exit 0 passed, 1 refused, 75 waiting |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --status` | What is installed, held, skipped or failed, and the last preflight; changes nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z` | The bootstrap's last step: check the seal and record the version |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --apply vX.Y.Z` | Install a sealed release newer than the installed one, a major too, also under the hold file. Outside 04:55-07:00, set a Grafana silence first |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` | Go back to the previous release, never below the floor, and put the current one on the failed list. Runs like `--apply` |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --health` | The health gate on the stack as it runs: every container running, and healthy when it has a health check; changes nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --recover` | Finish or undo an install a power cut stopped, as the boot unit does; without one it does nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z --component image-backup` | Record the release checked out in `/opt/image-backup`, at image-backup's switch-on |

`--apply` runs as a transient systemd unit, so a closed terminal cannot stop it. A major it
installs becomes the floor `--rollback` stops at.

cron runs the installed copy, never the one in the stack folder, so a release cannot change the
code that checks it.

## Files on the host

| Path | What it holds |
|---|---|
| `/etc/jelly-stack/allowed_signers` | The trust anchor |
| `/etc/jelly-stack/remote` | The repository's address |
| `/etc/jelly-stack/deploy_key`, `known_hosts` | Read access over SSH, and GitHub's host key; only for a private repository |
| `/etc/jelly-stack/hold`, `skip` | The owner's controls |
| `/etc/jelly-stack/image-backup.remote`, `image-backup.deploy_key` | image-backup's repository, which switches the component on, and its key for a private repository |
| `/srv/jelly-stack/.git` | The checkout the updater reads; root's alone |
| `/var/lib/jelly-stack/jelly-stack.state` | The installed version and commit, the previous ones, and the floor |
| `/var/lib/jelly-stack/image-backup.state` | image-backup's installed version and commit, once it is on |
| `/var/lib/jelly-stack/transaction` | Only while an install runs, or after one a power cut stopped or that needs repair |
| `/etc/systemd/system/update-release-recover.service` | Runs `--recover` at boot; installed and enabled like the other units |
| `/etc/systemd/system/docker-waits-for-mounts.service` | Holds Docker back at boot until the data disks have mounted; installed and enabled like the other units, with its link in `docker.service.wants/` |
| `/var/lib/jelly-stack/apply-detail` | The last install's tool output; root only |
| `/var/lib/jelly-stack/kept/` | Host copies a release replaced with a tracked file |
| `/var/lib/jelly-stack/seen-tags` | Every verified tag and the object it names |
| `/var/lib/jelly-stack/notices` | The night each open warning was first raised |
| `/var/lib/jelly-stack/failed`, `history` | Failed installs, and every record and install |
| `/var/lib/jelly-stack/alert-path-watchdog/` | The alert path watchdog's state: the parts of an open alarm, the count of failed sends and the day of the last `.env` error |
| `/var/lib/jelly-stack/preflight-result` | The last preflight: version, outcome and time; `unfinished` while one runs or after one stopped |
| `/var/lib/jelly-stack/preflight-detail` | The last preflight's problems and tool output; root only |
| `/var/log/update-release.log` | The log |

## Logs and alerts

The log goes to Loki as `job="jelly-stack-cron", script="update-release"`. Every `[ERROR]` pages
through `jelly-stack-cron-error`. A `[WARN]` pages nobody; the Logs dashboard counts those of
the last 7 days in "Updater warnings (7 d)" and lists them in "Updater warnings".

A night without network is a `[WARN]`, but a changed host key, a refused deploy key or a stale
ref lock in the checkout is an `[ERROR]` at once. When git fails with a message the updater does
not know, it knocks on GitHub's port (22 over SSH, 443 over HTTPS) and sends nothing:

- no answer counts as a night without network;
- an answer means git fails while the network works: a `[WARN]` on the first night, an `[ERROR]`
  from the second.

`jelly-stack-release-check-stale` warns when no check has completed for 50 hours, two nights, so
one night lost to the network does not page.
