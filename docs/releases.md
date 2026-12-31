# Releases

The host installs only releases the owner sealed. A seal is a second, signed tag that the owner sets
by hand after publishing, with a key that stays offline. This page says how a release reaches the
host, how to stop one, and which commands and files belong to that.

| You want to | Read |
|---|---|
| know what the host checks and how it installs or undoes a release | [release-checks.md](release-checks.md) |
| repair the updater or the stack, record a release by hand, change the release key, go back to 3.1.0 | [repair.md](repair.md) |

## How a release reaches the host

```mermaid
flowchart TD
  A["Release pull request<br>is merged"] --> B["GitHub Actions builds<br>and drafts the release"]
  B --> C["Owner checks the draft<br>and publishes it"]
  C --> D["Owner seals it with<br>the offline key"]
  D --> E{"04:57 on the host:<br>is the seal good?"}
  E -->|no seal| N["Not installed: a warning for<br>two nights, then an error"]
  E -->|a bad seal| F["Error, nothing is installed"]
  E -->|yes| G{"Major release?"}
  G -->|yes| H["Reported; waits<br>for --apply by hand"]
  G -->|no| L{"Preflight: does it<br>fit the host?"}
  L -->|no| M["Not installed; tested<br>again the next night"]
  L -->|yes| I["Install,<br>health gate"]
  I -->|healthy| J["Installed"]
  I -->|not healthy| K["Rolled back"]
```

1. A release pull request `chore/release-X.Y.Z` sets `VERSION` and the CHANGELOG section. The
   owner merges it.
2. GitHub Actions builds the release and drafts it on that merge commit.
3. The owner checks the draft and publishes it; GitHub then creates the tag `vX.Y.Z`.
4. The owner seals it with the standard's seal tool: an annotated tag `seal/vX.Y.Z` on the same
   commit, signed with the offline release key, with the message `jelly-stack vX.Y.Z`.
5. At 04:57 the host's updater finds the newest sealed release and checks its seal. A release
   without a seal is not installed. A seal that fails a check is an `[ERROR]`, and nothing is
   installed.
6. A major is only reported. It waits until the owner installs it with `--apply`.
7. A patch or minor release is tested against the host first, the preflight. One it refuses is not
   installed, and the next night tests it again.
8. A release that passes is installed. The health gate, a check of the running stack, decides: a
   stack that is not healthy goes back to the previous release.

