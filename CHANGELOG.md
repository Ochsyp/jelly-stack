# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). There are no releases: the host runs
what `main` holds once it is deployed. Each entry names the steps the host needs on deploy.

## [Unreleased]

### Added

- The stack's configuration as the host runs it: Docker Compose with 26 services, Squid, nginx,
  Pi-hole, cloudflared, Prometheus and blackbox, Loki, Promtail, Grafana provisioning (data
  sources, dashboards and alert rules), the host scripts and the boot firewall unit, the root
  crontab and fstab for reference, and sanitised seed configs for Jackett and Tdarr in
  `examples/`.
- CI in `.github/workflows/validate.yml`: Compose, promtool on the Prometheus config and on the
  PromQL inside the alert rules, the LogQL inside the alert rules, blackbox, Loki, Promtail
  (`-dry-run`), nginx, Squid, `systemd-analyze verify`, a Grafana provisioning smoke test,
  ShellCheck, yamllint and actionlint. The tool images are pinned to the versions the host ran
  when last bumped by hand.
- `scripts/check-local.sh`, which runs the checks that need no container, and
  `scripts/check-consistency.sh`, which cross-checks addresses, subnets, the timezone and the
  qBittorrent port between `.env.example` and the configs.
- The contribution workflow: [CONTRIBUTING.md](CONTRIBUTING.md), a pull request template, and
  the git hooks in `.githooks`, which refuse commits on and pushes to `main`.
- Phase 2, alert rules: `jelly-stack-mount-missing` (critical, never muted) fires when
  `/mnt/media`, `/mnt/downloads` or `/mnt/jellyfin-config` is not mounted.
  `jelly-stack-disk-forecast` fires when both the 6-hour and the 1-hour trend fill a data
  filesystem within 12 hours. `jelly-stack-container-critical` fires on a fatal or critical log
  line. `jelly-stack-container-logs-absent` fires when no container log reaches Loki for
  15 minutes. `jelly-stack-tunnel-config-changed` fires when the Cloudflare tunnel receives a new
  configuration. `jelly-stack-disk-busy` fires when the NVMe or a USB disk is over 90 % busy for
  15 minutes.
- Phase 22, public cleanup: `scripts/fetch-community-dashboards.sh` downloads Grafana's five
  community dashboards on the host, each pinned to a version and checked against a SHA-256 sum.
  It points the data source input of the cAdvisor, Blackbox and Pi-hole dashboards at the
  provisioned Prometheus, and drops the Storage row of dotdc's Prometheus dashboard, whose
  Kubernetes volume panels have no data here. CI runs it before the Grafana smoke test.
- Phase 22: the secret scan also runs every week over the whole history.
- Phase 23: `scripts/ci/firewall-test.sh` runs `host/update-firewall.sh` against stub `iptables`,
  `ipset`, `docker` and `curl` commands, with no root, Docker or network. It checks the rules a
  full run builds against `scripts/ci/firewall-expected.rules`, that a run which gives up leaves
  the old rules in force, that a failure or a signal during the rebuild restores them, also with
  the terminal gone, and that no step takes a catch-all DROP out of the chain. It also covers
  hung docker and curl calls, a delete that stops early, a subnet that moved and a Squid that
  moves while the run waits for it. `scripts/check-local.sh`, and with it CI, runs it; the lint
  job now stops after 20 minutes.
- Phase 24: CI's configs job runs `scripts/ci/check-image-mask.py` on the model that
  `docker compose --profile '*' config` builds, whatever YAML form the file uses. It fails when a
  service binds the media disk, `/mnt` or `/` without an empty read-only tmpfs over
  `.image-backup` at the same place (cAdvisor's and node-exporter's mounts of `/` excepted),
  binds that folder itself, or when no service binds the media disk at all.
  `scripts/check-local.sh` runs it too where `docker-compose` is on PATH.
  `scripts/check-consistency.sh` fails when `host/crontab` keeps the image outside
  `${DOCKERSTORAGEDIR}/media/.image-backup` or the CI check looks for another folder. It also
  tries the `jelly-stack-backup-stale` regex on image-backup's success line and on lines that
  only contain its words.
- `scripts/check-consistency.sh` checks what cron and systemd run and where their logs go. Each
  tracked file in `host/cron.d/` has a name cron reads (no dot), a newline at its end,
  schedules cron accepts, the user `root` on every job and no bare `%`. Every script a cron job
  or a `host/*.service` unit runs is tracked with its executable bit, and a job that runs an
  installed copy in `/usr/local/lib/jelly-stack/` runs the path a `host/` script names as its
  `INSTALLED_COPY`. Every host script, and
  every script cron or a unit runs, names its log in one `LOGFILE="/var/log/<name>.log"` line.
  That log, every log a cron job writes to, and every alert rule that selects a script have a
  Promtail target under job `jelly-stack-cron` with the same `script` name. Muted alert rules keep
  `execErrState: Alerting`, the others use `KeepLast`. No tracked file matches a `.gitignore`
  rule. Each check first proves on built-in bad samples that it fails (phase 25).
