<!-- doc-check: runbook -->
# The bootstrap: moving the host onto the release path

This runbook moves a host, once and in place, from the files it ran before the import to a
root-owned git checkout of a sealed release. The host joined the release path this way, and
since then it changes only through sealed releases, as [releases.md](releases.md) describes.

The runbook:
- checks the seal by hand;
- installs the release updater;
- adopts `/srv/jelly-stack` as a checkout, after you review every change git would make;
- builds the host-only files from the values the host runs today;
- keeps a root-only copy of everything the checkout replaces;
- applies the release in one sitting, with a check after every step;
- records the release for the updater.

Git takes over only the files the repository tracks. Everything git ignores stays as it is:
- `.env`, `cloudflared/config.yml` and the tunnel credentials;
- the certificates and every app's data;
- the loop images and the `youtube-manager` folder with its database;
- image-backup's link or old copy, and the community dashboards.

Values only this host knows stay in your own host note, never in this repository:
- its old copies and the form of its firewall unit;
- the import snapshot's blob ids;
- the checks for the VPN that carries its egress;
- its earlier by-hand steps.

## The way through

```mermaid
flowchart TD
  A["Parts 0 to 3: prepare, check the seal,<br>adopt the checkout"] --> B["Part 4: review what<br>the checkout would change"]
  B --> C{"A finding?"}
  C -->|yes| D["Step 4.8: decide"]
  D -->|nothing to do, or<br>accept the loss| E
  D -->|keep it: put it into<br>a new release first| A
  C -->|no| E["Parts 5 and 6: host files,<br>preflight, backup"]
  E --> F["Part 7: apply the release<br>in one sitting"]
  F --> G{"Every check passed?"}
  G -->|no| H["Fix the cause, or Rollback"]
  G -->|yes| I["Part 8: the next morning"]
  I --> J["Part 9: clean up"]
```

Copy this list into your host note and tick off each part:

