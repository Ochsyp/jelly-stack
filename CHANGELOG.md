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

### Deploy

A host that still runs the files from before the import applies every section below from this
tree, in order. Two steps reach ahead:

- Phase 22's step 1 comes before the import's step 3: the `squid.conf` and `docker-compose.yml`
  the import copies already need its two Squid lists, and that copy overwrites the `squid.conf`
  the lists are taken from.
- Whenever a step copies `grafana/provisioning/`, keep the host's dashboards in
  `grafana/provisioning/dashboards/community/`: the repository no longer carries them, and phase
  22's step 4 replaces them with the pinned versions.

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
   print nothing. Grafana then holds 27 alert rules and no `jelly-stack-load-high`.

Time zone: nothing to do on the host. The next copy of `grafana/provisioning/` brings the `CET`
location for the mute timing, which keeps every mute window at the same local time.

The `host/` folder, in this order, so that cron and the boot firewall never point at a missing
file. Each step ends with a check that fails when the step did not take:

1. Copy `host/` to `/srv/jelly-stack/host/` and leave the old copies in place. Give the five
   scripts the owner and mode the old copies have (`stat -c '%U:%G %a' /srv/jelly-stack/*.sh`
   shows them). `ls -l /srv/jelly-stack/host/*.sh` must show all five as executable.
2. Edit root's crontab with `sudo crontab -e` so the four script lines run
   `/srv/jelly-stack/host/<script>.sh`; `host/crontab` shows the result.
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

[Unreleased]: https://github.com/Ochsyp/jelly-stack/commits/main