- `host/update-release.sh`, the release updater's check. It lists the repository's release and
  seal tags and takes the newest release in the installed major that is not held, skipped or
  failed. It checks that release's seal against the host's `/etc/jelly-stack/allowed_signers`:
  an annotated `seal/vX.Y.Z` signed by the release key (principal `maintainer`), message
  `jelly-stack vX.Y.Z`, on the same commit as `vX.Y.Z`, that commit on `main` with `VERSION`
  naming it. A tag the host saw that moves or goes stops the run. It fetches into `refs/jsu/`
  without `+` or `--force`, reads only GitHub over SSH with the host's deploy key and pinned host
  key, or HTTPS, and calls no API. Root runs git only in a checkout root owns and alone can
  write, with the config keys that would start a program pinned and no `GIT_*`, TLS or proxy
  variable or `PATH` of the caller. Text from the repository reaches the log as one line of
  printable ASCII. A changed host key, a refused deploy key or a stale ref lock is an `[ERROR]`; a night
  without network is a `[WARN]`. Majors are reported, and unsealed releases warn, then page. A
  skip line may end in a comment; a line that names no release holds everything. `--record`
  records the bootstrap's version, and `--status` shows the state. This version reports what it
  would install (phase 25).
- `scripts/ci/update-release-test.sh` runs the updater offline against a throwaway repository
  with keys made by ssh-keygen and a stub ssh that serves it, in 79 cases. `check-local.sh`
  runs it, and a new CI job runs it inside Debian 12 for bookworm's git and ssh-keygen (phase 25).
- `jelly-stack-release-check-stale` (warning, no mute): no completed release check in 50 hours.
  Grafana now holds 28 alert rules. `scripts/check-consistency.sh` ties its anchored regex to the
  updater's completion line (phase 25).
- `docs/releases.md`: how a release reaches the host, what the host checks, the commands and the
  files (phase 25).
- The updater's preflight, `update-release.sh --preflight vX.Y.Z`, also part of the nightly check.
  It tests a sealed release against the host on a scratch copy, in 24 checks over the release's
  files, what the host must have, Compose and each service config in a throwaway container
  without a network. A release is passed, refused with one `[ERROR]` per problem, or left waiting
  with a `[WARN]` while the host is busy; a refused one is tested again each night. Tool messages
  stay in the root-only `/var/lib/jelly-stack/preflight-detail`. `host/required-paths` lists the
  paths a release needs. Nothing is installed yet, and the host gets this at the bootstrap
  (phase 25).
- `scripts/ci/preflight-test.sh` tests the preflight against a stub Docker, and runs in
  `check-local.sh` and the Debian 12 job. A new CI job runs `scripts/ci/preflight-real.sh`, the
  preflight with the real Compose, systemd-analyze and service images (phase 25).

### Changed

Compared with the files the host runs now:

- The repository names none of the stack's domains. nginx matches each vhost as `<service>.*`.
  The blackbox targets that carry a domain moved to the host-only files
  `prometheus/targets/blackbox-internal-lan.yml` and `blackbox-external.yml`, which Prometheus
  reads through `file_sd_configs`. The hostnames the external probes may reach through Squid
  moved to the host-only `squid/blackbox_targets.txt`. Grafana's hostname comes from
  `GRAFANA_HOST` in `.env`. Each host-only file has a committed `.example`.
- `host/fstab.example` holds placeholders for the disk IDs; the host's `/etc/fstab` keeps the
  real ones.
- The host scripts are committed executable.
- Phase 2: the disk-space rule also covers `/mnt/downloads` and `/mnt/jellyfin-config`, and
  ignores only the backup image's partitions and node-exporter's own bind mounts.
- Phase 2: the crash-loop rule counts in-place restarts (`resets()` of the CPU counter), which
  `restart: unless-stopped` causes and the container start time never showed.
- Phase 2: Promtail raises qBittorrent's file errors (disk full, I/O error) to level error, and
  the app-log-error rule leaves them to the container rules.
- Phase 2: the blackbox probes run every 60 seconds with a 15-second timeout. Prometheus caps its
  data at 10 GB on top of the 30-day retention. The home dashboard refreshes every minute, and the logs
  dashboard no longer refreshes on its own.
- `.env.example` and the Grafana mute timing name the zone `CET`, which has the same offsets and
  daylight-saving dates as the zone the host uses, so the mute windows keep their local times.
- The files the host runs outside Docker live in `host/`: the update scripts, both watchdogs,
  `update-firewall.service` and the reference crontab. `fstab` is now `host/fstab.example`, so
  its name says it is never installed as is. The crontab, the unit's `ExecStart`,
  `update-containers.sh` and `squid-watchdog.sh` call the scripts at their new paths.
- Phase 22: Squid reads Bazarr's subtitle providers and the indexer sites from the host-only
  files `squid/subtitle_domains.txt` and `squid/torrent_domains.txt`, each with a committed
  `.example`, so the repository names none of the sites the stack uses beyond the two neutral
  samples in those examples.
- Phase 22: once the fetch script has run, Node Exporter Full's data source variable no longer
  presets Prometheus; Grafana picks the first Prometheus data source, here the only one.
- Phase 22: `.gitignore` ignores the `jackett/`, `jellyfin/`, `tdarr/` and `downloads/` trees
  whole, so a new file an app writes there cannot be committed by accident.
- Phase 22: `SECURITY.md` sends reports to GitHub's private vulnerability reporting, and
  `CONTRIBUTING.md` keeps third-party files out of the repository. The README names image-backup
  without a link while that repository is private.