- [ ] [Part 0](#part-0-before-you-start): time, last backup, tools, the host's state, secrets.
- [ ] [Part 1](#part-1-trust-and-access): the trust anchor and access to the repository.
- [ ] [Part 2](#part-2-fetch-and-verify): the clone, the seal, the helpers, the updater.
- [ ] [Part 3](#part-3-adopt-the-index): `/srv/jelly-stack` becomes a checkout; no file changes.
- [ ] [Part 4](#part-4-review-what-the-checkout-would-change-read-only): what the checkout would
  change, read-only.
- [ ] [Part 5](#part-5-host-requirements): `.env`, the host-only files, the preflight.
- [ ] [Part 6](#part-6-back-up-what-the-checkout-replaces): a root-only copy of what is replaced.
- [ ] [Part 7](#part-7-apply-the-release-one-sitting-after-0715-and-ending-by-0230): the release goes
  in, in one sitting.
- [ ] [Part 8](#part-8-the-next-morning-after-0700): the first night's checks.
- [ ] [Part 9](#part-9-clean-up-after-part-8-passed): the old copies go.

The [Rollback](#rollback) brings the old files and services back and says what stays, and [Afterwards](#afterwards) says what stays to do.

## How to use this runbook

- Every block runs in bash on the host, as your normal login user. `sudo` marks each command
  that needs root.
- Read this runbook at the tag of the release you install: its expected results are that
  release's.
- In the commands, `OWNER` stands for the repository's account. `REL` holds the release, for
  example `v3.0.1`; step 2.3 writes it, with its commit `C`, into a file every later session
  reads. Read the `### Migration` notes of the release you use first.
- Steps 1.4 to 2.4 set the shell variables `SSHCMD`, `REL`, `S` and `C`, which only that shell
  keeps. Run them in one session. If it ends, set them again before you go on, as those steps
  do:
  - `SSHCMD` and `REL` as in step 1.4;
  - `S=/root/jelly-bootstrap/staging`;
  - `C` as in step 2.2, once the clone exists.
- From step 2.3 on, start every session with:

  ```bash
  cd /srv/jelly-stack && . ~/jelly-bootstrap/helpers.sh && . ~/jelly-bootstrap/release
  ```

  The helpers come from the verified release; step 2.3 writes them. They define:
  - `G`: git as the owner of `/srv/jelly-stack`, which is root from Part 3 on. Use `G` for every
    git command there, never plain `git`.
  - `WORK` (`~/jelly-bootstrap`): work files, no secrets.
  - `BAK` (`/root/jelly-bootstrap`): root-only backups. Its copy of `.env` holds secrets, so it
    stays root-only and never leaves the host.
  - `substance`, `mask` and the other functions the steps use (see `bootstrap-helpers.sh`).
- **Parts 0 to 6 change nothing the stack runs.** Part 1 adds `/etc/jelly-stack`, and Part 2 the
  updater, which nothing runs yet. Part 3 gives `/srv/jelly-stack` to root and adds `.git`. You
  can stop after any of their steps, and the stack runs on as today.
- **Part 7 changes the running stack.** Do it in one sitting, inside tmux, with two windows.
  Start it with `tmux new -s bootstrap`. Ctrl-b c opens the second window, called the second
  session here, and Ctrl-b n switches between them. After a dropped SSH connection, log in again
  and run `tmux attach -t bootstrap`. Run the Rollback inside tmux too.
- Every step that changes something ends with a check. When a check fails, stop: fix the cause,
  or roll back (see "Rollback").

## Rules that protect the host

- **Never print `.env`.** Never run `cat`, `less` or `diff` on it. Never run
  `docker compose config` without `-q` or `--services`: it prints the tunnel token, the passwords
  and the webhook. The commands here print key names and counts only.
- **In `/srv/jelly-stack`, run only the git commands in this runbook.** Never run any of these:
  - `git clean`, with any flags;
  - `git stash` or `git reset --hard`;
  - `git checkout -f`, `git switch`, or `git checkout <branch or commit>`.

  They delete or overwrite host files that git does not track.
- **Never run a bare `docker compose up -d`.** Name the services. A bare `up` recreates every
  service that differs from what runs.
- **Never delete the community dashboards by hand:** Grafana then deletes those dashboards.
- **Keep backups outside `/srv/jelly-stack`.** Grafana loads every `.yaml`, `.yml` and `.json`
  under `grafana/provisioning`, and nginx every `.conf` in `nginx/conf.d`.
- **Never run a firewall script in your own shell,** and never press Ctrl-C in, or close, a
  session while one runs.
  - The host's old script flushes `DOCKER-USER` first, so a run stopped halfway leaves container
    egress unfiltered.
  - Run it through `systemctl restart update-firewall`, which systemd finishes even when your
    session ends, and check the chain with `fw_closed` afterwards.
- **Never run the updater's `--apply` or `--rollback` during the bootstrap.**

## Part 0. Before you start

### 0.1 Plan the time

- **Parts 0 to 6:** any time, outside 06:00-06:30, when the host update holds apt.
- **Part 7:** start after 07:15, and finish by 02:30. That keeps it clear of:
  - the mute windows, 02:55-04:30 and 04:55-07:00;
  - the 03:00 image backup;
  - the jobs at 05:07 and 06:00.

  The image copy in step 7.2 takes 10 to 30 minutes, then the sitting takes about two hours.
  The 03:00 backup does not use the docker lock: if the sitting runs past 03:00, it images the
  half-moved system.
- **Part 8:** the next morning, after 07:00. Part 9 follows once Part 8 has passed.

### 0.2 Check that the last image backup finished

```bash
sudo grep -E '^\[INFO\] +\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] Backup finished successfully$' /var/log/image-backup.log | tail -n 1
```

Check: the line carries the date of the last 03:00 run. If it does not, wait for a night with a
successful backup.

### 0.3 Check space and tools

```bash
df -h /srv/jelly-stack /root "$HOME"
command -v git curl python3 sha256sum flock tar awk sed tmux ssh ssh-keygen ssh-keyscan
git --version; ssh -V; sudo docker compose version; sudo docker version -f '{{.Server.Version}}'
systemctl --version | head -n 1
sudo docker compose --help | grep -q -- '--dry-run' && echo 'dry-run: available'
```

Check:
- each file system has at least 1 GB free;
- `command -v` prints twelve paths;
- git 2.35 or later, OpenSSH 8.8 or later, the Compose plugin 2.8.0 or later, systemd 244 or
  later.

Write the versions into your host note.

If git or tmux is missing, run `sudo apt-get install -y git tmux`, outside 06:00-06:30.
Then run your host note's checks for the VPN that carries the host's egress, and its kill
switch. Parts 7 and 8 run them again. If the VPN is not connected with its kill switch on, stop.

### 0.4 Check that the host is in the state this runbook expects

**Cron:** before the switch in step 7.6, so the stack's jobs are still in root's crontab.

```bash
ls -d /srv/jelly-stack/.git /srv/jelly-stack/.gitignore /srv/jelly-stack/host /srv/jelly-stack/VERSION \
  /srv/jelly-stack/compose.yaml /srv/jelly-stack/compose.yml \
  /srv/jelly-stack/docker-compose.override.yml /srv/jelly-stack/docker-compose.override.yaml \
  /etc/jelly-stack /var/lib/jelly-stack /usr/local/lib/jelly-stack /etc/cron.d/jelly-stack \
  /etc/systemd/system/update-release-recover.service /etc/systemd/system/docker-waits-for-mounts.service \
  2>/dev/null
sudo docker compose ls
sudo grep -rIlE '/srv/jelly-stack/(update-|squid-watchdog|pihole-exporter-watchdog|crontab|fstab)' \
  /etc /var/spool/cron /usr/local 2>/dev/null
sudo find /etc /usr/local -lname '/srv/jelly-stack/*' 2>/dev/null
readlink -f /etc/fstab
stat -c '%F' /srv/jelly-stack/youtube-manager
stat -c '%U:%G %a' /srv/jelly-stack
```

Checks:
- **The `ls` prints nothing.** A `.git`, `.gitignore`, `host` or `/etc/jelly-stack` means an
  earlier attempt: stop and look first. A `compose.yaml` or `compose.yml` would win over
  `docker-compose.yml`, and an override file merges into every compose command: stop.
- **`docker compose ls`** shows one project, `jelly-stack`, with
  `/srv/jelly-stack/docker-compose.yml`.
- **The `grep`** prints at most `/var/spool/cron/crontabs/root` and
  `/etc/systemd/system/update-firewall.service`.
- **The `find`** prints at most the `update-firewall.service` links in `/etc/systemd/system`.
- **Write down anything else** the `grep` or the `find` prints: it also calls the old script
  paths, and you must switch it in Part 7 too.
- **`readlink -f /etc/fstab`** prints `/etc/fstab`, and `stat -c '%F'` prints `directory`.
- **The last line** shows who owns the tree. Write it into your host note: the Rollback gives the
  folder back to that owner.

Then the backup image's state, which the release's cron line and `host/required-paths` expect:

```bash
stat -c '%U %a %n' / /mnt /mnt/media
sudo stat -c '%U:%G %a %n' /mnt/media/.image-backup
sudo ls -A /mnt/media/.image-backup
sudo crontab -l | grep -v '^[[:space:]]*#' | grep -c ' /mnt/media/\.image-backup/pi\.img$'
readlink -f /usr/local/sbin/image-backup
readlink /srv/jelly-stack/image-backup || stat -c '%F' /srv/jelly-stack/image-backup
/usr/local/sbin/image-backup --version
grep -cE 'target: /(data/)?media/\.image-backup$' /srv/jelly-stack/docker-compose.yml
```

Checks:
- **Ownership.** Root owns `/`, `/mnt` and `/mnt/media`, each `755` (or `1775` for a sticky
  `/mnt/media`). `.image-backup` is `root:root 700`.
- **The folder** lists `pi.img` and its weekly copies, and no subfolder. A subfolder, such as
  step 0.5's `old`, is a half-done replacement of the image: finish or undo it first.
- **The crontab count is 1**, and the link points to `/opt/image-backup/image-backup`.
- **`/srv/jelly-stack/image-backup`** is a link to `/opt/image-backup`, or a folder (an old copy,
  which Part 9 moves aside), or absent. `.gitignore` covers it in each case.
- **`--version`** prints `image-backup` and its version.
- **The mask count is 6 or 0.** 6: the host already carries the masks over the image folder. 0:
  step 7.9 adds the six services that mount the media disk.

### 0.5 The secrets the backup image exposed

The image of the system disk and its weekly copies hold `.env` and every key of the host. Two
things held while the image lay where containers could reach it:
- every container that mounts the media disk could read it, before it moved into the root-only
  `.image-backup` with the read-only masks;
- Jellyfin, which runs as root, could read it even after the move;
- some containers could also change it.

So treat every secret in it as exposed. Do this once, after the masks are in and before step
7.2, whose copy of the image must not be one of the old ones:

1. **Change the secrets:**
   - the tunnel token and its credentials;
   - the Jellyfin API key and the Pi-hole password;
   - the Discord webhook and Grafana's admin password;
   - the API keys of the apps;
   - any other key or password the host holds.

   Each one in the place that issues it, then in `.env` or the app.
2. **Replace the image and its weekly copies,** so that none holds an old secret or a change made
   while containers could write to it. Start between 07:00 and 23:00, with room for two more
   images, inside tmux. These commands are for image-backup 3.0.0 or later.

   Move them aside:

   ```bash
   sudo flock -n /run/image-backup.lock sh -c 'install -d -m 0700 /mnt/media/.image-backup/old && mv /mnt/media/.image-backup/pi*.img /mnt/media/.image-backup/old/'; echo $?
   ```

   Then build a new image from the live system, with the options of the 03:00 line plus `-i`:

   ```bash
   sudo /usr/local/sbin/image-backup -o "--exclude=/srv/jelly-stack/downloads/downloads.img" -i /mnt/media/.image-backup/pi.img
   ```

   A `1` from the first command means a backup holds the lock: try again later. The build holds
   the same lock from start to end, so it must end well before 03:00: a 03:00 run that finds the
   lock taken exits 75 and pages.
3. **When the build ends with `Backup finished successfully`,** check its last three lines before
   the next run writes to the log. The date comes from the last line, so a build that ends after
   midnight, or a check the next day, still matches:

   ```bash
   d=$(sudo tail -n 1 /var/log/image-backup.log | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -n 1); echo "$d"; sudo tail -n 3 /var/log/image-backup.log | grep -cE "^\[INFO\] +\[$d [0-9:]{8}\] (Wrote weekly copy /mnt/media/\.image-backup/pi\.$d\.img|Run summary: total_s=.*|Backup finished successfully)$"
   ```

   Check: the build's date, then `3`, for that day's weekly copy, the run summary and the success
   line. Anything less: keep the old images and find out why. With `3`, delete the old images:

   ```bash
   sudo sh -c 'rm -- /mnt/media/.image-backup/old/*.img && rmdir /mnt/media/.image-backup/old'
   ```

   If the build fails, put the old images back before 02:55 and try another day. This also
   removes what the failed build left, `pi.img.partial` or `pi.img.inprogress`, so that the next
   run does not take the old image for a run that was cut off:

   ```bash
   sudo flock -n /run/image-backup.lock sh -c 'rm -f /mnt/media/.image-backup/pi.img.partial /mnt/media/.image-backup/pi.img.inprogress && mv -f /mnt/media/.image-backup/old/pi*.img /mnt/media/.image-backup/ && rmdir /mnt/media/.image-backup/old'
   ```

Write into your host note when you did this. Step 0.4's `ls` shows no subfolder once it is done. Part 8 asks you to change the apps' API keys once more, for a different reason.

### 0.6 Create the work folders

```bash
install -d -m 700 ~/jelly-bootstrap && sudo install -d -m 700 /root/jelly-bootstrap
ls -ld ~/jelly-bootstrap; sudo ls -ld /root/jelly-bootstrap
```

Check: both folders show `drwx------`.

## Part 1. Trust and access

The host trusts the release key through a file only root writes. In this runbook it reads the
repository over SSH with its own read-only deploy key, which works for a public repository too.
It checks GitHub's host key against a pinned copy.

### 1.1 The trust anchor

On your workstation, print the public half of the release key and its fingerprint. Keep the
fingerprint where you can read it next to the host's screen, through a second channel such as
your phone:

```bash
ssh-keygen -lf RELEASE_KEY.pub
cat RELEASE_KEY.pub
```

On the host, write the anchor with the public key, which starts with `ssh-ed25519 AAAA`:

```bash
sudo install -d -m 755 -o root -g root /etc/jelly-stack
echo 'maintainer namespaces="git" ssh-ed25519 AAAA...' | sudo tee /etc/jelly-stack/allowed_signers
sudo chmod 644 /etc/jelly-stack/allowed_signers
awk '{ print $3, $4 }' /etc/jelly-stack/allowed_signers | ssh-keygen -lf -
stat -c '%U:%G %a %n' /etc/jelly-stack /etc/jelly-stack/allowed_signers
```

Check:
- the file holds one line;
- the fingerprint equals the workstation's, character by character;
- the owners and modes are `root:root 755` and `root:root 644`.

### 1.2 The repository and the deploy key

```bash
echo 'git@github.com:OWNER/jelly-stack.git' | sudo tee /etc/jelly-stack/remote
sudo ssh-keygen -q -t ed25519 -N '' -C 'jelly-stack updater, read-only' -f /etc/jelly-stack/deploy_key
sudo stat -c '%U:%G %a %n' /etc/jelly-stack/deploy_key
sudo cat /etc/jelly-stack/deploy_key.pub
```

Check: the address prints back, and the key is `root:root 600`. On GitHub, open the repository's
Settings, Deploy keys, **Add deploy key**:
- the title `release updater`;
- the public key the last command printed;
- **Allow write access** left unticked.

The key reads this one repository and cannot push. After the bootstrap, a host of a public
repository moves to HTTPS and drops the key, as
[repair.md](repair.md#switching-the-host-to-https) says.

### 1.3 GitHub's host key

```bash
ssh-keyscan -t ed25519 github.com 2>/dev/null | sudo tee /etc/jelly-stack/known_hosts
sudo chmod 644 /etc/jelly-stack/known_hosts
ssh-keygen -lf /etc/jelly-stack/known_hosts
```

Check:
- one line;
- the fingerprint is `SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU`, the Ed25519 key on
  GitHub's page "GitHub's SSH key fingerprints". Compare it with that page as well, opened on
  another device.

If it differs, delete the file and stop.

### 1.4 The host can read the release

```bash
SSHCMD='ssh -F /dev/null -o IdentitiesOnly=yes -o IdentityFile=/etc/jelly-stack/deploy_key -o UserKnownHostsFile=/etc/jelly-stack/known_hosts -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes -o BatchMode=yes'
REL=vX.Y.Z   # the release you install
sudo env GIT_SSH_COMMAND="$SSHCMD" git ls-remote --tags "$(cat /etc/jelly-stack/remote)" | grep -E "/$REL(\^\{\})?\$"
```

Check: three lines, with your release for `$REL`:
- `refs/tags/seal/$REL`;
- `refs/tags/seal/$REL^{}`, whose commit equals the one on the next line;
- `refs/tags/$REL`.

A fourth line, `refs/tags/$REL^{}`, appears when the release tag is itself annotated; then
its commit is the one to compare.

A `Permission denied (publickey)` means GitHub does not have the deploy key yet. A
`Host key verification failed` means the pinned key does not match: stop.

## Part 2. Fetch and verify

### 2.1 Clone without a checkout

```bash
sudo env GIT_SSH_COMMAND="$SSHCMD" git clone --no-checkout "$(cat /etc/jelly-stack/remote)" /root/jelly-bootstrap/staging
sudo git -C /root/jelly-bootstrap/staging fsck --no-progress && echo 'fsck: OK'
```

Check: the clone ends with `done.`, and `fsck: OK`.

### 2.2 Check the seal by hand

```bash
S=/root/jelly-bootstrap/staging
sudo git -C "$S" -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile=/etc/jelly-stack/allowed_signers verify-tag "seal/$REL"
sudo git -C "$S" cat-file -p "seal/$REL" | sed -n '1,3p;/^$/{n;p;q}'
C=$(sudo git -C "$S" rev-parse "$REL^{commit}"); echo "$C"
sudo git -C "$S" rev-parse "seal/$REL^{commit}"
sudo git -C "$S" merge-base --is-ancestor "$C" origin/main && echo 'on main'
sudo git -C "$S" show "$C:VERSION"
```

Check, line by line:
1. `Good "git" signature for maintainer with ED25519 key SHA256:` and the fingerprint from step
   1.1.
2. `object` and the commit of the next lines, `type commit`, `tag seal/$REL`, then the message
   `jelly-stack $REL`.
3. The two `rev-parse` lines print the same commit.
4. `on main`.
5. The release's number, without the `v`.

Anything else: stop, and seal nothing new until you know why.

### 2.3 The helpers and the release file

```bash
sudo git -C "$S" show "$C:docs/bootstrap-helpers.sh" > ~/jelly-bootstrap/helpers.sh
printf 'REL=%s\nC=%s\n' "$REL" "$C" > ~/jelly-bootstrap/release
cd /srv/jelly-stack && . ~/jelly-bootstrap/helpers.sh && . ~/jelly-bootstrap/release
type G acl_values fw_closed grafana_rules held mask mon_url prom_query prom_ready prom_targets snap_targets stale_mounts substance with_host >/dev/null && echo 'helpers: loaded'
```

Check: `helpers: loaded`.

### 2.4 Install the updater

```bash
sudo install -d -m 755 -o root -g root /usr/local/lib/jelly-stack
sudo git -C "$S" show "$C:host/update-release.sh" | sudo install -o root -g root -m 0755 /dev/stdin /usr/local/lib/jelly-stack/update-release.sh
sudo git -C "$S" show "$C:host/update-release.sh" | sudo cmp - /usr/local/lib/jelly-stack/update-release.sh && echo 'updater: installed'
stat -c '%U:%G %a' /usr/local/lib/jelly-stack/update-release.sh
```

Check: `updater: installed` and `root:root 755`. cron does not run it before step 7.6.

## Part 3. Adopt the index

Nothing the stack runs changes here: the files on disk stay the host's, and git only learns
what the release holds.

### 3.1 Give the folder to root and move `.git` in

```bash
if [ -e /srv/jelly-stack/.git ]; then echo 'STOP: /srv/jelly-stack/.git exists'; else
  sudo chown root:root /srv/jelly-stack &&
  sudo mv /root/jelly-bootstrap/staging/.git /srv/jelly-stack/.git &&
  sudo rmdir /root/jelly-bootstrap/staging && echo 'moved'
fi
stat -c '%U:%G' /srv/jelly-stack
sudo find /srv/jelly-stack/.git ! -user root | head -n 3
sudo find /srv/jelly-stack/.git /srv/jelly-stack/.git/config -maxdepth 0 -perm /022
G rev-parse --show-toplevel
```

Check: `moved`, then `root:root`; both `find` commands print nothing; then `/srv/jelly-stack`.
Only the folder itself changes owner. The files in it keep theirs until step 7.5.

### 3.2 Detach HEAD at the release

```bash
G update-ref --no-deref HEAD "$C" && G update-ref -d refs/heads/main && echo 'detached'
G symbolic-ref -q HEAD || echo 'HEAD: detached'
[ "$(G rev-parse HEAD)" = "$C" ] && echo 'HEAD: the release'
G for-each-ref --format='%(refname)'
```

Check: `detached`, `HEAD: detached` and `HEAD: the release`. The refs are:
- `refs/remotes/origin/HEAD` and `refs/remotes/origin/main`;
- `refs/tags/seal/$REL` and `refs/tags/$REL`;
- any other tag the repository has.

### 3.3 Fill the index

`read-tree` writes only `.git/index`. No file in the stack changes.

```bash
G read-tree HEAD
G ls-files | wc -l; G ls-tree -r --name-only HEAD | wc -l
```

Check: both counts are equal.

### 3.4 Put `.gitignore` on disk first

Git reads ignore rules only from files on disk. Without `.gitignore`, `git status` lists `.env`,
the app data and the loop images, and walks every data folder.

```bash
if [ -e /srv/jelly-stack/.gitignore ]; then echo 'STOP: a .gitignore exists'; else
  G checkout -- .gitignore && echo 'checked out'
fi
G diff --quiet -- .gitignore && echo '.gitignore: as in the release'
G check-ignore -v .env
```

Check: `checked out` and `.gitignore: as in the release`. The last line names the `.env*` rule in
`.gitignore`; it prints the rule and the name, never the content.

## Part 4. Review what the checkout would change (read-only)

The index holds the release; the files on disk are still the host's. In `G diff -R`, lines that
start with `-` are the host's and go, and lines that start with `+` are the release's and come.

`substance` shows only changed lines that are not comments or blank. `mask` hides:
- URL passwords and webhook paths;
- the rest of a line after a token, password or key name;
- anything shaped like the tunnel token or an API key.

When a `-` and a `+` line look the same after `mask`, they differ in the hidden part. Compare
them without `| mask` while nobody else can see the screen, and paste that output nowhere.

### 4.1 Sort the status

```bash
G status --porcelain --untracked-files=all > "$WORK/status.txt"
echo '== 1'; grep -vE '^( M| D|\?\?) ' "$WORK/status.txt"
echo '== 2'; awk '$1 == "D" { print $2 }' "$WORK/status.txt" |
  grep -vE '^(\.editorconfig|\.gitattributes|\.gitleaksignore|\.shellcheckrc|\.yamllint|CHANGELOG\.md|CONTRIBUTING\.md|LICENSE|README\.md|SECURITY\.md|VERSION|grafana/provisioning/dashboards/community/README\.md|grafana/provisioning/plugins/\.gitkeep)$|^(\.githooks|\.github|ci|docs|examples|host|scripts)/|\.example$'
echo '== 3'; awk '$1 == "??" { print $2 }' "$WORK/status.txt" |
  grep -vxE 'crontab|fstab|update-containers\.sh|update-host\.sh|update-firewall\.sh|update-firewall\.service|squid-watchdog\.sh|pihole-exporter-watchdog\.sh|docker-compose\.yml\.before'
echo '== 4'; awk '$1 == "M" { print $2 }' "$WORK/status.txt" |
  grep -vxE 'docker-compose\.yml|squid/squid\.conf|prometheus/prometheus\.yml|nginx/nginx\.conf|nginx/conf\.d/(bazarr|grafana|jackett|jellyfin|pihole|prowlarr|proxy-params|qbittorrent|radarr|seerr|sonarr|tdarr|youtube-manager)\.conf|grafana/provisioning/alerting/(contactpoints|mutetimes|rules)\.yaml|grafana/provisioning/dashboards/dashboards\.yml|grafana/provisioning/dashboards/jelly-stack/jelly-stack-(home|logs)\.json|loki/loki-config\.yml|promtail/promtail-config\.yml'
echo '== 5'; G ls-files --others --ignored --exclude-standard -- grafana/provisioning nginx/conf.d
echo '== 6'; G ls-files | while IFS= read -r p; do d=$(dirname "$p")
  while [ "$d" != . ]; do [ -L "$d" ] && echo "SYMLINK PARENT: $d"; d=$(dirname "$d"); done; done | sort -u
echo '== 7'; awk '$1 == "D" { print $2 }' "$WORK/status.txt" | while IFS= read -r p; do
  if [ -e "$p" ] || [ -L "$p" ]; then echo "IN THE WAY: $p"; fi
  d=$(dirname "$p"); while [ "$d" != . ]; do
    if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then echo "IN THE WAY: $d"; fi; d=$(dirname "$d"); done
done | sort -u
```

What each section must show:

1. **Nothing.** Any other status code is a type change or a conflict: stop. `T` means a link or a
   folder where the release has a file.
2. **Nothing.** The `D` lines are files the release adds: docs, `ci/`, examples, `host/`,
   `scripts/`, `VERSION` and the `.example` templates. Any other `D` is a config file the release
   has and the host lacks. Read it with `G show HEAD:<path>` and decide whether you want it.
3. **Nothing.** The expected `??` lines are:
   - the eight old root copies, which Part 9 moves;
   - a `docker-compose.yml.before` from an earlier by-hand step, which Part 9 moves too.

   The checkout leaves every untracked path alone, except one that section 7 names. An untracked
   file in `nginx/conf.d` or `grafana/provisioning`, or a compose file, stays live config: read
   it and decide. Note the others for later.
4. **Nothing,** or files from step 4.4 whose `substance` is empty. `README.md` or `.env.example`
   may show up here too; nothing on the host reads them.
5. **Only the community dashboards,** `grafana/provisioning/dashboards/community/*.json`. Any
   other `.yaml`, `.yml`, `.json` or `.conf` here is loaded although git ignores it: read it and
   decide.
6. **Nothing.** A tracked file below a symbolic link makes the checkout replace that link with a
   real folder. For example, a `prometheus` folder that links to another disk: Prometheus would
   then start on an empty database. Stop.
7. **Nothing.** A `D` path is in the way when it exists, or when a parent of it is a file or a
   link. The checkout deletes it with everything in it, ignored files included. Stop. Never accept an
   unexpected `D` until `ls -ld` on the path and each of its parents shows ordinary folders.

### 4.2 docker-compose.yml

```bash
substance docker-compose.yml | grep '^-' | mask
substance docker-compose.yml | grep '^+' | mask
G diff -R -- docker-compose.yml | mask
G show HEAD:docker-compose.yml | grep -cE 'target: /(data/)?media/\.image-backup$'
```

Check, the host's side (first command): only these.
- `GF_SERVER_DOMAIN=<host>` and `GF_SERVER_ROOT_URL=...`, whose host the release takes from
  `GRAFANA_HOST` in `.env`;
- the short mount `${DOCKERCONFDIR}/cloudflared/config.yml:/etc/cloudflared/config.yml:ro`, which
  the release writes in the long form;
- Prometheus' `9090:9090` and Grafana's `3000:3000`, each with its `ports:` line. Those ports never
  answered, so the release publishes neither;
- youtube-manager's `8085:8080` with its `ports:` line, and nginx's `8266:8266`. Both apps are
  reached through nginx, by name;
- of youtube-manager and its worker, which run from the published image instead: the `build:`,
  `image:` and `pull_policy:` lines, the mount on `/app`, `MEDIA_PATH`, `DOWNLOAD_PATH`, and the
  command `python worker.py`;
- the `:latest` image of the token provider.

Check, the release's side (second command): only these.
- those two lines with `${GRAFANA_HOST}`;
- the lines of six `type: bind` blocks with `create_host_path: false`: two Prometheus target
  files, three Squid lists and cloudflared's `config.yml`;
- `--storage.tsdb.retention.size=10GB`;
- the YouTube worker's `stop_grace_period: 60s` and its command `worker`;
- `YTM_ALLOWED_HOSTS`, and three images pinned by version and digest: youtube-manager's twice, and
  the token provider's;
- if step 0.4 counted 0 masks, the lines of the six `type: tmpfs` blocks over `.image-backup`.

The full diff shows the same, plus comment changes, which are harmless. The last count is 6.

Any other `-` line is a host change the checkout drops. Any other `+` line is a setting the host
removed or commented out that the checkout brings back, such as a published port. Both are
findings (step 4.8).

### 4.3 nginx

```bash
for f in $(G ls-files 'nginx/conf.d/*.conf'); do
  rel=$(G show "HEAD:$f" | awk '$1 == "server_name" { for (i = 2; i <= NF; i++) print $i }' | tr -d ';' | tr '\n' ' ')
  awk -v f="$f" -v rel="$rel" 'BEGIN { n = split(rel, w, " ") } { sub(/\r$/, "") }
    $1 == "server_name" { for (i = 2; i <= NF; i++) { s = $i; sub(/;$/, "", s); if (s == "") continue; ok = 0
      for (k = 1; k <= n; k++) { p = w[k]; sub(/\*$/, "", p); if (p != "" && substr(s, 1, length(p)) == p) ok = 1 }
      if (!ok) print "NO MATCH: " f ": " s } }' "/srv/jelly-stack/$f"
done
substance nginx | grep -v 'server_name' | mask
```

Check: the loop prints nothing. The last command prints only:
- nine `-` lines: the `stream` block in `nginx.conf` that passed port 8266 on to Tdarr;
- thirty-nine `+` lines:
  - seventeen in `nginx.conf`: thirteen for the three maps that decide on WebSockets, and four for
    the server that leaves unknown names on port 80 unanswered;
  - one in each of the twelve vhosts, which refuses a WebSocket from another site's page;
  - nine more in `grafana.conf` for the three rules that answer 404 for Grafana's metrics pages;
  - one in `proxy-params.conf`, the `Connection` header.

The release matches each vhost by its prefix (`grafana.*`, `dns.*`, `ytdl.*` and so on), so every
name the host uses must start with that prefix. A `NO MATCH` name would stop reaching its vhost:
rename it in Pi-hole's local DNS, or change the repository first.

### 4.4 Files the release has not changed since the import, and the contact points

```bash
substance prometheus/blackbox_exporter.yml \
  grafana/provisioning/alerting/policies.yaml grafana/provisioning/datasources | mask
echo '== contact points'
substance grafana/provisioning/alerting/contactpoints.yaml | mask
```

Check: the first command prints nothing. A file from its list may sit in the `M` list with
nothing here: then only its comments or its executable bit differ, which is harmless.

The contact points show only:
- one `-` and one `+` line for the message, which gains `@here` for a critical alert;
- the eleven `+` lines of the new contact point `discord-heartbeat`.

If they show a webhook URL on a `-` line, stop: the release reads the webhook from
`DISCORD_WEBHOOK_URL` in `.env`.

### 4.5 Changed on the host since the import?

The release changed these files. If the host's copy is exactly the import snapshot, the checkout
brings only those changes and loses nothing.

Write the list from your host note into `$WORK/import.txt`: one `<blob id> <path>` line for each
of:
- each config file the release changed, as steps 4.2 to 4.4 and the end of this step show;
- the five old root scripts;
- the old root copies of the firewall unit and the crontab.

Then:

```bash
while read -r id f; do
  h=$(sudo cat -- "/srv/jelly-stack/$f" | tr -d '\r' | G hash-object --stdin)
  if [ "$h" = "$id" ]; then echo "as imported: $f"
  elif G cat-file -e "HEAD:$f" 2>/dev/null && [ "$h" = "$(G rev-parse "HEAD:$f")" ]; then echo "already as in the release: $f"
  else echo "CHANGED SINCE IMPORT: $f"; fi
done < "$WORK/import.txt"
substance grafana/provisioning/alerting/mutetimes.yaml
for t in '2026-01-15 12:00' '2026-03-29 01:30' '2026-07-15 12:00' '2026-10-25 00:30'; do
  echo "$(date -d "$t UTC" +%z) $(TZ=CET date -d "$t UTC" +%z)"
done
```

Checks:
- **One `as imported` or `already as in the release` line per file.** A
  `CHANGED SINCE IMPORT` line means the host's copy differs from the import snapshot. Compare it
  with that snapshot first, as your host note says, then decide as in step 4.8. The hash ignores
  CRLF line endings, as git does.
- **`mutetimes.yaml`** shows two pairs of lines: `location:` goes from the host's zone to
  `'CET'`, and the first window's `end_time` goes from `'03:45'` to `'04:30'`.
- **Each date line** shows two equal offsets. Then the mute windows keep their local times.

### 4.6 The firewall unit and root's crontab

**Cron:** before the switch in step 7.6; root's crontab is compared with the release's file.

```bash
systemctl cat update-firewall | grep -E '^# /'
ls -l /etc/systemd/system/update-firewall.service
sudo cat /etc/systemd/system/update-firewall.service | tr -d '\r' | G hash-object --stdin
sudo crontab -l | grep -vE '^[[:space:]]*(#|$)' | tr -s ' ' > "$WORK/crontab.jobs"
G show HEAD:host/cron.d/jelly-stack | grep -vE '^[[:space:]]*(#|$)' | awk '{ $6 = ""; print }' | tr -s ' ' > "$WORK/crond.jobs"
diff "$WORK/crontab.jobs" "$WORK/crond.jobs"
```

Checks:
- **`systemctl cat`** names one file, the unit itself, and no drop-in
  (`update-firewall.service.d/...`).
- **`ls -l`** shows which case the unit is; write it down, since step 7.7 and the Rollback depend
  on it:
  - **Case A:** a regular file (`-rw-r--r--`). Its hash must equal the unit's import blob id from
    your host note; otherwise the installed unit has a host edit (step 4.8).
  - **Case B:** a link to `/srv/jelly-stack/update-firewall.service`, which step 4.5 checked.
  - **Anything else,** for example a unit in `/lib/systemd/system`: stop and adapt step 7.7
    first.
- **The crontab diff,** with `<` for the host's job lines and `>` for the release's:
  - the four script jobs move to `/srv/jelly-stack/host/`, and their `flock` wrappers may differ;
  - the 04:57 updater line is new, and so are the lines of `mount-watchdog.sh` and
    `alert-path-watchdog.sh`, each every 5 minutes;
  - the image-backup line and the heartbeat line do not appear.
- **Any other `<` line** is either one of the stack's jobs that the host changed (a finding, step
  4.8), or another job that is not the stack's. Step 7.6 keeps every line that is not the stack's.

### 4.7 Community dashboard names

```bash
ls grafana/provisioning/dashboards/community/
```

Check: exactly these five:
- `blackbox-exporter-7587.json`
- `cadvisor-exporter-14282.json`
- `node-exporter-full-1860.json`
- `pihole-exporter-10176.json`
- `prometheus-k8s-addons.json`

The fetch script in step 7.8 writes these names, so it replaces them in place. Write down any
other name: step 7.8 moves it out after the fetch.

### 4.8 What to do with a finding

For each `-` line you want to keep:

- **A host in Squid's indexer or subtitle lists, or a probe target:** nothing to do. Part 5
  takes those from the host's current files.
- **Any other setting,** such as a Squid directive, a host in another ACL, an alert threshold or
  a compose option: put it into the repository with a pull request first. Then bootstrap from
  the release that carries it. Or accept the loss: Part 6 keeps the original.
- **Do not keep a change by editing a tracked file on the host.** The checkout would overwrite
  it, and every later release too.

To bootstrap from a newer release, follow "To try again" at the end of "Rollback", with the new
`REL`. This holds while the tracked files on disk are still the host's: before step 7.4, or after
"From step 7.4 on" in "Rollback" restored them.

Never run Part 5 or 6 again on a tree that holds a release's files.

## Part 5. Host requirements

Nothing that runs today reads the files this part creates: the stack still runs the host's old
files. They matter from the checkout on, and Compose refuses to start Prometheus, Squid and
cloudflared while one is missing.

### 5.1 GRAFANA_HOST in `.env` (first)

```bash
GH=$(sudo docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' grafana | sed -n 's/^GF_SERVER_DOMAIN=//p')
RU=$(sudo docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' grafana | sed -n 's/^GF_SERVER_ROOT_URL=//p')
printf 'GRAFANA_HOST will be: %s\n' "$GH"
[ "$RU" = "http://$GH/" ] && echo 'root URL: same form as the release'
grep -c "GF_SERVER_DOMAIN=$GH" docker-compose.yml
```

Check: a hostname prints, then `root URL: same form as the release`, and the count is 1.
- If the root URL has another form, the release changes it to `http://<host>/`: decide first
  (step 4.8).
- If no hostname prints, take Grafana's LAN name from `server_name` in
  `nginx/conf.d/grafana.conf` and set `GH` to it by hand.

```bash
sudo cp -p .env "$BAK/env.before"
before=$(sudo grep -c . .env)
if [ -z "$GH" ]; then echo 'STOP: GH is empty'
elif sudo grep -q '^GRAFANA_HOST=' .env; then echo 'STOP: GRAFANA_HOST is already set'
else
  sudo sh -c '[ -z "$(tail -c1 /srv/jelly-stack/.env)" ] || echo >> /srv/jelly-stack/.env' &&
  printf 'GRAFANA_HOST=%s\n' "$GH" | sudo tee -a .env >/dev/null && echo 'appended'
fi
sudo grep -c '^GRAFANA_HOST=' .env; sudo grep -c 'GRAFANA_HOST=' .env
sudo grep -qx "GRAFANA_HOST=$GH" .env && echo 'value: OK'
echo "non-empty lines: $before -> $(sudo grep -c . .env)"
sudo stat -c '%U:%G %a' .env "$BAK/env.before"
```

Check:
- `appended`;
- both counts print 1. A 0 in the first means the line was glued onto the one before it: run
  `sudo cp -p "$BAK/env.before" .env` and redo this block;
- `value: OK`;
- the non-empty lines go up by exactly one;
- both `stat` lines are equal, and show `root:root 600` or `root:root 400`. With anything else, run
  `sudo chown root:root .env && sudo chmod 600 .env`: from step 7.6 on, the alert path watchdog
  logs an `[ERROR]` a day until it is so, and that pages.

The old compose file ignores the new key.

### 5.2 Every key the release reads is set

```bash
LC_ALL=C comm -23 \
  <( { G show HEAD:docker-compose.yml | grep -oE '\$\{[A-Z_][A-Z0-9_]*' | cut -c3-
       G show HEAD:host/update-firewall.sh HEAD:host/update-containers.sh | grep -oE 's/\^[A-Z_][A-Z0-9_]*=' | sed 's|^s/\^||; s/=$//'
       G show HEAD:.env.example | sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p'; } | LC_ALL=C sort -u ) \
  <( sudo sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' .env | LC_ALL=C sort -u )
sudo sed -n 's/^\([A-Z_][A-Z0-9_]*\)=$/\1/p' .env
sudo sed -n 's/^DOCKERCONFDIR=//p' .env
G show HEAD:docker-compose.yml > "$WORK/compose.release.yml"
sudo docker compose --project-directory /srv/jelly-stack -f "$WORK/compose.release.yml" config -q && echo 'compose: OK'
diff <(sudo docker compose config --services | sort) \
     <(sudo docker compose --project-directory /srv/jelly-stack -f "$WORK/compose.release.yml" config --services | sort) &&
  echo 'services: same'
```

The first command names `YTM_ALLOWED_HOSTS`: add it with the name of youtube-manager's page,
`ytdl.<LAN domain>`. With a wrong name the page answers 400 to everyone. Then run the block again.

Check:
- the first two commands print nothing: no key missing, none empty (they print key names only);
- `DOCKERCONFDIR` is `/srv/jelly-stack`;
- `compose: OK` and `services: same`.

Add any missing key with its real value before you go on, as unquoted `KEY=value` on its own
line, the way step 5.1 adds `GRAFANA_HOST`. `compose: OK` waits for the host-only files below;
run the last two commands again after step 5.4 if they fail only on those.

### 5.3 Prometheus target files

```bash
prom_targets prometheus/prometheus.yml | with_host > "$WORK/prom.old.tsv"
awk -F'\t' '$1 ~ /^blackbox-/' "$WORK/prom.old.tsv"
```

Read the list: every probe target, the module label of its group (`-` for none) and its host.
- **The LAN file** takes each `blackbox-internal` target whose host has a dot: the nginx names.
  The container targets stay in `prometheus.yml`.
- **The external file** takes every `blackbox-external` target.

```bash
awk -F'\t' '$1 == "blackbox-internal" && $4 ~ /\./' "$WORK/prom.old.tsv" > "$WORK/lan.tsv"
{ echo '# Host-only. Made from the pre-bootstrap prometheus.yml; see the .example.'
  for m in $(cut -f2 "$WORK/lan.tsv" | awk '!seen[$0]++'); do
    echo '- targets:'
    awk -F'\t' -v m="$m" '$2 == m { print "    - " $3 }' "$WORK/lan.tsv"
    if [ "$m" != "-" ]; then printf '  labels:\n    __param_module: %s\n' "$m"; fi
  done; } > "$WORK/blackbox-internal-lan.yml"
{ echo '# Host-only. Made from the pre-bootstrap prometheus.yml; see the .example.'
  echo '- targets:'
  awk -F'\t' '$1 == "blackbox-external" { print "    - " $3 }' "$WORK/prom.old.tsv"; } > "$WORK/blackbox-external.yml"
cat "$WORK/blackbox-internal-lan.yml" "$WORK/blackbox-external.yml"
if awk -F'\t' '$1 == "blackbox-external"' "$WORK/prom.old.tsv" | grep -q .; then
  sudo install -d -m 755 -o "$(stat -c %u prometheus)" -g "$(stat -c %g prometheus)" prometheus/targets
  sudo install -m 644 -o "$(stat -c %u prometheus/prometheus.yml)" -g "$(stat -c %g prometheus/prometheus.yml)" \
    "$WORK/blackbox-internal-lan.yml" "$WORK/blackbox-external.yml" prometheus/targets/
else echo 'STOP: prometheus.yml lists no external target, so the release is already on disk: do not run Part 5'; fi
```

Then check them:

```bash
G show HEAD:prometheus/prometheus.yml > "$WORK/prom.release.yml"
diff <(awk -F'\t' -v OFS='\t' '$1 ~ /^blackbox-/ { print $1, $2, $3 }' "$WORK/prom.old.tsv" | sort) \
     <( { prom_targets "$WORK/prom.release.yml"
          prom_targets prometheus/targets/blackbox-internal-lan.yml blackbox-internal
          prom_targets prometheus/targets/blackbox-external.yml blackbox-external
        } | awk -F'\t' -v OFS='\t' '$1 ~ /^blackbox-/ { print $1, $2, $3 }' | sort ) && echo 'probe targets: same set'
diff <(grep -E '^[[:space:]]*-[[:space:]]*job_name:' prometheus/prometheus.yml | tr -d '\r') \
     <(grep -E '^[[:space:]]*-[[:space:]]*job_name:' "$WORK/prom.release.yml")
diff <(grep -vE '^[[:space:]]*(#|$)' prometheus/prometheus.yml | grep -vE "^[[:space:]]*-[[:space:]]*[\"']?https?://" | tr -d '\r') \
     <(grep -vE '^[[:space:]]*(#|$)' "$WORK/prom.release.yml" | grep -vE "^[[:space:]]*-[[:space:]]*[\"']?https?://")
install -d "$WORK/promcheck/targets"
cp "$WORK/prom.release.yml" "$WORK/promcheck/prometheus.yml"
cp prometheus/targets/blackbox-internal-lan.yml prometheus/targets/blackbox-external.yml "$WORK/promcheck/targets/"
sudo docker run --rm --network none --mount "type=bind,src=$WORK/promcheck,dst=/p,readonly" \
  --entrypoint promtool prom/prometheus:latest check config /p/prometheus.yml
```

Checks:
- **No `STOP` line** in the first block. A `STOP` line means a release's files are already on
  disk: stop, and read step 4.8.
- **`probe targets: same set`.** Then the second diff prints one job, which is new:
  `>   - job_name: grafana`.
- **The third diff shows only these lines.**
  - The `>` side (the release): `scrape_interval: 60s` and `scrape_timeout: 15s`, twice each;
    `file_sd_configs:`, `- files:` and the two `- targets/....yml` paths; and the four lines of the
    `grafana` job, down to `- grafana:3000`.
  - The `<` side (the host): `static_configs:` and `- targets:` lines that only grouped the moved
    URLs.

  Anything else is a host edit (step 4.8).
- **promtool** reports SUCCESS, with no warning about a missing file.

### 5.4 Squid lists

Keep each list in the host's order: never sort it or remove duplicates. Squid 6 stops at start
when a bare host comes next to its dotted form, or before its dotted parent. A subset, in the
original order, of a list that parses today cannot create that.

First look for comment and blank lines inside a continued line (one that ends in a backslash),
and for a `#` after a value:

```bash
awk '{ sub(/\r.*$/, ""); t = $0; sub(/^[ \t]+/, "", t) }
     t ~ /^#/ || t == "" { if (c) print NR ": " $0; next }
     t ~ /[ \t]#/ { print NR ": " $0 }
     { c = (t ~ /\\$/) }' squid/squid.conf
```

Check: it prints nothing, or only lines you put there on purpose, such as an indexer you
disabled with a `#`.
- Squid skips such a line and carries on with the continued line. `acl_values` reads it the same
  way, so a host you commented out stays out of the new lists.
- It also lists every line with a `#` after a value. Squid ends the line at that `#`, so today it
  does not allow the values after it, on that line or on the lines it continues into.
  `acl_values` leaves them out too.

```bash
G show HEAD:squid/squid.conf > "$WORK/squid.release.conf"
{ echo '# Host-only. Made from the pre-bootstrap squid.conf; see squid/blackbox_targets.txt.example.'
  acl_values blackbox_targets squid/squid.conf; } > "$WORK/blackbox_targets.txt"
{ echo '# Host-only. Made from the pre-bootstrap squid.conf; see squid/torrent_domains.txt.example.'
  acl_values torrent_domains squid/squid.conf; } > "$WORK/torrent_domains.txt"
acl_values metadata_domains "$WORK/squid.release.conf" > "$WORK/metadata.release"
{ echo '# Host-only. Made from the pre-bootstrap squid.conf; see squid/subtitle_domains.txt.example.'
  acl_values metadata_domains squid/squid.conf | grep -vxF -f "$WORK/metadata.release"; } > "$WORK/subtitle_domains.txt"
grep -vc '^#' "$WORK/blackbox_targets.txt" "$WORK/torrent_domains.txt" "$WORK/subtitle_domains.txt"
cat -n "$WORK/blackbox_targets.txt" "$WORK/torrent_domains.txt" "$WORK/subtitle_domains.txt"
grep -h '"' "$WORK/blackbox_targets.txt" "$WORK/torrent_domains.txt" "$WORK/subtitle_domains.txt"
```

Check: each list has at least one host. Read all three:
- `blackbox_targets` has the public Jellyfin and Seerr names;
- the torrent list has your indexer hosts;
- the subtitle list has Bazarr's subtitle provider hosts. A metadata host you added after the
  import may land there too, which is fine: it gets the same rule.

The quote `grep` prints nothing. A quoted path means the host's `squid.conf` already reads that
ACL from a file: stop.

```bash
sudo install -m 644 -o "$(stat -c %u squid/squid.conf)" -g "$(stat -c %g squid/squid.conf)" \
  "$WORK/blackbox_targets.txt" "$WORK/torrent_domains.txt" "$WORK/subtitle_domains.txt" squid/
diff <(awk -F'\t' '$1 == "blackbox-external" { print $4 }' "$WORK/prom.old.tsv" | sort -u) \
     <(grep -v '^#' squid/blackbox_targets.txt | sort -u) && echo 'probe hosts = Squid list'
diff <( { acl_values metadata_domains squid/squid.conf; acl_values torrent_domains squid/squid.conf
          acl_values blackbox_targets squid/squid.conf; } | sort -u ) \
     <( { acl_values metadata_domains "$WORK/squid.release.conf"
          grep -hv '^#' squid/subtitle_domains.txt squid/torrent_domains.txt squid/blackbox_targets.txt; } | sort -u ) &&
  echo 'allowlist: same hosts'
for a in $(awk '$1 == "acl" { print $2 }' squid/squid.conf "$WORK/squid.release.conf" | sort -u); do
  cmp -s <(acl_values "$a" squid/squid.conf) <(acl_values "$a" "$WORK/squid.release.conf") || echo "ACL differs: $a"
done
diff <(grep -E '^[[:space:]]*http_access' squid/squid.conf | tr -d '\r') <(grep -E '^[[:space:]]*http_access' "$WORK/squid.release.conf")
diff <(grep -E '^[a-z]' squid/squid.conf | grep -vE '^(acl|http_access)[[:space:]]' | tr -d '\r') \
     <(grep -E '^[a-z]' "$WORK/squid.release.conf" | grep -vE '^(acl|http_access)[[:space:]]') && echo 'other directives: same'
```

Checks:
- **`probe hosts = Squid list`** and **`allowlist: same hosts`:** the release allows exactly the
  hosts the host allows today.
- **The ACL loop** prints exactly four lines: `blackbox_targets`, `metadata_domains`,
  `subtitle_domains` and `torrent_domains`. Any other ACL differs by a host edit (step 4.8).
- **The `http_access` diff** prints only the added line
  `http_access allow localnet subtitle_domains SSL_ports CONNECT`. `http_access deny all` stays.
- **`other directives: same`.**

Now parse the release's `squid.conf` with the three lists in a throwaway container, the way CI
does, and the host's current file for comparison:

```bash
mapfile -t HOSTS < <(awk '$1 == "acl" && $3 == "src" && $4 !~ /^[0-9]/ { print "--add-host=" $4 ":127.0.0.1" }' "$WORK/squid.release.conf")
sudo docker run --rm --network none "${HOSTS[@]}" \
  --mount "type=bind,src=$WORK/squid.release.conf,dst=/etc/squid/squid.conf,readonly" \
  --mount type=bind,src=/srv/jelly-stack/squid/blackbox_targets.txt,dst=/etc/squid/blackbox_targets.txt,readonly \
  --mount type=bind,src=/srv/jelly-stack/squid/subtitle_domains.txt,dst=/etc/squid/subtitle_domains.txt,readonly \
  --mount type=bind,src=/srv/jelly-stack/squid/torrent_domains.txt,dst=/etc/squid/torrent_domains.txt,readonly \
  --entrypoint squid ubuntu/squid:latest -k parse -f /etc/squid/squid.conf > "$WORK/parse.new" 2>&1; echo "exit $?"
grep -E 'FATAL|ERROR|empty ACL|is a subdomain of' "$WORK/parse.new"
mapfile -t HOSTS_OLD < <(tr -d '\r' < squid/squid.conf | awk '$1 == "acl" && $3 == "src" && $4 !~ /^[0-9]/ { print "--add-host=" $4 ":127.0.0.1" }')
sudo docker run --rm --network none "${HOSTS_OLD[@]}" \
  --mount type=bind,src=/srv/jelly-stack/squid/squid.conf,dst=/etc/squid/squid.conf,readonly \
  --entrypoint squid ubuntu/squid:latest -k parse -f /etc/squid/squid.conf > "$WORK/parse.old" 2>&1; echo "exit $?"
diff <(grep -o 'WARNING.*' "$WORK/parse.old" | sort -u) <(grep -o 'WARNING.*' "$WORK/parse.new" | sort -u)
```

Check: both print `exit 0`.
- **The `grep`** prints nothing; an "empty ACL" for a list that is empty on purpose is the one
  exception.
- **The last diff** prints nothing; a new warning is a finding to read.
- **An `exit 125`** with `bind source path does not exist` in `$WORK/parse.new` means an
  `install` above did not run: `--mount` refuses a missing file instead of creating a folder in
  its place.
- **If Docker refuses `--add-host` with `--network none`,** run both without `--network none`.

### 5.5 cloudflared/config.yml stays as it is

```bash
G ls-files cloudflared
G check-ignore -v cloudflared/config.yml
sudo stat -c '%F' /srv/jelly-stack/cloudflared/config.yml
sudo sha256sum /srv/jelly-stack/cloudflared/config.yml > "$WORK/cloudflared.sha256" && echo 'recorded'
```

Check:
- `ls-files` prints only `cloudflared/config.yml.example`;
- `check-ignore` names the `/cloudflared/config.yml` rule;
- `stat` prints `regular file`, then `recorded`.

Nothing in Part 7 recreates cloudflared. The 05:07 run does, once, because its mount changed: the
tunnel drops for a few seconds inside the mute window. Part 8 checks it.

### 5.6 Every host-only path is ignored

```bash
for f in prometheus/targets/blackbox-internal-lan.yml prometheus/targets/blackbox-external.yml \
         squid/blackbox_targets.txt squid/subtitle_domains.txt squid/torrent_domains.txt cloudflared/config.yml; do
  sudo test -f "$f" && sudo test -s "$f" || echo "MISSING OR EMPTY: $f"; done
for p in .env cloudflared/config.yml cloudflared/CREDENTIALS.json nginx/certs jellyfin/jellyfin-cert \
         prometheus/targets/blackbox-internal-lan.yml prometheus/targets/blackbox-external.yml \
         squid/blackbox_targets.txt squid/subtitle_domains.txt squid/torrent_domains.txt youtube-manager image-backup; do
  [ -e "$p" ] || [ -L "$p" ] || continue
  if G check-ignore -q "$p"; then echo "ignored: $p"; else echo "NOT IGNORED: $p"; fi
done
G check-ignore grafana/provisioning/dashboards/community/*.json | wc -l
G status --porcelain --untracked-files=all | diff "$WORK/status.txt" - && echo 'status: unchanged'
```

Check:
- the first loop prints nothing: the five host-only files and the tunnel config exist as files,
  and none is empty;
- every line of the second loop says `ignored:`;
- the count is 5, plus one for each other `.json` name you wrote down in step 4.7;
- `status: unchanged`.

### 5.7 The preflight

The updater now tests the release against this host on a scratch copy, as it will test every
later release. With nothing recorded yet, it checks only the release and the host:
- `.env` keys and the host-only files;
- `host/required-paths`;
- the scripts' syntax and the cron file;
- the units, free space, and Compose with the real `.env`;
- each service's config, in throwaway containers of the running images.

```bash
sudo /usr/local/lib/jelly-stack/update-release.sh --preflight "$REL"; echo "exit $?"
```

Check: it ends with `jelly-stack: $REL passed the preflight`, then `exit 0`.
- **An exit 1** lists one line per problem; `/var/lib/jelly-stack/preflight-detail` holds the
  tool output. Fix each problem, then run it again.
- **An exit 75** means it waits, for example because Docker did not answer: run it again later.

## Part 6. Back up what the checkout replaces

### 6.1 Root-only tarball and checksums

The tarball holds every tracked file that exists on disk, every untracked file, the community
dashboards and the new host-only files. It leaves out `.env` and `cloudflared/`, which git
ignores and the checkout never touches. Step 5.1 kept a root-only copy of `.env`, and the last
two lines below keep one of `cloudflared/`.

```bash
ts=$(date +%Y%m%d-%H%M%S); sudo test -e "$BAK/pre-checkout.tgz" && sudo cp -p "$BAK/pre-checkout.tgz" "$BAK/pre-checkout.$ts.tgz" && sudo cp -p "$BAK/pre-checkout.sha256" "$BAK/pre-checkout.$ts.sha256"
{ G ls-files; G ls-files --others --exclude-standard
  sudo find grafana/provisioning/dashboards/community prometheus/targets \
    squid/blackbox_targets.txt squid/subtitle_domains.txt squid/torrent_domains.txt -type f 2>/dev/null; } |
  sort -u | while IFS= read -r p; do sudo test -f "/srv/jelly-stack/$p" && printf '%s\n' "$p"; done > "$WORK/backup.list"
wc -l < "$WORK/backup.list"
sudo tar -C /srv/jelly-stack -czf "$BAK/pre-checkout.tgz" -T "$WORK/backup.list"
sudo sh -c 'cd /srv/jelly-stack && xargs -d "\n" sha256sum' < "$WORK/backup.list" | sudo tee "$BAK/pre-checkout.sha256" >/dev/null
sudo chmod 600 "$BAK/pre-checkout.tgz" "$BAK/pre-checkout.sha256"
[ "$(sudo tar -tzf "$BAK/pre-checkout.tgz" | wc -l)" = "$(wc -l < "$WORK/backup.list")" ] && echo 'tarball: complete'
(cd /srv/jelly-stack && sudo sha256sum --quiet -c "$BAK/pre-checkout.sha256") && echo 'checksums: match'
sudo tar -tzf "$BAK/pre-checkout.tgz" | grep -cxE 'docker-compose\.yml|squid/squid\.conf|prometheus/prometheus\.yml|nginx/conf\.d/grafana\.conf|update-firewall\.sh'
sudo test -e "$BAK/cloudflared.before" && echo 'STOP: cloudflared.before exists' || sudo cp -a /srv/jelly-stack/cloudflared "$BAK/cloudflared.before"
sudo diff -rq /srv/jelly-stack/cloudflared "$BAK/cloudflared.before" && echo 'cloudflared: copied'
```

Check: `tarball: complete`, `checksums: match`, the count is 5, and `cloudflared: copied`. On a
repeat, the first line keeps the earlier tarball and checksums as dated copies before the new
ones replace them. The copy of `cloudflared/` is kept as it is.

### 6.2 Root's crontab, the firewall unit and the folder's owner

**Cron:** before the switch in step 7.6; this saves root's crontab with the stack's jobs in it.

```bash
sudo sh -c 'crontab -l > /root/jelly-bootstrap/root-crontab.before'
sudo grep -cvE '^[[:space:]]*(#|$)' "$BAK/root-crontab.before"
systemctl show -p FragmentPath -p UnitFileState -p ExecStart update-firewall | sudo tee "$BAK/unit.before"
sudo cp -a /etc/systemd/system/update-firewall.service "$BAK/update-firewall.service.before"
sudo ls -l "$BAK/update-firewall.service.before"
```

Check: the count is the number of job lines step 4.6 showed for the host. `ExecStart` names
`/srv/jelly-stack/update-firewall.sh`. The backup is a regular file in Case A and a link in
Case B.

## Part 7. Apply the release (one sitting, after 07:15 and ending by 02:30)

If you cannot finish this part, roll back before you release the lock (see "Rollback").

### 7.1 Silence Grafana

In Grafana, open Alerting, Silences, and add a silence:
- the label `alertname`, the operator `=~` and the value `.+`;
- the duration `4h`;
- the comment `jelly-stack bootstrap`.

Check: it shows as active. Restarting Prometheus, Loki and Grafana makes rules fail for a few
minutes, the image copy saturates the media disk, and the mute windows do not cover the day.

### 7.2 Keep a copy of last night's disk image

image-backup updates its image in place every night. So the first 03:00 run after step 7.4
writes the new system over the last image from before the bootstrap, hours before Part 8.
Copy that image first, after step 0.5:

```bash
img=/mnt/media/.image-backup/pi.img; copy=/mnt/media/.image-backup/pi-before-bootstrap.img
sudo grep -E '^\[INFO\] +\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] Backup finished successfully$' /var/log/image-backup.log | tail -n 1
pgrep -a image-backup || echo 'image-backup: not running'
need=$(sudo du -k "$img" | cut -f1)
sudo df -k --output=size,avail /mnt/media/.image-backup | tail -n 1 | awk -v n="$need" '
  { left = $2 - n; use = int(($1 - left) * 100 / $1)
    r = (n > 0 && left >= n * 1.05 && left >= 15728640 && use < 85) ? "room" : "NO ROOM"
    print r ": " int(left / 1048576) " GB left after the copy, " use "% used" }'
```

Check:
- the backup line carries the date of the last 03:00 run;
- `image-backup: not running`;
- `room`. At least 105 % of the image must stay free for a weekly copy that may be due tonight,
  and the disk must stay below 85 %, under the 90 % disk-space alert. The image is sparse, so
  `du` counts only the space it really uses.

On `NO ROOM`, skip the copy and go on: after the first 03:00 run, the Rollback then has no image
from before the bootstrap. With `room`:

```bash
sudo flock -n /run/image-backup.lock sh -c 'umask 077 && cp --sparse=always -- "$1" "$2"' sh "$img" "$copy" && echo 'image: copied'
sudo ls -ls "$img" "$copy"
```

Check: `image: copied`, and the copy shows `-rw-------`, owner `root` and the same size in bytes
as the image.
- Its name is no weekly copy's name, so image-backup never prunes it. The folder's mask hides it
  from the containers.
- If `cp` failed, run `sudo rm -f -- "$copy"` and go on without a copy.

### 7.3 Hold the docker lock, then the last checks

Run this in the second session. It waits up to 10 minutes while a cron job holds the lock, then
holds it as root until you press Ctrl-C there. Release it that way every time you stop: inside
tmux, closing the window or losing the connection does not end it.

```bash
sudo flock -w 600 /var/lock/jelly-stack-docker.lock sh -c 'echo LOCK-ACQUIRED; exec sleep infinity'
```

Check: that session prints `LOCK-ACQUIRED`. Back in the first session:

```bash
umask
held && echo HELD
(cd /srv/jelly-stack && sudo sha256sum --quiet -c "$BAK/pre-checkout.sha256") && echo 'backup: current'
G status --porcelain --untracked-files=all | diff "$WORK/status.txt" - && echo 'status: as reviewed'
snap_targets > "$WORK/targets.before"; grep -c . "$WORK/targets.before"
grep -v ' up$' "$WORK/targets.before"
{ prom_query 'up == 0' && prom_query 'probe_success == 0' || echo 'STOP: no answer from Prometheus'; } | sort | tee "$WORK/down.before"
fw_closed
grafana_rules
sudo docker inspect -f '{{.State.StartedAt}}' cloudflared > "$WORK/cloudflared.started"
sudo docker compose config --services | sort > "$WORK/services.before"
{ sudo iptables -S OUTPUT; sudo ip6tables -S OUTPUT; } | tee "$WORK/output-chains.before"
```

Checks:
- **`umask`** prints `0022` or `0002`; if not, run `umask 022` first.
- **`HELD`, `backup: current` and `status: as reviewed`.** If either of the last two is missing,
  something changed since Part 6: release the lock, expire the silence and redo Parts 4 to 6.
- **The `grep` after the target count and the `prom_query` line print nothing** on a healthy
  stack.
  - An `up` line names an exporter that is down.
  - A `probe_success` line names a service whose probe fails. A stopped tdarr shows only here.
  - Also open Grafana, Alerting, Alert rules, and write down every rule in state Firing.
  - If anything is down or firing, fix it first or accept it. Steps 7.12 and 7.16 and Part 8
    then accept exactly those lines and rules, and nothing else.
  - A `STOP` line means Prometheus did not answer: stop.
- **`DOCKER-USER: closed`.**
- **Write down the target count and the rule count:** 22 if you never added a rule in the
  Grafana UI. If the rule count prints 0, Grafana does not export that metric: count the rules in
  Alerting, Alert rules instead, here and in step 7.12.
- **The OUTPUT chains** show only `-P OUTPUT ACCEPT`, twice. Every firewall run flushes those two
  chains, so they must hold nothing today. If one holds rules, stop: step 7.11 would delete
  them.

Then run your host note's checks for the VPN and its kill switch. If any check here makes you
stop, finish as "Before step 7.4" in "Rollback" says: release the lock and expire the silence.

### 7.4 Check out the release

The refresh first means that files whose content already matches keep their inodes, so
containers that mount them as single files see no change.

```bash
G update-index -q --refresh && G checkout -- . && echo 'checked out'
G status --porcelain
G diff --quiet && G diff --cached --quiet && echo 'tracked files: as in the release'
```

Check:
- `checked out`;
- the status shows only `??` lines: the old root copies, plus any extra path you noted in step
  4.1;
- `tracked files: as in the release`.

### 7.5 Give every tracked file to root

Root runs the scripts in `host/` and `scripts/`, and root's git owns the checkout. So no other
account may own a tracked file, or a folder that holds only tracked files. Folders that also hold
app data keep their owners.

```bash
G ls-files -z | sudo sh -c 'cd /srv/jelly-stack && xargs -0 chown root:root --' && echo 'files: root'
other=$( { G ls-files --others --exclude-standard -- ci host scripts docs examples .github .githooks
           G ls-files --others --ignored --exclude-standard -- ci host scripts docs examples .github .githooks; } )
if [ -z "$other" ]; then sudo chown -R root:root ci host scripts docs examples .github .githooks && echo 'folders: root'
else printf 'STOP: untracked in a tracked folder: %s\n' "$other"; fi
sudo find /srv/jelly-stack/host /srv/jelly-stack/scripts /srv/jelly-stack/docs ! -user root
G ls-files -z | sudo sh -c 'cd /srv/jelly-stack && xargs -0 stat -c %U:%G' | sort | uniq -c
for f in host/*.sh scripts/*.sh; do sudo test -x "$f" || echo "not executable: $f"; done
G status --porcelain -- host scripts
```

Check:
- `files: root`;
- `folders: root`. A `STOP` line names a file in one of those folders that git does not track:
  move it out of the tree, then run the block again;
- the `find` prints nothing;
- the count lists only `root:root`;
- nothing prints `not executable`, and the status prints nothing.

### 7.6 Switch the cron jobs to `/etc/cron.d/jelly-stack`

**Cron:** the switch itself; its last count and the heartbeat check below run after it.

Install the cron file, then take the stack's jobs out of root's crontab. Between the two
commands, both copies run: a second watchdog run finds the lock taken and exits, and the
heartbeat may write twice.

```bash
sudo grep -vE '^[[:space:]]*[^#[:space:]].*(/srv/jelly-stack/|/usr/local/sbin/image-backup|cron-canary\.log)' \
  "$BAK/root-crontab.before" | sudo tee "$BAK/root-crontab.after" >/dev/null
sudo diff "$BAK/root-crontab.before" "$BAK/root-crontab.after"
removed=$(( $(sudo cat "$BAK/root-crontab.before" | wc -l) - $(sudo cat "$BAK/root-crontab.after" | wc -l) ))
echo "removed: $removed"
if [ "$removed" = 6 ]; then
  sudo install -o root -g root -m 0644 /srv/jelly-stack/host/cron.d/jelly-stack /etc/cron.d/jelly-stack &&
  sudo crontab "$BAK/root-crontab.after" && echo 'cron: switched'
else echo 'STOP: the new crontab is not as expected'; fi
sudo cmp /srv/jelly-stack/host/cron.d/jelly-stack /etc/cron.d/jelly-stack && echo 'cron.d: installed'
sudo crontab -l | grep -v '^[[:space:]]*#' | grep -cE 'jelly-stack|image-backup|cron-canary'
```

Check:
- **The diff** shows only the stack's job lines going: the four scripts, image-backup and the
  heartbeat. Comment lines stay, and so does any job that is not the stack's.
- **`removed: 6`,** then **`cron: switched`** and **`cron.d: installed`**, then a count of 0.
- **A `STOP` line** means the host's crontab has another number of the stack's job lines, or a
  job of its own that names `/srv/jelly-stack`. Nothing was installed. Compare the diff with step
  4.6, then edit `$BAK/root-crontab.after` with `sudo nano` so that it lacks exactly the stack's
  jobs, and run the two install commands by hand.

If you wrote down another reference to the old paths in step 0.4, switch it now to `host/`.
Five minutes later, `tail -n 1 /var/log/cron-canary.log` shows a heartbeat written after the
switch.

### 7.7 Install the units

This changes only the unit files; step 7.11 runs the firewall unit. The units end as root-owned
copies in `/etc/systemd/system`, so a later change in the tree cannot break the boot.

Case A (a regular file):

```bash
sudo install -m 644 -o root -g root /srv/jelly-stack/host/update-firewall.service /etc/systemd/system/update-firewall.service &&
  sudo systemctl daemon-reload && echo 'unit: replaced'
```

Case B (a link):

```bash
sudo systemctl disable update-firewall &&
  sudo install -m 644 -o root -g root /srv/jelly-stack/host/update-firewall.service /etc/systemd/system/update-firewall.service &&
  sudo systemctl daemon-reload && sudo systemctl enable update-firewall && echo 'unit: replaced'
```

If the Case B chain stops after `disable`, finish the remaining commands by hand at once: without
an enabled unit, the next boot leaves `DOCKER-USER` open. Then, in both cases:

```bash
sudo install -m 644 -o root -g root /srv/jelly-stack/host/update-release-recover.service /etc/systemd/system/update-release-recover.service &&
  sudo systemctl daemon-reload && sudo systemctl enable update-release-recover && echo 'recover unit: enabled'
sudo install -m 644 -o root -g root /srv/jelly-stack/host/docker-waits-for-mounts.service /etc/systemd/system/docker-waits-for-mounts.service &&
  sudo systemctl daemon-reload && sudo systemctl enable docker-waits-for-mounts && echo 'mounts unit: enabled'
systemctl show -p ExecStart update-firewall | grep -o 'path=[^ ;]*'
systemctl is-enabled update-firewall update-release-recover docker-waits-for-mounts
systemctl show -p NeedDaemonReload -p FragmentPath update-firewall update-release-recover docker-waits-for-mounts
ls -l /etc/systemd/system/update-firewall.service /etc/systemd/system/update-release-recover.service \
  /etc/systemd/system/docker-waits-for-mounts.service
```

Check:
- `unit: replaced`, `recover unit: enabled` and `mounts unit: enabled`;
- `path=/srv/jelly-stack/host/update-firewall.sh`;
- `enabled` three times;
- `NeedDaemonReload=no` three times, and each `FragmentPath` in `/etc/systemd/system`;
- `ls -l` shows three regular files owned by root (`-rw-r--r-- 1 root root`).

The recover unit runs at the next boot and does nothing while no install is unfinished. The
mounts unit holds Docker back at the next boot until the data disks have mounted, or failed to;
it changes nothing now.

### 7.8 Fetch the community dashboards

```bash
sudo bash /srv/jelly-stack/scripts/fetch-community-dashboards.sh
ls grafana/provisioning/dashboards/community/
```

Check: the script ends with five `Installed` lines, and the folder holds the five JSON files and
`README.md`. Only then, if step 4.7 found a JSON with another name, move it out:
`sudo mv grafana/provisioning/dashboards/community/<name>.json "$BAK/"`. Grafana re-reads the
folder every 30 seconds.

If the script stops with an error before any `Installed` line (a `curl:` error, or
`ERROR: ... does not match its pinned SHA-256`):
- It installed nothing. The old dashboards stay and keep working, and this needs no rollback.
- Write down the error, move nothing out, and go on with step 7.9.
- After Part 8, run the script again; it needs no lock. When it ends with five `Installed`
  lines, move out the other names from step 4.7.

### 7.9 Recreate what the release changed

Prometheus, Squid, Grafana, nginx, youtube-manager, its worker and the token provider take new
definitions. If step 0.4 counted 0 masks, the six services that mount the media disk take their
masks too. Then the services that read changed files restart.

The block first pulls the two pinned images. youtube-manager's first start copies its database to
`youtube-manager/data/backups` and migrates it. Keep the old code in that folder, and the old image
`jelly-stack/youtube-manager:latest`: the Rollback needs both.

```bash
SVC='prometheus squid grafana nginx youtube-manager youtube-worker bgutil-provider'
[ "$(grep -cE 'target: /(data/)?media/\.image-backup$' "$WORK/compose.release.yml")" = 6 ] &&
  [ "$(sudo tar -xzOf "$BAK/pre-checkout.tgz" docker-compose.yml | grep -cE 'target: /(data/)?media/\.image-backup$')" = 0 ] &&
  SVC="$SVC jellyfin tdarr tdarr-node radarr sonarr bazarr"
echo "$SVC"
held && sudo docker compose config -q && echo 'compose: OK'
held && sudo docker compose pull -q youtube-manager bgutil-provider && echo 'pulled'
held && sudo docker compose --dry-run up -d --no-deps --no-build --pull never $SVC   # optional preview
held && sudo docker compose up -d --no-deps --no-build --pull never $SVC && echo 'recreated' &&
  prom_ready &&
  sudo docker restart loki promtail grafana &&
  sudo docker exec nginx nginx -t && sudo docker exec nginx nginx -s reload && echo 'nginx: reloaded'
stale_mounts
```

Checks:
- **The service list** names the seven, or the thirteen when the masks were missing.
- **`pulled`.** Without it stop: nothing below pulls an image.
- **`compose: OK`.** The dry run lists what Compose would do; skip that line if step 0.3 found no
  `--dry-run`.
- **`recreated`,** then `Prometheus Server is Ready.`. nginx reports that the syntax is ok and
  the test is successful, then `nginx: reloaded`.
- **A `STOP` line, or a chain that ends before `nginx: reloaded`:** stop, read the error, then fix
  it or roll back. If `held` printed `STOP`, hold the lock again first (step 7.3).
- **`stale_mounts` prints nothing.** If it names a container (blackbox-exporter, when its
  config file changed), run `held && sudo docker restart <name>` and `stale_mounts` again.

### 7.10 Restart Squid

Squid resolves its `src <container>` rules only at start, and the recreated containers may have
new addresses.

```bash
held && sudo docker restart squid &&
  for i in $(seq 24); do [ "$(sudo docker inspect -f '{{.State.Health.Status}}' squid)" = healthy ] && break; sleep 5; done
sudo docker inspect -f '{{.State.Health.Status}}' squid
sudo docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' squid |
  grep -cE '^/etc/squid/(blackbox_targets|subtitle_domains|torrent_domains)\.txt$'
sudo docker logs --since 5m squid 2>&1 | grep -E 'FATAL|ERROR|empty ACL|is a subdomain of'
```

Check: `healthy`, then 3, then nothing.

### 7.11 Rewrite the firewall through the unit

The recreated containers may have new addresses, and the `DOCKER-USER` rules name addresses.
From now on the unit runs the release's firewall script. That script never opens the chain
while it rebuilds, and gives up within its own time limits.

```bash
fw=$(sudo cat /var/log/update-firewall.log | wc -l)
if [ "$(sudo docker inspect -f '{{.State.Health.Status}}' squid)" = healthy ]; then
  held && sudo systemctl restart update-firewall; else echo 'STOP: Squid is not healthy'; fi
systemctl is-active update-firewall
sudo tail -n +"$((fw + 1))" /var/log/update-firewall.log > "$WORK/firewall.run"
grep -E '^\[(ERROR|WARN)' "$WORK/firewall.run"
grep -c 'Firewall rules applied successfully' "$WORK/firewall.run"
fw_closed
{ sudo iptables -S OUTPUT; sudo ip6tables -S OUTPUT; } | diff "$WORK/output-chains.before" - && echo 'OUTPUT chains: as before'
```

Check: no `STOP` line; `active`; the first `grep` prints nothing; the count is 1;
`DOCKER-USER: closed`; `OUTPUT chains: as before`.

If the unit fails, read `$WORK/firewall.run` and `systemctl status update-firewall`. Never run
the script in your own shell. Fix the cause, then run the whole block again, which takes a fresh
`fw`.

Then run your host note's checks for the VPN and its kill switch again. If the kill switch is
off, turn it on before anything else and check again.

### 7.12 Check the result

```bash
stale_mounts
G status --porcelain
sudo docker compose config --services | sort | diff "$WORK/services.before" - && echo 'services: same'
curl -fsS "$(mon_url prometheus 9090)/api/v1/status/flags" |
  python3 -I -c 'import json, sys; print(json.load(sys.stdin)["data"]["storage.tsdb.retention.size"])'
sudo docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' grafana | grep -E '^GF_SERVER_(DOMAIN|ROOT_URL)='
sudo docker logs --since "$(sudo docker inspect -f '{{.State.StartedAt}}' grafana)" grafana 2>&1 |
  grep 'logger=provisioning' | grep -iE 'level=(error|crit)'
grafana_rules
sudo sha256sum -c "$WORK/cloudflared.sha256"
sudo docker inspect -f '{{.State.StartedAt}}' cloudflared | diff "$WORK/cloudflared.started" - && echo 'cloudflared: untouched'
for c in jellyfin tdarr tdarr-node radarr sonarr bazarr; do
  sudo awk -v c="$c" '$2 ~ /^\/(data\/)?media\/\.image-backup$/ { split($4, o, ","); print c, $3, o[1] }' \
    "/proc/$(sudo docker inspect -f '{{.State.Pid}}' "$c")/mounts"; done
sudo docker exec jellyfin ls -A /media/.image-backup
```

Checks:
- **`stale_mounts`** prints nothing.
- **The status** shows only the `??` lines from step 7.4.
- **`services: same`,** then `10GiB`, Prometheus' word for the `10GB` in the compose file.
- **The two `GF_SERVER_` lines** show the values from step 5.1.
- **The provisioning `grep`** prints nothing.
- **The rule count is 29** if step 7.3 counted 22; rules you added yourself come on top. The new
  ones are those the delete file in "Rollback" names, and `jelly-stack-load-high` is gone.
- **The cloudflared config** is `OK`, and `cloudflared: untouched`.
- **Six lines, each `<container> tmpfs ro`,** and the `ls` prints nothing.

Wait two or three minutes for the probes, then:

```bash
snap_targets > "$WORK/targets.after"
diff <(cut -d' ' -f1-3 "$WORK/targets.before") <(cut -d' ' -f1-3 "$WORK/targets.after") && echo 'targets: same'
grep -v ' up$' "$WORK/targets.after"
{ prom_query 'up == 0' && prom_query 'probe_success == 0' || echo 'STOP: no answer from Prometheus'; } | sort | diff "$WORK/down.before" - && echo 'failures: as before'
prom_query 'count(cloudflared_tunnel_server_locations == 1)'
```

Checks:
- **`targets: same`.** The `grep` prints what it printed in step 7.3, normally nothing.
- **`failures: as before`,** or only `<` lines, each a step 7.3 failure that has cleared. A `>`
  line is a new failure: stop.
- **The tunnel count is 4.** When neither `$WORK/down.before` nor the diff names
  `blackbox-external`, the tunnel and Squid work end to end.
- **In Grafana:**
  - "Host load average sustained above core count" (uid `jelly-stack-load-high`) is gone;
  - your silence is still listed (create it again if the restart dropped it);
  - the five community dashboards open.

### 7.13 Release the lock and run the watchdogs as cron does

Press Ctrl-C in the second session. Then:

```bash
sudo flock -n /var/lock/jelly-stack-docker.lock true && echo FREE || echo HELD
sudo flock -n /var/lock/jelly-stack-docker.lock /srv/jelly-stack/host/squid-watchdog.sh; echo $?
sudo flock -n /var/lock/jelly-stack-docker.lock /srv/jelly-stack/host/pihole-exporter-watchdog.sh; echo $?
fw_closed
```

Check: `FREE`, then `0` and `0`, then `DOCKER-USER: closed`.
- A `1` with no output means a cron run held the lock at that moment: run that line again.
- After any other code, or a run you stopped, run `fw_closed` first. On `OPEN`, run
  `sudo flock -w 600 /var/lock/jelly-stack-docker.lock systemctl restart update-firewall`, then
  `fw_closed` again.

### 7.14 Test the apps

In Bazarr, test every enabled subtitle provider. In Prowlarr and Jackett, test every indexer.
Each must pass as before. If one fails, look for the host Squid denied:

```bash
sudo grep 'TCP_DENIED/403' /srv/jelly-stack/squid/log/access.log | grep CONNECT | tail -n 20
```

Add a missing host to the right list (its `.example` explains how), then run
`sudo flock -w 600 /var/lock/jelly-stack-docker.lock docker restart squid`. Check the Squid log
as in step 7.10, and test again.

### 7.15 Record the release

The updater now checks the seal once more, that the checkout is at the release with no tracked
file changed, and that the installed updater is the release's. Then it records the release as
installed.

```bash
sudo /usr/local/lib/jelly-stack/update-release.sh --record "$REL"; echo "exit $?"
sudo /usr/local/lib/jelly-stack/update-release.sh --check; echo "exit $?"
sudo /usr/local/lib/jelly-stack/update-release.sh --status
```

Check:
- `jelly-stack: recorded $REL as installed (commit ...)` and `exit 0`;
- the check ends with `Release check complete: jelly-stack $REL installed.` and `exit 0`;
- `--status` names `$REL` as installed, and image-backup as switched off.

The check's completion line reaches Loki and ends `jelly-stack-release-check-stale`, which has
fired since step 7.9 loaded the new rules.

### 7.16 End the silence

When Alerting shows no firing rule other than those you wrote down in step 7.3, expire the
silence. Check: in the next 15 minutes, no notification arrives for any other rule. If something
fires, read the alert before you do anything else.

"Alerts work: daily check" is the exception. It fires every day from 07:00 to 08:00 UTC, and its
one quiet line in Discord is good news.

## Part 8. The next morning (after 07:00)

```bash
sudo grep -E '^\[INFO\] +\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] Backup finished successfully$' /var/log/image-backup.log | tail -n 1
sudo grep -E 'Release check complete|^\[(ERROR|WARN)' /var/log/update-release.log | tail -n 3
grep -E 'Jelly Stack update complete|^\[ERROR\]' /var/log/update-containers.log | tail -n 3
grep -E 'Host update complete|^\[ERROR\]' /var/log/update-host.log | tail -n 3
sudo grep -E '^\[(ERROR|WARN)' /var/log/update-firewall.log | tail -n 5
sudo tail -n 3 /var/log/*-watchdog.log
stale_mounts
G status --porcelain
{ prom_query 'up == 0' && prom_query 'probe_success == 0' || echo 'STOP: no answer from Prometheus'; } | sort | diff "$WORK/down.before" - && echo 'failures: as before'
grafana_rules
sudo sha256sum -c "$WORK/cloudflared.sha256"
sudo docker inspect -f '{{.State.StartedAt}}' cloudflared
prom_query 'count(cloudflared_tunnel_server_locations == 1)'
fw_closed
{ sudo iptables -S OUTPUT; sudo ip6tables -S OUTPUT; } | diff "$WORK/output-chains.before" - && echo 'OUTPUT chains: as before'
```

Checks:
- **The backup line** carries today's date, from the 03:00 run.
- **The last updater line** is today's 04:57
  `Release check complete: jelly-stack $REL installed.`, with no `[ERROR]` or `[WARN]` line
  from today.
- **The container and host updates:** the last `update-containers` line is
  `Jelly Stack update complete.` from today's 05:07 run, and no `[ERROR]` line is from today. The
  same goes for `Host update complete.` from 06:00.
- **No firewall `[ERROR]` or `[WARN]` line** is from after the bootstrap.
- **The watchdog logs** have no entry from after the bootstrap; they write only when they act. A
  watchdog without a log yet has never acted. One exception: `alert-path-watchdog.log` may say that
  a part `does not answer from the host` during the 05:07 or 06:00 run, and then `answers again`.
- **`stale_mounts`** prints nothing, and the failure line prints `failures: as before`, or only
  `<` lines.
- **The status** shows only the `??` lines from step 7.4. The rule count matches step 7.12.
- **cloudflared:** the config is `OK`, and cloudflared started during today's 05:07 run
  (`StartedAt` is in UTC), which recreated it with the release's mount. The tunnel count is 4.
- **`DOCKER-USER: closed`** and **`OUTPUT chains: as before`:** the 05:07 run rewrote the
  firewall too. Run your host note's checks for the VPN and its kill switch.
- **In Grafana,** no rule fires other than those you wrote down in step 7.3 and, from 07:00 to
  08:00 UTC, the daily check. `jelly-stack-release-check-stale` is Normal.

Then change the API keys of Prowlarr, Radarr and Sonarr (in each: Settings, General, API Key).
Promtail hides keys in the logs now, but Loki keeps older lines for 30 days. Update every
consumer at the same time:
- Prowlarr's Apps entries for Radarr and Sonarr, then sync the app indexers;
- Seerr's Radarr and Sonarr services;
- Bazarr's Radarr and Sonarr settings.

Test each connection.

## Part 9. Clean up (after Part 8 passed)

**Cron:** after the switch; the `grep` reads `/etc/cron.d` and root's crontab in `/var/spool/cron`.

Move the old root copies out of the tree. Do not delete them. First make sure nothing uses them:

```bash
readlink -f /etc/fstab
sudo grep -rIlE '/srv/jelly-stack/(update-containers|update-host|update-firewall|squid-watchdog|pihole-exporter-watchdog)\.(sh|service)|/srv/jelly-stack/(crontab|fstab)' \
  /etc /var/spool/cron /usr/local 2>/dev/null
sudo find /etc /usr/local -lname '/srv/jelly-stack/update-firewall.*' 2>/dev/null
```

Check: `readlink` prints `/etc/fstab`, and the `grep` and the `find` print nothing. If either
prints a path, switch that reference to `host/` first. Then move the copies:

```bash
sudo install -d -m 700 "$BAK/old-root"
for f in update-containers.sh update-host.sh update-firewall.sh squid-watchdog.sh \
         pihole-exporter-watchdog.sh update-firewall.service crontab fstab docker-compose.yml.before; do
  [ -e "$f" ] && sudo mv "$f" "$BAK/old-root/"
done
[ -d image-backup ] && [ ! -L image-backup ] && sudo mv image-backup "$BAK/old-root/image-backup.old-copy"
sudo ls -A "$BAK/old-root"
G status --porcelain
sudo flock -n /var/lock/jelly-stack-docker.lock /srv/jelly-stack/host/squid-watchdog.sh; echo $?
fw_closed
```

Check:
- `old-root` lists the moved files;
- the status prints nothing, or only the extra paths you noted in step 4.1;
- the watchdog prints `0`; a `1` with no output means a cron run held the lock, so run it again;
- `DOCKER-USER: closed`. On `OPEN`, do as step 7.13 says.

**Keep `/root/jelly-bootstrap` for a few weeks:** it is your way back. Its copy of `.env` holds
secrets, so it stays root-only and never leaves the host. `~/jelly-bootstrap` holds copies of your
host names and lists: delete its files when you no longer need them.

**Keep the image copy from step 7.2 as long,** then delete it with
`sudo rm -f -- /mnt/media/.image-backup/pi-before-bootstrap.img`. Delete it sooner if the
disk-space alert fires for that disk.

## Rollback

No step below deletes anything. The tunnel config and credentials, the certificates and the app
data stay untouched in every case. Only youtube-manager's database stays migrated, and the old code
runs on it. `.env` keeps its extra `GRAFANA_HOST` and `YTM_ALLOWED_HOSTS` lines, which the old
files ignore.

### Before step 7.4

Nothing that runs has changed. Move the git files aside, and give the folder back to the owner
step 0.4 wrote down:

```bash
sudo mv /srv/jelly-stack/.git "$BAK/git.aside" && sudo mv /srv/jelly-stack/.gitignore "$BAK/gitignore.aside"
sudo chown <owner>:<group> /srv/jelly-stack
ls -a /srv/jelly-stack | grep -E '^\.git'
```

Check: the `ls` prints nothing. The rest does nothing while the old files run:
- `/etc/jelly-stack` and the installed updater;
- the host-only files and the two lines added to `.env`.

Leave them, or move them aside too, and restore `.env` with
`sudo cp -p "$BAK/env.before" /srv/jelly-stack/.env`.

If you held the lock in step 7.3, press Ctrl-C in the second session, then:

```bash
sudo flock -n /var/lock/jelly-stack-docker.lock true && echo FREE || echo HELD
```

Check: `FREE`. A `HELD` can mean a cron run held the lock at that moment: run the line again.
Then expire the silence from step 7.1.

### From step 7.4 on

This covers the checkout or any later step, Part 9 included. Do it in one sitting, holding the
lock as in step 7.3.

1. **Stop the updater first,** so that nothing installs or rolls back on its own. Its state
   moves aside too, so that a second attempt can record the release again:

   ```bash
   sudo touch /etc/jelly-stack/hold
   sudo test -e /usr/local/lib/jelly-stack/update-release.sh && sudo mv /usr/local/lib/jelly-stack/update-release.sh "$BAK/update-release.sh.bootstrap"
   sudo test -e /var/lib/jelly-stack && sudo mv /var/lib/jelly-stack "$BAK/state.bootstrap.$(date +%Y%m%d-%H%M%S)"
   ls /usr/local/lib/jelly-stack/; ls -d /var/lib/jelly-stack 2>/dev/null
   ```

   Check: both `ls` commands print nothing.

2. **Restore every file from the tarball,** with its owner and mode:

   ```bash
   sudo tar -xzpf "$BAK/pre-checkout.tgz" -C /srv/jelly-stack
   (cd /srv/jelly-stack && sudo sha256sum --quiet -c "$BAK/pre-checkout.sha256") && echo 'files: restored'
   awk '$1 == "D" { print $2 }' "$WORK/status.txt" | grep -E '^nginx/conf\.d/.*\.conf$|^grafana/provisioning/.*\.(ya?ml|json)$' |
     while IFS= read -r p; do
       sudo install -d -m 700 "$BAK/added/$(dirname "$p")" && sudo mv "/srv/jelly-stack/$p" "$BAK/added/$p" && echo "moved out: $p"
     done
   ```

   Check: `files: restored`. This also brings back the old root copies if Part 9 moved them. An
   old image-backup copy stays in `$BAK/old-root`, where nothing needs it, because `.gitignore`
   covers it. If step 6.1 left dated copies (`pre-checkout.<date>.tgz`), the oldest holds the host's files
   from before any checkout.

   The last command prints nothing unless section 2 of step 4.1 listed a file in
   `nginx/conf.d` or `grafana/provisioning`. Each `moved out:` file is one the host lacked
   before the checkout:
   - the nginx restart in item 5 then drops a moved vhost;
   - Grafana deletes a moved dashboard within 30 seconds;
   - Grafana keeps the rules, contact points and data sources that a moved `alerting/` or
     `datasources/` file created, since it never deletes them when their file goes.

   If `grafana_rules` in item 5 then prints more than the step 7.3 number, take the moved file's
   rule uids from `sudo grep -E '^[[:space:]]*- uid:' "$BAK"/added/grafana/provisioning/alerting/*`.
   Add each one to the `printf` list in item 5 as `'  - orgId: 1' '    uid: <uid>'`, then run
   that block again.

3. **Restore the cron jobs:** the cron file goes, root's crontab comes back.

   **Cron:** undoes the switch, if step 7.6 made it, and ends with root's crontab from step 6.2.

   ```bash
   sudo test -e /etc/cron.d/jelly-stack && sudo mv /etc/cron.d/jelly-stack "$BAK/cron.d-jelly-stack.bootstrap"
   sudo crontab "$BAK/root-crontab.before"
   ls /etc/cron.d | grep -c jelly-stack
   sudo crontab -l | sudo cmp -s - "$BAK/root-crontab.before" && echo 'crontab: restored'
   ```

   Check: 0, then `crontab: restored`.

4. **Restore the units.**
   - The recover unit:

     ```bash
     sudo systemctl disable update-release-recover
     sudo mv /etc/systemd/system/update-release-recover.service "$BAK/update-release-recover.service.bootstrap"
     ```

   - The mounts unit, when step 7.7 installed it:

     ```bash
     sudo systemctl disable docker-waits-for-mounts
     sudo mv /etc/systemd/system/docker-waits-for-mounts.service "$BAK/docker-waits-for-mounts.service.bootstrap"
     ```

   - **Case A:** run
     `sudo install -m 644 -o root -g root "$BAK/update-firewall.service.before" /etc/systemd/system/update-firewall.service`.
   - **Case B:** check that item 2 brought back `/srv/jelly-stack/update-firewall.service`.
     - If `ls -l /etc/systemd/system/update-firewall.service` shows a regular file, step 7.7 ran:
       run `sudo systemctl disable update-firewall`, then
       `sudo mv /etc/systemd/system/update-firewall.service "$BAK/update-firewall.service.bootstrap"`,
       then `sudo systemctl enable /srv/jelly-stack/update-firewall.service`.
     - If it still shows the link, step 7.7 did not run: leave it.

   Then, in every case:

   ```bash
   sudo systemctl daemon-reload
   systemctl show -p ExecStart update-firewall | grep -o 'path=[^ ;]*'
   systemctl is-enabled update-firewall
   systemctl is-enabled update-release-recover
   systemctl is-enabled docker-waits-for-mounts
   ```

   Check: `path=/srv/jelly-stack/update-firewall.sh` and `enabled`. The recover unit's line and
   the mounts unit's line each say it is not found, or `disabled`.

5. **Recreate and restart with the restored files.** Grafana never deletes a provisioned rule
   just because it left the file. So a temporary file first deletes the rules the
   release added; the restored `rules.yaml` brings back `jelly-stack-load-high` by itself. The
   contact point `discord-heartbeat` stays in Grafana, where nothing uses it any more.

   Before you run the block:
   - `$SVC` is the list from step 7.9. In a new shell, or when that step did not run, set it first:
     `SVC='prometheus squid grafana nginx youtube-manager youtube-worker bgutil-provider'`, plus
     the six media services if step 7.9 named them. The restored compose file then has no masks for
     them. That is the state the host had, and the folder stays root-only.
   - Tdarr must run: the restored `nginx.conf` looks up its address when nginx starts.

   ```bash
   cd /srv/jelly-stack
   held && printf '%s\n' 'apiVersion: 1' 'deleteRules:' \
     '  - orgId: 1' '    uid: jelly-stack-mount-missing' '  - orgId: 1' '    uid: jelly-stack-disk-forecast' \
     '  - orgId: 1' '    uid: jelly-stack-container-critical' '  - orgId: 1' '    uid: jelly-stack-container-logs-absent' \
     '  - orgId: 1' '    uid: jelly-stack-tunnel-config-changed' '  - orgId: 1' '    uid: jelly-stack-disk-busy' \
     '  - orgId: 1' '    uid: jelly-stack-release-check-stale' '  - orgId: 1' '    uid: jelly-stack-alerts-heartbeat' |
     sudo tee grafana/provisioning/alerting/zz-rollback.yaml >/dev/null && echo 'delete file: written'
   fw=$(sudo cat /var/log/update-firewall.log | wc -l)
   held && sudo docker compose config -q && echo 'compose: OK' &&
     sudo docker compose up -d --no-deps --no-build --pull never $SVC &&
     { prom_ready || true; } &&
     sudo docker restart loki promtail grafana nginx blackbox-exporter &&
     sudo docker restart squid &&
     { for i in $(seq 24); do [ "$(sudo docker inspect -f '{{.State.Health.Status}}' squid)" = healthy ] && break; sleep 5; done
       [ "$(sudo docker inspect -f '{{.State.Health.Status}}' squid)" = healthy ] || { echo 'STOP: Squid is not healthy; the firewall was not run'; false; }; } &&
     sudo systemctl restart update-firewall && echo 'restarted'
   fw_closed
   ```

   Check: `delete file: written`, `compose: OK`, `Prometheus Server is Ready.`, `restarted` and
   `DOCKER-USER: closed`. A `STOP` line about Prometheus does not end the block, because Squid and
   the firewall must come back; once it is through, read `sudo docker logs --tail 50 prometheus`.

   A `STOP` line about Squid means Squid did not come back. The firewall keeps its current rules,
   which drop the recreated containers' traffic. Read `sudo docker logs --tail 50 squid`, get
   Squid healthy, and only then run `held && sudo systemctl restart update-firewall` and
   `fw_closed`.

   Wait two or three minutes for the probes, then:

   ```bash
   sudo tail -n +"$((fw + 1))" /var/log/update-firewall.log | grep -E '^\[(ERROR|WARN)|Firewall rules applied successfully'
   snap_targets > "$WORK/targets.rollback"
   diff <(cut -d' ' -f1-3 "$WORK/targets.before") <(cut -d' ' -f1-3 "$WORK/targets.rollback") && echo 'targets: same'
   ```

   Check: one `Firewall rules applied successfully.` line and no `[ERROR]` or `[WARN]` line, then
   `targets: same`. Then check as in steps 7.10 to 7.12:
   - Squid is `healthy`, and `stale_mounts` prints nothing;
   - the OUTPUT chains and the VPN are as in step 7.11;
   - the provisioning log is clean;
   - `grafana_rules` prints the step 7.3 number again.

   Then move the temporary file out of the tree:
   `sudo mv /srv/jelly-stack/grafana/provisioning/alerting/zz-rollback.yaml "$BAK/"`.

6. **Release the lock** (Ctrl-C in the second session). Run the watchdogs and `fw_closed` as in
   step 7.13, with the old paths `/srv/jelly-stack/squid-watchdog.sh` and
   `/srv/jelly-stack/pihole-exporter-watchdog.sh`. Then expire the silence from step 7.1.

Keep `.git` if you want to try again; it changes nothing that runs.

**To try again** after either rollback, with the same release or a newer one:
1. Move `.git` and `.gitignore` aside as "Before step 7.4" says, if they are still there.
2. Run step 0.4 for the stack's state. Its `ls` now also names what the first attempt left:
   - `/etc/jelly-stack`, with `hold` in it after a rollback from step 7.4 on;
   - `/usr/local/lib/jelly-stack`;
   - `/var/lib/jelly-stack`, which the preflight or the alert path watchdog made.

   All are expected.
3. Start again at step 1.4. Step 2.4 installs the updater again.
4. Before step 7.15, remove the hold with `sudo rm /etc/jelly-stack/hold`.

On the repeat, step 5.1 prints `STOP: GRAFANA_HOST is already set`, and step 6.1
`STOP: cloudflared.before exists`. Both are expected; the rest of each step's checks still
apply.

To undo the bootstrap completely, after the files are restored:
- move `.git` and `.gitignore` aside, and give the folder back to its owner, as "Before step
  7.4" says;
- leave the other files the checkout added (`ci/`, `host/`, `scripts/`, `docs/`, `examples/` and
  the `.example` templates), which do nothing, or remove them later.

The last resort is a disk image of the system disk. `/mnt/media/.image-backup/pi.img` holds the
system from before the bootstrap only until the first 03:00 run after step 7.4. From then on, the
image from before is the copy from step 7.2, if you made it. Every image made after Part 6 also
holds `/root/jelly-bootstrap`, so after restoring one you can run the steps above.

## Afterwards

- **Releases** reach the host as [releases.md](releases.md) describes. Majors wait for you, and
  `--status` shows what is installed.
- **Edits to host-only files.** Squid reads its lists only at start, and Prometheus needs a
  restart when an editor replaces a target file. After an edit, run
  `sudo flock -w 600 /var/lock/jelly-stack-docker.lock docker restart squid` (or `prometheus`)
  and check its log.
- **image-backup** stays as it is, updated by hand, until its component is switched on
  ([Switching on image-backup](releases.md#switching-on-image-backup)).