A host starts with one release
[recorded by hand](repair.md#recording-a-release-by-hand); after that it changes only through sealed
releases.

## What gets installed

The host installs the newest sealed release above the installed one, in the same major version. It
skips the releases in between.

| Case | What the nightly run does |
|---|---|
| A newer major | Reports it as a `[WARN]`, from the seventh night as an `[ERROR]`. A major needs steps by hand |
| A release with no seal, or a seal with no release | `[WARN]` for two nights, then `[ERROR]`. Seal it, or skip it |
| The file `/etc/jelly-stack/hold` exists | Installs nothing. From the seventh night that is an `[ERROR]`, so a freeze cannot stay quiet |
| The release is on the skip list, `/etc/jelly-stack/skip` | Passes it over |
| The release is on the failed list, `/var/lib/jelly-stack/failed` | Never tries it again until you delete its line |
| A seal fails a check | `[ERROR]` every night; the run stops and checks no release below it |

- **The skip list** holds one `jelly-stack vX.Y.Z` per line. A `#` starts a comment, on its own line
  or after the words. A line that names no release, such as `jelly-stack 1.1.0`, is an `[ERROR]` and
  holds everything like the hold file until it is fixed.
- **A seal that fails a check:** find out who made it, then add the release to the skip list.
- **Never move or delete a seal:** the host stops on a moved tag it has seen. If `seen-tags` is
  lost, the next run checks the installed release again and writes its tags back.

## Making a release

[CONTRIBUTING.md](https://github.com/Ochsyp/jelly-stack/blob/main/CONTRIBUTING.md#releasing), Releasing,
gives the steps. The standard's seal tool checks the release before it seals, and pushes
`seal/vX.Y.Z` itself; no one tags or seals by hand. What this host adds:

- **Seal within two nights of publishing,** before the host's warning becomes an `[ERROR]`. The
  maintainer's audit
  ([SECURITY.md](../SECURITY.md#automated-checks)) warns after the publish and fails
  after 24 hours.
- **The next night** the host checks the seal again and, for a patch or minor release, installs it.
  A major waits for `--apply`, after you read its `### Migration` notes.
- **A seal on the wrong commit** is never moved or deleted: add the release to the host's skip list
  and ship X.Y.(Z+1).

The releases up to 2.0.1 were sealed by hand with the same offline key. Their seals stay valid,
and the host checks them like any other.

## Stopping a release

What to do depends on how far the release got. In each case, then ship X.Y.(Z+1).

**Published, not sealed:**

1. Do not seal it, and tick **Set as a pre-release** on GitHub, so the maintainer's audit stops
   asking for its seal. Leave the GitHub release and its tag in place.
2. On the host, add `jelly-stack vX.Y.Z` to `/etc/jelly-stack/skip` within two nights; its notice
   then ends.

**Sealed, not installed yet:** before 04:55, do one of the two. Both bind the nightly run only:
`--apply` goes past them.

- Create the hold file with `sudo touch /etc/jelly-stack/hold`. Remove it once X.Y.(Z+1) is sealed.
- Add the release to the skip list.

**Installed:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` goes back to the
previous release and puts this one on the failed list, so it is not installed again.

- The stack need not be healthy, but the containers Squid's config names must run
  ([Rollback](release-checks.md#rollback)). The previous release must pass the seal check and the
  preflight again.
- Right after a major it refuses, because it never goes below the last major installed by hand. For
  4.0.0, see [The way back to 3.1.0](repair.md#the-way-back-to-310).
- It goes back one release only, and not while an install is unfinished or needs a repair.

A release on the skip list or the failed list stays there until you delete its line.

## Pinned images

Most images track `:latest`, and the 05:07 container update pulls them. Four are pinned by version
and digest instead, and only a release of this repository moves them:

- youtube-manager and its token provider, together with the database change or the plugin that
  needs them;
- cAdvisor, which runs privileged, and Alloy, which holds the Docker socket: a bad image of
  either could take over the host.

What the nightly run does with a pinned image:

- The preflight pulls a new pin ([check 25](release-checks.md#the-preflight)), and the install
  recreates its containers.
- After it recreated the containers, the container update removes every other untagged digest of a
  pinned repository, because Docker's own prune can leave those behind. It never removes the pinned
  image, a tagged one or one a container uses. An image it cannot remove is a `[WARN]`.
- That can also remove a new pin whose install still waits. The next preflight pulls it again.

[CONTRIBUTING.md](https://github.com/Ochsyp/jelly-stack/blob/main/CONTRIBUTING.md#pinned-images)
says how a pin moves.

## Commands

| Command | Does |
|---|---|
| `sudo /usr/local/lib/jelly-stack/update-release.sh --check` | The nightly check, by hand. Exit 0: `Release check complete`. Exit 75: a release waits, for example for the install window; a `[WARN]`, no completion line |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --preflight vX.Y.Z` | Test a sealed release against this host; installs nothing. Exit 0 passed, 1 refused, 75 waiting |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --status` | What is installed, held, skipped or failed, and the last preflight; changes nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z` | Check the seal and record the version, on a host with [none recorded](repair.md#recording-a-release-by-hand) |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --apply vX.Y.Z` | Install a sealed release newer than the installed one, a major too, also under the hold file. Outside 04:55-07:00, set a Grafana silence first |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` | Go back to the previous release, never below the floor, the last major installed by hand, and put the current one on the failed list. Runs like `--apply` |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --health` | The health gate on the stack as it runs: every container running, and healthy when it has a health check; changes nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --recover` | Finish or undo an install a power cut stopped, as the boot unit does; without one it does nothing |
| `sudo /usr/local/lib/jelly-stack/update-release.sh --record vX.Y.Z --component image-backup` | Record the release checked out in `/opt/image-backup`, at image-backup's switch-on |

`--apply` runs as a transient systemd unit, so a closed terminal cannot stop it.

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
| `/etc/systemd/system/docker-waits-for-mounts.service` | Holds Docker back at boot until the data disks have mounted; installed and enabled like the other units, with its link in `docker.service.wants/` |
| `/var/lib/jelly-stack/apply-detail` | The last install's tool output; root only |
| `/var/lib/jelly-stack/kept/` | Host copies a release replaced with a tracked file |
| `/var/lib/jelly-stack/seen-tags` | Every verified tag and the object it names |
| `/var/lib/jelly-stack/notices` | The night each open warning was first raised |
| `/var/lib/jelly-stack/failed`, `history` | Failed installs, and every record and install |
| `/var/lib/jelly-stack/alert-path-watchdog/` | The alert path watchdog's state: the parts of an open alarm, the count of failed sends and the day of the last `.env` error |
| `/var/lib/jelly-stack/media-check/` | The media check's state: since when something is wrong, the day of its last daily line, and the switch for Tdarr |
| `/var/lib/jelly-stack/media-search/` | The media search's state: its three switches, today's searches and tests, paused sources, last searches, empty downloads, and how long each download has received nothing |
| `/var/lib/jelly-stack/picture-check/` | The picture check's state: its switches, what it found, the downloads it started, and where the old files were; root only |
| `/var/lib/jelly-stack/download-guard/` | The download guard's state: its switch, and since when and why the downloads are paused; root only |
| `/var/lib/jelly-stack/subtitle-check/` | What the subtitle check found and repaired, with the names of the films, and its two switches; root only |
| `/var/lib/jelly-stack/preflight-result` | The last preflight: version, outcome and time; `unfinished` while one runs or after one stopped |
| `/var/lib/jelly-stack/preflight-detail` | The last preflight's problems and tool output; root only |
| `/var/log/update-release.log` | The log |

## image-backup

The updater can keep image-backup, the nightly disk image tool, up to date as a second component.
It is off until `/etc/jelly-stack/image-backup.remote` names image-backup's repository; without
that file nothing changes. Once on, each nightly run does three things before the stack's part:

1. **It takes the newest release in the installed major.** One of two signatures must be good:
   - the release tag `vX.Y.Z` is itself an annotated tag signed with the release key, with the
     message `image-backup vX.Y.Z`;
   - or a `seal/vX.Y.Z` tag says so.

   A major is only reported; the skip list, the failed list and the hold file apply.
2. **It checks the release out** in `/opt/image-backup`, only while no backup holds
   `/run/image-backup.lock`. Otherwise it waits a night.
3. **It tries the release:** `bash -n` on the script, then `image-backup -h`, then
   `image-backup --version`, which must print `image-backup X.Y.Z`. On a failure it checks out the
   previous release again, puts the new one on the failed list and logs an `[ERROR]`.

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