- Phase 22: the secret scan no longer uploads a SARIF artifact; its findings, with each secret
  redacted, stay in the job log and summary.
- `squid/torrent_domains.txt.example` and `squid/subtitle_domains.txt.example` explain how to
  fill the host-only lists: where each host comes from, the leading dot and the overlaps that
  stop Squid 6 at start, how to apply a change and how to find a host Squid still denies. They
  name no indexer, tracker or subtitle site beyond `indexers.prowlarr.com` and
  `.opensubtitles.com`. Squid's comments no longer say it proxies the trackers, which
  qBittorrent reaches directly.
- `cloudflared/config.yml` is host-only, like the other files that name the stack's domains:
  the repository carries `cloudflared/config.yml.example`, which explains how to fill it, and
  git ignores the host's copy. Compose refuses to start cloudflared while the file is missing,
  where it used to create an empty folder in its place. yamllint also checks the
  `.yml.example` files.
- Phase 24: the nightly image is `/mnt/media/.image-backup/pi.img`, in a folder that root owns
  with mode `0700`, where image-backup 2.0.0 also keeps its weekly copies (`pi.YYYY-MM-DD.img`,
  the newest three). `host/crontab` names the new path and explains `-g`, `-o` (only
  `--exclude=PATTERN` and `--exclude-from=/FILE`) and `-i` for a new image.
- Phase 24: `jelly-stack-disk-space` also ignores image-backup's mount points,
  `/run/image-backup/mnt` and, from version 1.0.0, `/tmp/img-backup-mnt`.
- Phase 24: `jelly-stack-backup-stale` counts only image-backup's own success line: the `[INFO]`
  tag, its timestamp, then exactly `Backup finished successfully`. A copied file whose path holds
  those words, which rsync lists in the same log, no longer counts as a backup.
- Phase 24: `/srv/jelly-stack/image-backup` is a link to image-backup's checkout in
  `/opt/image-backup`, which cron runs as `/usr/local/sbin/image-backup`; the README and
  `.gitignore` say so.
- Phase 24: the first nightly mute window ends at 04:30 instead of 03:45. Once a week
  image-backup also copies the whole image on the USB disk, which can keep that disk saturated
  past 03:45, and `jelly-stack-disk-busy` would then page as the window closed. The backup's own
  rules carry no mute, so a failed backup still pages at once. The README names the disk-I/O
  rule among the muted ones and gives the windows' times.
- Phase 24: `docker-compose.yml` and `host/fstab.example` name the system disk an NVMe drive, as
  the disk-busy rule already did, and the README calls it the system disk, where all three said
  SD card. The fstab comment also lists what else that disk holds: `/srv/jelly-stack` and the
  two loop images.
- The cron jobs move from `host/crontab` to `host/cron.d/jelly-stack`, a file for `/etc/cron.d/`
  that names the user `root` on each job; a host that keeps root's crontab uses the same lines
  without that field. The 05:07 container update now waits up to 30 minutes for the update lock
  instead of 10, and logs an `[ERROR]` when it gives up, as the 06:00 host update does; before,
  a lock it never got skipped the night in silence (phase 25).
- Alert rules that no mute timing covers use `execErrState: KeepLast`, so a Loki or Prometheus
  restart by the nightly jobs no longer pages through them. Muted rules keep `Alerting`, so a
  data source that stays down outside the mute windows still pages (phase 25).
- `host/cron.d/jelly-stack` runs the installed updater at 04:57. Promtail ships its log as
  `script: update-release`, and the cron pipeline now redacts credentials before the level, as
  the container pipeline does (phase 25).
- `validate.yml` starts on a push to `main` and on pull requests, so a push to a pull request's
  branch runs the checks once instead of twice. A branch without a pull request and a release tag
  no longer start it; `secret-scan.yml` still scans every push.
- The release updater tells a lasting fault from a lost night by more than git's wording. After
  a failed call whose message no list knows, it knocks on GitHub's port, sending nothing: no
  answer is a night without network, a `[WARN]`; an answer means git fails while the network
  works, a `[WARN]` on the first night and an `[ERROR]` from the second. A run that stops early
  keeps the first night of every open notice (requests r15 and r16).
- `update-release.sh --status` says when it cannot read `/etc/jelly-stack` or a file it shows,
  instead of leaving the hold and skip lines out, and prints every stored line as plain text.
- The release updater installs the release it chose once the preflight passed, between 04:55 and
  06:15 and under the stack's update lock, with image-backup idle. It recreates only the services
  whose config changed, restarts those whose config files changed, restarts Squid last, runs the
  release's firewall script and then a health gate of up to five minutes and a one-minute soak.
  Any failure, an error or TERM rolls back to the previous release, puts the failed one on the
  failed list and pages. New modes: `--apply vX.Y.Z` (majors too, as a transient systemd unit),
  `--rollback` and `--health`. A release can turn a tracked file host-only: the install carries
  the host's copy across (phase 25d).
- An install that a power cut or a kill stopped is finished, when its gate had passed, or undone
  from the copies it kept: at boot by the new `update-release-recover.service`, which runs
  `update-release.sh --recover`, or by the next nightly run. An undone release goes on the failed
  list. A stale `.git/index.lock` is removed only when no git process runs. While an install is
  unfinished, `update-containers.sh` logs an `[ERROR]` and does nothing, and the two watchdogs
  stay silent. `--status` shows an unfinished install (phase 25d, part 2).
