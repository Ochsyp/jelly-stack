# How the host checks and installs a release

This page says what the host checks before it trusts a release, how it installs one, and how it
undoes one that fails. [releases.md](releases.md) has the overview, the commands and the files.

| Part | Question it answers |
|---|---|
| [The seal](#the-seal) | Did the owner release this? |
| [The preflight](#the-preflight) | Does it fit this host? |
| [The install](#the-install) | How does it go in, and is the stack healthy afterwards? |
| [Rollback](#rollback) | How does a failed release come out again? |
| [After a power cut](#after-a-power-cut) | What happens to an install that was cut off? |

## The seal

The host trusts one file, `/etc/jelly-stack/allowed_signers`. It holds one line: the principal
`maintainer` and the public half of the release key. A second such line is there only while keys
change (see [A new release key](repair.md#a-new-release-key)). Root owns it, and the updater never
takes it from the repository. A release counts only when:

- `seal/vX.Y.Z` is an annotated tag whose header names `seal/vX.Y.Z` and a commit;
- its message is `jelly-stack vX.Y.Z`, so a seal for another repository never counts;
- `git verify-tag` finds a good signature by the key `allowed_signers` lists for `maintainer`;
- `vX.Y.Z` and the seal name the same commit, that commit is on `main`, and its `VERSION` says
  `X.Y.Z`;
- no tag the host saw before has moved or gone; such a change stops the run with an `[ERROR]`.

**How it reads the repository.** The updater fetches into a scratch namespace, `refs/jsu/`, without
`+` or `--force`, and makes the two tags real tags only after every check passed. The address is in
`/etc/jelly-stack/remote`:

- GitHub over HTTPS;
- or over SSH, which a private repository needs, with a read-only deploy key
  (`/etc/jelly-stack/deploy_key`) and the pinned host key (`/etc/jelly-stack/known_hosts`).

It uses no GitHub API and no token, so "Set as a pre-release" on GitHub is invisible to the host.

**Who owns the checkout.** Root runs git in `/srv/jelly-stack`, so root must own that folder and its
`.git`, and no one else may write `.git` or its config. When either does not hold, the updater
stops with an `[ERROR]`, for two reasons:

- git refuses a checkout another user owns;
- a config someone else wrote could make root run a program.

**What it ignores.** The updater ignores the caller's `PATH`, `GIT_*`, TLS and proxy variables, and
pins the config keys that would start a program. Text taken from the repository, such as a refused
seal's message, reaches the log as one line of printable ASCII.

## The preflight

Before a release counts as ready, the host tests it on a scratch copy while the stack keeps
running. The nightly run does this for the release it chose; a major, a held or a skipped release
gets no preflight. There are three outcomes:

| Outcome | Means | You see |
|---|---|---|
| Passed | The release fits this host | The log says `vX.Y.Z passed the preflight` |
| Refused | The release or the host has a problem | One `[ERROR]` per problem, which pages |
| Waiting | The host is busy or Docker does not answer | A `[WARN]`; after two nights the stale alert pages |

A refused or waiting release is not put on the failed list. It is tested again each night, so
fixing the host is all you need to do.

The checks run in the order of their numbers. The file and host checks all run, so one night shows
every problem. The Compose and config checks run only when those pass.

**The release's files:**

1. The release extracts whole, with no symlink or submodule.
2. Every `.sh` file passes `bash -n`.
3. cron would read its file in `host/cron.d` and find every script it names.
4. `systemd-analyze verify` accepts the units.

**The host:**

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
13. The release adds no file the host already has; that file stays untouched. The exception is a
    file the installed release keeps host-only, beside its `X.example`. When the host's copy
    differs, the install keeps it in `/var/lib/jelly-stack/kept/`, then checks out the release's.
14. No file the release deletes is one it now ignores, since the install would delete the host's
    copy. The exception is a file it turns host-only: it stops tracking `X`, ignores it and adds
    `X.example`. The install then carries the host's `X` across with its mode, and a rollback
    puts the tracked one back.

**Compose, the configs and the images:**

15. Compose loads the release with the real `.env`.
16. Compose loads the installed files, which a rollback needs.
17. Every host path a service mounts exists on the host or in the release.
18. Every service that reaches the media disk has the empty read-only mask over the backup image.
19. `nginx -t` accepts the release's config, as the next five tools do theirs. A service whose main
    config is not in the release is refused, because the tool would read the default in its image.
20. `squid -k parse`.
21. `promtool check config`.
22. Loki's `-verify-config`.
23. blackbox's `--config.check`.
24. `alloy validate`, which also compiles every pattern. A release without Alloy, as 3.1.0 is,
    skips it.
25. Every image the release names is on the host. The preflight pulls what is missing, once the
    other checks passed; an image built on the host is never pulled.

While no release is recorded, checks 10 to 14 and 16 are skipped.

**The throwaway containers.** The config checks run in containers named `jsu-check-*`, from the images
the stack runs. They have no network, get the configs read-only and write nothing to Docker's log.
They are removed afterwards, also after a timeout or a stop signal. No script from the release runs: check 18 uses
the installed release's checker, and only a host with none recorded uses the release's own.

The run waits instead of refusing when:

- a container that Squid or nginx names is stopped, or Docker cannot say whether it runs;
- an image cannot be pulled;
- Docker or a check does not answer;
- a signal, such as a restart of Docker, ends a check.

**Pulls.** All pulls of one run share a limit of 15 minutes. An image that is on the host is not
pulled again, so its tag stays where the last container update put it. `--rollback` runs the
preflight too, and so pulls an older image that is gone.

Tool messages can quote domains or `.env` values, so they never reach the log or Discord. They go
to `/var/lib/jelly-stack/preflight-detail`, which only root reads.

## The install

A release that passed the preflight is installed by the updater already installed, never by the
release's own; that one is installed only once the stack passed the health gate. The nightly run
does this for the release it chose.

```mermaid
flowchart TD
  A["Preflight passed"] --> B["Note how every container runs,<br>check out the release"]
  B --> C["Put in changed cron<br>and unit files"]
  C --> D["Recreate and restart<br>the changed services"]
  D --> E["Restart Squid,<br>write the firewall's rules"]
  E --> F{"Health gate"}
  F -->|passes| G["Installed"]
  F -->|fails| H["Rollback to the old release"]
  H --> I{"Health gate again"}
  I -->|passes| J["The old release runs; the new one<br>is on the failed list"]
  I -->|fails| K["Manual repair"]
```

In order:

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
   - Squid has read the present addresses of the containers its config names;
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
stays, and no run installs anything until you repaired the stack (see
[Manual repair](repair.md#manual-repair)).

Squid does not start while a container its config names is stopped, such as Tdarr. In releases up
to 2.1.0 nginx needs Tdarr too. So a rollback needs them running:

- `--rollback` checks this first. It ends with the `[WARN]` `container tdarr is not running` and
  exit 75, and changes nothing. Run `sudo docker start tdarr`, then try again.
- When such a container stops while an install runs, the rollback fails too, and
  [Manual repair](repair.md#manual-repair) applies.

No rollback undoes data a container migrated while the new release ran, or what the 05:07
container update does to `:latest` images. An older pinned image that is gone is pulled again
(see [Pinned images](releases.md#pinned-images)). A release that migrates data is a major and is installed by hand.

Grafana also keeps the alert rules, contact points and data sources the failed release added: it
does not delete one because its file no longer names it. A kept rule still runs and can alert; a
silence in Grafana quiets it until a later release that has the same rule takes it over.

A replaced unit is enabled again only when the install had enabled it; when that fails, it is a
`[WARN]`, since the stack is back.

3.0.0 changed what a way back to 2.2.0 needs; see
[The way back to 2.2.0](repair.md#the-way-back-to-220).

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