- The release updater can keep image-backup in `/opt/image-backup` up to date as a second
  component: the newest release in the installed major whose `vX.Y.Z` tag is signed with the
  release key and says `image-backup vX.Y.Z`, or that has a `seal/vX.Y.Z` tag; a checkout only
  while no backup runs; then `bash -n`, `-h` and `--version` of the script, and the previous
  release back on any failure. It stays off until `/etc/jelly-stack/image-backup.remote` names the
  repository; `docs/releases.md` says how to switch it on. New: `--record vX.Y.Z --component
  image-backup`, and `--status` and the completion line name both components (phase 25e).
- A rollback enables a replaced unit again only when the install had enabled it, and a failed
  re-enable is a `[WARN]` instead of a failed rollback (review of pull request 9).
- The six small points of the review of pull request 8: a night on which git lists the
  repository ends the "git fails" count; a stop that cannot save its notices only warns; a
  timed-out git call in checks 13 and 14 waits instead of refusing; a manual run never pages for
  the nightly fault count; the preflight waits when Docker cannot say which image a container
  runs; and the harness runs the unreadable-folder cases as an unprivileged user when it runs as
  root.

### Removed

- Phase 2: `jelly-stack-load-high`, through `deleteRules`. Load counts the ffmpeg threads queued
  under Tdarr's CPU cap, and pressure stall data does not exist on this kernel, so the rule
  could not fire on real saturation; `jelly-stack-disk-busy` and `jelly-stack-cpu-critical`
  cover it.
- Phase 22: Grafana's five community dashboards in `grafana/provisioning/dashboards/community/`,
  so the repository carries no third-party file. Two of them name no licence that allows
  redistribution. The host keeps its copies, which git now ignores, until the fetch script
  replaces them.
- Phase 22: the saved Jackett indexer settings in `examples/jackett/Indexers/`, which named the
  indexer sites. Jackett keeps its own settings on the host.

### Fixed

- The preflight waits instead of paging when Docker cannot say whether a container that nginx
  or Squid names runs, or when a signal, such as a restart of Docker, ends a config check. Before,
  the first counted as a missing container, and the second as a config the tool rejected.
- The preflight refuses a release when git cannot list what it changes, or cannot tell whether a
  file it deletes would become ignored; before, those errors were swallowed and the checks passed.
- A preflight that stops before its end leaves `unfinished` as its result, so `--status` never
  shows the outcome of an older run as this one's. A check that waits for a container no longer
  pulls its image first.

### Security

- Phase 2: Promtail redacts secrets in both pipelines before they reach Loki: quoted JSON
  values of password, passkey, token and API key fields; `access_token=`, `api_key=`, `token=`
  and similar parameters, camelCase ones such as `jellyfinApiKey=` and `accessToken=` included; Bearer and Basic authorisation headers; passwords in URLs; and Discord
  webhook tokens. Lines Loki already holds keep their keys until its 30-day retention drops them,
  so rotate the Prowlarr, Radarr and Sonarr API keys.
- Phase 2: Loki no longer sends usage reports.
- Phase 23, firewall without an open window: rebuilding `DOCKER-USER` no longer lets container
  traffic through unfiltered. `update-firewall.sh` fetches Cloudflare's lists, waits for the
  core containers and for Squid, reads the addresses and checks every rule before it changes the
  chain. It then puts the conntrack ACCEPT and the three catch-all DROPs on top of the old
  rules, deletes the old rules and inserts each new one above the DROPs. A connection no rule
  allows yet is dropped for the few seconds this takes, where the flush let everything through.
  A failure or an INT, TERM or HUP signal during the rebuild restores the rules that were in
  force, even when the terminal is gone, and a run killed outright leaves the chain closed. The
  restore puts back `DOCKER-USER` alone, in one transaction, and only when the saved chain
  closed every current subnet; otherwise the partial chain stays. Once the rules are complete,
  a later failure, such as the seerr restart's, keeps them. Each wait gives up after five
  minutes of uptime, each Cloudflare fetch after 30 seconds and each docker call after 10, all
  with the old rules in force; the seerr restart, once the new rules are in, gives up after 60.
  `update-firewall.service` stops a run after 30 minutes. The script no longer flushes the
  host's `OUTPUT` chains, which it never refilled. After a boot the chain is still open until
  the first run completes; the boot unit now retries a failed run every two minutes.
- Phase 24, image-backup's image hidden from the media containers: Jellyfin, Tdarr and its node
  (at `/media`) and Radarr, Sonarr and Bazarr (at `/data/media`) each get an empty read-only
  tmpfs over `.image-backup`, so none of them can read or change the image of the system disk or
  its weekly copies, which hold `.env` and every host key. The folder is root's alone, but
  Jellyfin, which the tunnel publishes, runs as root in its container and reads and writes past
  that; for it the mount is the only protection. Before the image moved into that folder, every
  container that mounts the disk could read it, since image-backup 1.0.0 never set its mode, and
  a container whose user could write to the image or to `/mnt/media` could change or replace it;
  Jellyfin could change it until the mount. Deploy step 2 says what that means for the secrets
  in it and for the image and its copies. cAdvisor, which is privileged, and Promtail, which
  holds the Docker socket, can still reach the image as root, as they can every host file; phase
  16 takes that up. node-exporter mounts `/` too, but runs as `nobody`, which the folder's mode
  keeps out.

### Deploy

A host that still runs the files from before the import applies every section below from this
tree, in order. Three things reach ahead:

- Phase 22's step 1 comes before the import's step 3: the `squid.conf` and `docker-compose.yml`
  the import copies already need its two Squid lists, and that copy overwrites the `squid.conf`
  the lists are taken from.
- Whenever a step copies `grafana/provisioning/`, keep the host's dashboards in
  `grafana/provisioning/dashboards/community/`: the repository no longer carries them, and phase
  22's step 4 replaces them with the pinned versions.
- Phase 24's steps 1 to 6 and 8 may come before the import, so that the media containers stop
  seeing image-backup's image. Step 5 then copies no file. Keep the host's file with
  `sudo cp -p /srv/jelly-stack/docker-compose.yml /root/docker-compose.yml.pre-phase24`. Then
  copy each of the six `type: tmpfs` blocks over `.image-backup`, with the comment lines above
  it, from this tree's `docker-compose.yml` to the end of the same service's `volumes:` in
  `/srv/jelly-stack/docker-compose.yml`, as in this tree: after `${DOCKERSTORAGEDIR}/media:/media`
  in jellyfin, `${DOCKERSTORAGEDIR}/media:/data/media` in bazarr,
  `${DOCKERSTORAGEDIR}/downloads:/data` in radarr and sonarr, and
  `${DOCKERSTORAGEDIR}/media/tdarr-cache:/app/cache` in tdarr and tdarr-node.
  `sudo diff /root/docker-compose.yml.pre-phase24 /srv/jelly-stack/docker-compose.yml` must show
  no line that starts with `<` and six lines that end in `/.image-backup`. Then run the rest of
  step 5 as written. If one of its checks before the hard-link check fails, copy the kept file
  back and run the same `flock` line again; a hard link that check finds goes as step 5 says,
  and the masks stay. The firewall run in it is still the old script, which flushes
  `DOCKER-USER` first and leaves it open until its last rule is in:
  `sudo iptables -S DOCKER-USER | tail -n 3` must then print the three `-s <subnet> -j DROP`
  rules. Steps 7 and 9 wait until the sections before phase 24 are deployed. The import's copy
  of `docker-compose.yml` then brings the same blocks and changes none of the six services.

The import, in this order, before the next `docker compose up` or the nightly update at 05:07:

1. Add `GRAFANA_HOST=` with Grafana's LAN hostname to `/srv/jelly-stack/.env`.
2. Create `prometheus/targets/blackbox-internal-lan.yml`, `prometheus/targets/blackbox-external.yml`
   and `squid/blackbox_targets.txt` from their `.example` copies, with the real hostnames.
   Compose refuses to start Prometheus and Squid while one is missing, and without Squid the
   stack has no egress.
3. Copy the changed files to `/srv/jelly-stack`, then run
   `docker compose up -d prometheus squid grafana` and `docker exec nginx nginx -s reload`.
4. Check that every `blackbox-internal` and `blackbox-external` target is still up in Grafana.

Phase 2, after the import:

1. Copy `grafana/provisioning/`, `prometheus/prometheus.yml`, `loki/loki-config.yml`,
   `promtail/promtail-config.yml` and `docker-compose.yml` to `/srv/jelly-stack`.
2. Run `docker compose up -d prometheus`, then `bash update-firewall.sh`
   (`bash host/update-firewall.sh` once the `host/` folder below is deployed), because the
   recreated container may get a new address.
3. Run `docker restart loki promtail grafana`.
4. `docker logs grafana 2>&1 | grep logger=provisioning | grep -iE 'level=(error|crit)'` must
   print nothing. Grafana then holds 28 alert rules and no `jelly-stack-load-high`.

Time zone: nothing to do on the host. The next copy of `grafana/provisioning/` brings the `CET`
location for the mute timing, which keeps every mute window at the same local time.

The `host/` folder, in this order, so that cron and the boot firewall never point at a missing
file. Each step ends with a check that fails when the step did not take:

1. Copy `host/` to `/srv/jelly-stack/host/` and leave the old copies in place. Give the five
   scripts the owner and mode the old copies have (`stat -c '%U:%G %a' /srv/jelly-stack/*.sh`
   shows them). `ls -l /srv/jelly-stack/host/*.sh` must show all five as executable.
2. Edit root's crontab with `sudo crontab -e` so the four script lines run
   `/srv/jelly-stack/host/<script>.sh`; `host/cron.d/jelly-stack` shows the result, without
   the `root` field.
   `sudo crontab -l | grep -E '/srv/jelly-stack/[a-z-]+\.sh'` must then print nothing.
3. Outside 05:00-06:30 and while `docker ps` shows Squid healthy: `systemctl cat update-firewall`
   names the installed unit file on its first line. If that is a regular file in
   `/etc/systemd/system`, copy `host/update-firewall.service` over it. If it is
   `/srv/jelly-stack/update-firewall.service` or a link to it, run
   `sudo systemctl disable update-firewall`, then
   `sudo systemctl enable /srv/jelly-stack/host/update-firewall.service`. Then run
   `sudo systemctl daemon-reload` and `sudo systemctl restart update-firewall`, which rewrites
   the rules, waits for the core containers and restarts seerr.
   `systemctl show -p ExecStart update-firewall` must name
   `/srv/jelly-stack/host/update-firewall.sh`, `systemctl is-enabled update-firewall` must
   print `enabled`, and `/var/log/update-firewall.log` must end with a run that logged no error.
4. Run each watchdog once as cron does, outside 05:00-06:30:
   `sudo flock -n /var/lock/jelly-stack-docker.lock /srv/jelly-stack/host/squid-watchdog.sh; echo $?`
   must print 0, and the same for `pihole-exporter-watchdog.sh`. After the next 05:07 and
   06:00 runs, `/var/log/update-containers.log` must show `Jelly Stack update complete.` and
   `/var/log/update-host.log` must show `Host update complete.` from those runs.
5. Only then delete the old copies from `/srv/jelly-stack`: the five scripts,
   `update-firewall.service`, `crontab` and `fstab`.

Phase 22, after the `host/` folder:

1. Before the import's step 3, keep a copy of the `squid.conf` the host runs, then create
   `squid/subtitle_domains.txt` and `squid/torrent_domains.txt` in `/srv/jelly-stack` from their
   `.example` copies, one host per line: every host of its `torrent_domains`, and every host of
   its `metadata_domains` that this tree's `metadata_domains` no longer lists. Compose refuses to
   start Squid while one is missing, and without Squid the stack has no egress.
2. Copy `squid/squid.conf`, `docker-compose.yml`, `.gitignore`,
   `scripts/fetch-community-dashboards.sh`, `grafana/provisioning/dashboards/dashboards.yml` and
   `grafana/provisioning/dashboards/community/README.md` to `/srv/jelly-stack`, keeping the host's
   dashboards as above.
3. Outside 05:00-06:30, run `sudo flock /var/lock/jelly-stack-docker.lock sh -c
   'cd /srv/jelly-stack && docker compose up -d squid && bash host/update-firewall.sh'`, because
   the recreated container may get a new address. Then
   `docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' squid | grep -c _domains.txt`
   must print 2, `docker logs --since 5m squid 2>&1 | grep -E 'FATAL|ERROR|empty ACL'` must print
   nothing, and `/var/log/update-firewall.log` must end with a run that logged no error.
4. Run `sudo bash /srv/jelly-stack/scripts/fetch-community-dashboards.sh`, which needs `python3`
   and must end with five `Installed` lines; it replaces the community dashboards with the pinned
   versions. Grafana re-reads the folder every 30 seconds and needs no restart. A minute later,
   `docker logs --since 2m grafana 2>&1 | grep logger=provisioning | grep -iE
   'level=(error|crit)'` must print nothing, and all five community dashboards must still open.
5. Test every enabled subtitle provider in Bazarr and every indexer in Prowlarr and Jackett; each
   must pass as before.

`cloudflared/config.yml`, host-only: keep the host's file, which this tree no longer carries, and
never copy a tree over it that still does. A new host creates it from
`cloudflared/config.yml.example`. `test -f /srv/jelly-stack/cloudflared/config.yml` must succeed
before the next `docker compose up`. That run recreates cloudflared once, because its mount
changed, and the tunnel drops for a few seconds. The nightly update at 05:07 does this, inside
the mute window, and rewrites the firewall afterwards.

Phase 23, after the `host/` folder:

1. Copy `host/update-firewall.sh` and `host/update-firewall.service` to `/srv/jelly-stack/host/`,
   keeping the script's owner and mode. If `systemctl cat update-firewall | head -n 1` names
   `/etc/systemd/system/update-firewall.service`, copy `host/update-firewall.service` over that
   file too. Then run `sudo systemctl daemon-reload`;
   `systemctl show -p TimeoutStartUSec -p Restart -p RestartUSec update-firewall` must print
   `TimeoutStartUSec=30min`, `Restart=on-failure` and `RestartUSec=2min`.
2. Outside 05:00-06:30 and while `docker ps` shows Squid healthy, run
   `sudo systemctl restart update-firewall`. `/var/log/update-firewall.log` must end with a run
   that logged `Firewall rules applied successfully.` and no `[ERROR]` line, and
   `sudo iptables -S DOCKER-USER | tail -n 3` must print the three `-s <subnet> -j DROP` rules.

Phase 24, after phase 23. Steps 1 to 3 are what image-backup 2.0.0 itself requires; a host that
made them when it installed that version only runs their checks. Run each step outside
02:55-04:30 and 05:00-06:30:

1. Root must own `/`, `/mnt` and `/mnt/media`, and only root may write to them, except that
   the group of a sticky `/mnt/media` may write to it too:
   `stat -c '%U %a %n' / /mnt /mnt/media` must print `root 755` for each, or `root 1775` for a
   sticky `/mnt/media`, which stays as it is. If it prints anything else for `/mnt/media`, run
   `sudo chown root:root /mnt/media && sudo chmod 755 /mnt/media`. The media folders inside
   keep their owners, and the apps keep writing inside them; a new top-level folder is then
   made by hand, for example `sudo install -d -o 1000 -g 1000 /mnt/media/<name>` with `PUID`
   and `PGID` from `.env`. Nothing in the stack may change the owner or mode of `/mnt/media`.
2. Create the folder and move the image into it while no backup runs:
   `sudo install -d -m 0700 -o root -g root /mnt/media/.image-backup`, then
   `sudo flock -n /run/image-backup.lock mv /mnt/media/pi.img /mnt/media/.image-backup/pi.img`
   (exit 1 means a backup holds the lock: try again later). A host that ran image-backup 2.0.0
   with the image still in `/mnt/media` has weekly copies there too, where no mask reaches them.
   `sudo find /mnt/media -maxdepth 1 -name 'pi.[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].img*'`
   lists them; move each file it prints with
   `sudo flock -n /run/image-backup.lock mv <file> /mnt/media/.image-backup/`. Then the `find`
   must print nothing.
   `sudo stat -c '%U:%G %a %n' /mnt/media/.image-backup /mnt/media/.image-backup/pi.img` must
   print `root:root 700` and, once image-backup 2.0.0 has run, `root:root 600`. The disk needs
   room for four copies of the image beside it, counting those that exist: compare
   `sudo du -h /mnt/media/.image-backup/pi.img` with `df -h /mnt/media`. The image holds every
   secret of the host. In `/mnt/media` every container that mounts the disk could read it, and
   Jellyfin, as root, still can in `.image-backup` until step 5, whatever the mode: treat those
   secrets as exposed, as image-backup's 2.0.0 migration notes say for a readable image. Where
   the image belonged to the apps' user with mode 775, the apps could also change it, and
   Jellyfin as root always could. A change that keeps a file's size and time, or a file added at
   a path the run excludes, survives every nightly run, and each weekly copy is a plain copy of
   the image: do not restore from the image or its copies. Step 6 changes the secrets once the
   masks are in, and then replaces the image and its copies.
3. Point root's crontab at the new path with `sudo crontab -e`; `host/cron.d/jelly-stack`
   shows the line, without the `root` field.
   `sudo crontab -l | grep -v '^[[:space:]]*#' | grep -c ' /mnt/media/\.image-backup/pi\.img$'`
   must print 1, and
   `sudo crontab -l | grep -v '^[[:space:]]*#' | grep -c '/srv/jelly-stack/image-backup'` must
   print 0. `grep -v` leaves out comment lines, which cron ignores: a comment in
   `host/cron.d/jelly-stack` names `/srv/jelly-stack/image-backup`.
4. Link image-backup's checkout into the stack folder. Cron must reach the checkout directly:
   `readlink /usr/local/sbin/image-backup` must print `/opt/image-backup/image-backup`. If it
   names a path in `/srv/jelly-stack`, run
   `sudo ln -sfn /opt/image-backup/image-backup /usr/local/sbin/image-backup` first. If
   `/srv/jelly-stack/image-backup` exists and `readlink` does not print `/opt/image-backup` for
   it, move it out of the tree, keeping it:
   `sudo mv /srv/jelly-stack/image-backup /root/image-backup.pre-split`. Then run
   `sudo ln -sT /opt/image-backup /srv/jelly-stack/image-backup`, which refuses a path that
   exists. `readlink /srv/jelly-stack/image-backup` must print `/opt/image-backup`, and
   `/srv/jelly-stack/image-backup/image-backup --version` must print what
   `/usr/local/sbin/image-backup --version` prints.
5. Copy `docker-compose.yml` to `/srv/jelly-stack`. A host that still runs the files from before
   the import adds the six blocks by hand instead, as the third item at the start of Deploy says.
   `cd /srv/jelly-stack && docker compose config -q && echo 'compose: OK'` must print
   `compose: OK`. Then recreate the six containers that mount the media disk, restart Squid,
   whose ACLs name Tdarr's addresses, and rewrite the firewall for their new addresses:
   `sudo flock /var/lock/jelly-stack-docker.lock sh -c 'cd /srv/jelly-stack && docker compose up -d --no-deps jellyfin tdarr tdarr-node radarr sonarr bazarr && docker restart squid && systemctl restart update-firewall'`.
   Jellyfin drops its streams for a moment. Then
   `for c in jellyfin tdarr tdarr-node radarr sonarr bazarr; do sudo awk -v c="$c" '$2 ~ /^\/(data\/)?media\/\.image-backup$/ { split($4, o, ","); print c, $3, o[1] }' "/proc/$(docker inspect -f '{{.State.Pid}}' "$c")/mounts"; done`
   must print six lines, each `<container> tmpfs ro`, and
   `docker exec jellyfin ls -A /media/.image-backup` must print nothing.
   `/var/log/update-firewall.log` must end with a run that logged
   `Firewall rules applied successfully.` and no `[ERROR]` line, and Jellyfin, Radarr, Sonarr,
   Bazarr and Tdarr must still open and list their libraries.
   `sudo find /mnt/media/.image-backup -maxdepth 1 -type f -links +1` must print nothing. A file
   it prints has another name on the disk, a hard link a container made while it reached the
   folder, which no mask covers: `sudo find /mnt/media -xdev -samefile <file>` lists every name,
   and each one outside `.image-backup` must go.
6. Change the secrets now, not earlier: each 03:00 run rewrites the image in place, so before
   step 5's masks Jellyfin could read the new ones in it. Then replace the image and its weekly
   copies, so that none holds an old secret or a change made while the containers could write to
   it. Start between 07:00 and 23:00, so that the run ends before 02:55, and only with room on the
   disk for two more images; the run keeps the USB disk busy, and `jelly-stack-disk-busy` may page
   while it runs. Move them aside with
   `sudo flock -n /run/image-backup.lock sh -c 'install -d -m 0700 /mnt/media/.image-backup/old && mv /mnt/media/.image-backup/pi*.img /mnt/media/.image-backup/old/'`
   (exit 1 means a backup holds the lock: try again later), then build a new image from the
   live system, inside tmux or screen so that a dropped session cannot stop it, with
   `sudo /usr/local/sbin/image-backup -g 12288 -o "--exclude=/srv/jelly-stack/downloads/downloads.img" -i /mnt/media/.image-backup/pi.img`.
   When `sudo tail -n 1 /var/log/image-backup.log` shows that run's
   `Backup finished successfully`, delete the old ones with
   `sudo sh -c 'rm -- /mnt/media/.image-backup/old/*.img && rmdir /mnt/media/.image-backup/old'`.
   If that run fails instead, read its `[ERROR]` lines and put the old ones back before 02:55 with
   `sudo flock -n /run/image-backup.lock sh -c 'mv -f /mnt/media/.image-backup/old/pi*.img /mnt/media/.image-backup/ && rmdir /mnt/media/.image-backup/old'`,
   which also replaces a half-built `pi.img`; then build the new image another day.
7. Copy `grafana/provisioning/alerting/rules.yaml` and
   `grafana/provisioning/alerting/mutetimes.yaml` to the same folder in `/srv/jelly-stack` and run
   `docker restart grafana`. A minute later,
   `docker logs --since 2m grafana 2>&1 | grep logger=provisioning | grep -iE 'level=(error|crit)'`
   must print nothing, Grafana holds 28 alert rules, and the mute timing
   `nightly-maintenance` lists 02:55-04:30 and 04:55-07:00. Three minutes after the restart,
   "Nightly backup hasn't succeeded recently" must show an evaluation later than the restart and
   the state Normal.
   `sudo grep -cE '^\[INFO\] +\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] Backup finished successfully$' /var/log/image-backup.log`
   must print a number above 0.
8. After the next 03:00 run: the last line of `/var/log/image-backup.log` is image-backup's
   success line, which ends in `Backup finished successfully`;
   `findmnt -R /run/image-backup/mnt` and `findmnt -R /tmp/img-backup-mnt` print nothing; and
   `sudo ls -l /mnt/media/.image-backup` lists `pi.img` and the weekly copies, each
   `-rw-------` and owned by root.
9. After the next weekly copy, due 7 days after the date in the newest
   `/mnt/media/.image-backup/pi.YYYY-MM-DD.img`: no notification arrived between 02:55 and 04:30,
   and the history of "Disk I/O saturated" shows it back to Normal before 04:30.

Phase 25, cron jobs and error states, after phase 24. Run it outside 02:55-04:30 and
05:00-06:30, so that no daily job runs twice while root's crontab and the cron.d file both hold
it:

1. Install the cron.d file first, then take the stack's jobs out of root's crontab, keeping a
   copy of it:
   `sudo install -o root -g root -m 0644 -t /etc/cron.d /srv/jelly-stack/host/cron.d/jelly-stack`,
   then `sudo sh -c 'set -C; crontab -l > /root/crontab.pre-phase25'` (if it says the file
   exists, keep that file: it holds root's crontab from a first try), then `sudo crontab -e` to
   delete every job line of the stack with its comments, keeping any other line. Until that
   save, both copies run: a second watchdog run finds the lock taken and exits, and the heartbeat
   writes twice.
   `sudo crontab -l | grep -v '^[[:space:]]*#' | grep -cE 'jelly-stack|image-backup|cron-canary'`
   must print 0, and
   `cmp /srv/jelly-stack/host/cron.d/jelly-stack /etc/cron.d/jelly-stack && echo same` must print
   `same`.
   Five minutes later, `tail -n 1 /var/log/cron-canary.log` shows a heartbeat written after the
   install. The way back:
   `sudo crontab /root/crontab.pre-phase25 && sudo rm /etc/cron.d/jelly-stack`.
2. Copy `grafana/provisioning/alerting/rules.yaml` to the same folder in `/srv/jelly-stack` and
   run `docker restart grafana`. A minute later,
   `docker logs --since 2m grafana 2>&1 | grep logger=provisioning | grep -iE 'level=(error|crit)'`
   must print nothing, Grafana holds 28 alert rules, and a rule without a mute timing,
   such as "Cron or update script reported an error", shows Keep Last State for execution
   errors. `jelly-stack-release-check-stale` fires from this restart until the first release
   check completes after the bootstrap; silence it until then.

Phase 25, the release check: nothing to do by hand. The v1.0.0 bootstrap installs the updater
and its files in `/etc/jelly-stack` and `/var/lib/jelly-stack`, and installs and enables
`update-release-recover.service`. The updater needs
`/srv/jelly-stack` and its `.git` owned by root, and `.git` and its config writable by root
alone; the bootstrap leaves them so. Until then the 04:57 line of `/etc/cron.d/jelly-stack` finds
no updater and runs nothing. `jelly-stack-release-check-stale` fires as soon as Grafana loads
this `rules.yaml`, because no check has completed yet, and stays firing until the first check
after the bootstrap: copy `rules.yaml` at the bootstrap, or silence that rule until then.

[Unreleased]: https://github.com/Ochsyp/jelly-stack/commits/main
