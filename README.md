# jelly-stack

My self-hosted media, download and monitoring stack on a Raspberry Pi: 26 Docker
Compose services behind a deny-all egress proxy and a Cloudflare tunnel, with host-side
firewalling, automation and alerting. This repository holds the deployed configuration
and documents how the pieces fit together. Most images track `:latest` and are re-pulled
nightly; youtube-manager and its token provider are pinned
([releases, Pinned images](docs/releases.md#pinned-images)).

> **Status:** the host joined through the one-time bootstrap ([docs/bootstrap.md](docs/bootstrap.md))
> and installs only releases the owner sealed (see [docs/releases.md](docs/releases.md)). The
> repository follows the [shared repository standard](https://github.com/Ochsyp/repo-standard). Every pull request and every push to `main`
> runs its `ci` workflow, with this repository's three stages in `ci/`. Locally,
> `bash scripts/check-local.sh` runs the checks that need no CI runner. Architecture
> documentation and diagrams follow.

## Services

| Area | Services |
|---|---|
| Media | Jellyfin, Seerr |
| Downloads and indexers | qBittorrent, Jackett, Prowlarr, Radarr, Sonarr, Bazarr, FlareSolverr |
| YouTube | youtube-manager and youtube-worker (from [youtube-manager](https://github.com/Ochsyp/youtube-manager)'s image), plus the bgutil-provider PO-token sidecar |
| Transcoding | Tdarr server and node |
| Network and access | Cloudflare tunnel, Squid egress proxy, nginx reverse proxy, Pi-hole DNS |
| Monitoring | Prometheus, blackbox, node and Pi-hole exporters, cAdvisor, Loki, Promtail, Grafana |

Jellyfin's Theme Songs plugin downloads nothing on purpose: its URL template is left empty,
because the stack allows no outside host for theme songs. A `theme.mp3` placed in a show's
folder still plays.

## Architecture at a glance

- **Three networks.** `jelly_internal` (the apps) and `monitoring` are `internal: true`;
  `proxy_lan` is the only bridge with a route out.
- **Deny-by-default egress.** Containers reach the internet only through Squid's
  allowlist (`squid/squid.conf`), with three direct exceptions:
  - qBittorrent to trackers and peers (any public address, any port; other devices on the home
    network are blocked, services on the host itself are not);
  - cloudflared to the Cloudflare edge on 7844;
  - Pi-hole's upstream DNS on 53.
- **The firewall backs it up.** `update-firewall.sh` enforces it in the IPv4 `DOCKER-USER`
  chain. A rebuild never opens the chain: the catch-all DROPs go in before the
  previous rules come out, and a run that fails or is stopped restores them. After a boot the
  chain is open until the first run completes; the boot unit retries a failed run every two
  minutes.
- **Public access only through the tunnel.** Jellyfin and Seerr are published through
  Cloudflare. The LAN-facing ports bind every host interface and are not filtered by
  `update-firewall.sh`, so this relies on the router not forwarding them.
- **LAN access through nginx** for the `<service>.<LAN domain>` hosts. Only Jellyfin and Seerr use
  TLS; the other UIs are plain HTTP, where any other name or the bare address gets no answer.
  youtube-manager has no authentication, so the LAN must be a trusted network. Tdarr asks for a
  login (see Secrets).
- **Observability.** Prometheus scrapes the exporters and blackbox probes. Promtail ships
  every container and host-script log to Loki, normalising the level for the host scripts
  and most containers; the rest fall back to Loki's own level detection. Grafana
  provisions the dashboards and alert rules, which notify Discord.
- **Quiet during maintenance.** The availability, error-log, load and disk-I/O rules are muted
  during the nightly windows:
  - 02:55-04:30 for the image backup;
  - 04:55-07:00 for the updates.

  The backup, update, cron, disk-space, memory and certificate rules still page.

## Layout

| Folder | What it holds |
|---|---|
| `ci/` | the CI stages: `lint` (check-local.sh twice), `test` (every config with its own tool), `system` (preflight and watchdog on real Docker) |
| `cloudflared/` | the tunnel config's example |
| `docs/` | the bootstrap, releases and the updater, the writing rules |
| `examples/` | sanitised seed configs for Jackett and Tdarr |
| `grafana/` | provisioning: data sources, dashboards, alert rules |
| `host/` | the host scripts, cron jobs and systemd units |
| `loki/`, `promtail/` | log storage and collection |
| `nginx/` | the reverse proxy |
| `prometheus/` | scrape and probe config, with the probe targets' examples |
| `scripts/` | `check-local.sh`, the consistency checks, the dashboard fetch, and the test harnesses in `ci/` |
| `squid/` | the egress proxy and the examples of its host-only lists |
| `.github/`, `.githooks/` | the [standard's](https://github.com/Ochsyp/repo-standard) workflows, checks and hooks, and this repository's config |

## Host layout

The repository root is deployed to `/srv/jelly-stack`, which is also `${DOCKERCONFDIR}`.
Each container's configuration is bind-mounted from a subfolder here. Jellyfin's is the
exception: it lives in the loop-mounted image `jellyfin/jellyfin-config.img` at
`/mnt/jellyfin-config`. The runtime state the apps write into those folders (databases,
API keys, certificates, logs) is excluded by `.gitignore` and never leaves the host.

| Path | Purpose |
|---|---|
| `docker-compose.yml` | All services, networks and shared defaults |
| `.env.example` | Every variable Compose and the scripts read; copy it to `.env` |
| `squid/`, `nginx/`, `cloudflared/` | Egress allowlist, reverse proxy, a sample of the tunnel's local configuration |
| `prometheus/`, `loki/`, `promtail/`, `grafana/provisioning/` | Monitoring, provisioned dashboards and alert rules |
| `examples/` | Sanitised seed configs for apps that rewrite their own files (Jackett, Tdarr) |
| `host/` | Host automation: the update scripts, the release updater, the watchdogs, the cron jobs, the boot firewall unit, and a reference copy of `/etc/fstab` |
| `docs/` | How releases are made and reach the host (`docs/releases.md`), and the one-time bootstrap with its helpers (`docs/bootstrap.md`, `docs/bootstrap-helpers.sh`) |

## Host automation

The files in `host/` belong to the host, not to a container: no service mounts them as
configuration.

- `host/cron.d/jelly-stack` holds the cron jobs, which run the scripts from
  `/srv/jelly-stack/host/`; it is installed as `/etc/cron.d/jelly-stack`. A host that still runs
  the jobs from root's crontab uses the same lines without the `root` field.
- `host/update-firewall.service`, `host/update-release-recover.service` and
  `host/docker-waits-for-mounts.service` are installed as systemd units.
- `host/fstab.example` is a reference copy: compare it with `/etc/fstab` before changing either.
- `scripts/check-consistency.sh` checks the cron file's form, that every script cron or the unit
  runs is tracked with its executable bit, and that every host log has a Promtail target.

All cron jobs that touch Docker share `/var/lock/jelly-stack-docker.lock`. The 05:07 and 06:00
jobs wait up to 30 minutes for it and log an `[ERROR]` when they give up. Every rewrite of the
firewall, including the boot unit's, also serialises on `/run/jelly-stack-firewall.lock`.

| When | Job |
|---|---|
| 03:00 | image-backup: live, bootable image of the system disk (root and boot, without `downloads.img`) to `/mnt/media/.image-backup/pi.img` on the USB disk, plus a weekly copy beside it (the newest three kept) |
| 04:57 | `update-release.sh` from `/usr/local/lib/jelly-stack/`: checks the newest sealed release, tests it against the host, installs a patch or minor one, and rolls back on failure (see `docs/releases.md`) |
| 05:07 | `update-containers.sh`: pull images, recreate containers, remove old images, refresh the firewall |
| 06:00 | `update-host.sh`: apt upgrade |
| Every 3 minutes | `squid-watchdog.sh` |
| Every 5 minutes | `pihole-exporter-watchdog.sh` and the cron heartbeat |
| Every 5 minutes, at :01, :06 and so on | `mount-watchdog.sh`: restarts a container that sees the empty folder under a data mount instead of the disk, with an `[ERROR]` that pages |
| Every 5 minutes, at :02, :07 and so on | `alert-path-watchdog.sh`: posts to Discord itself when Grafana, Prometheus or Loki stop answering, or Grafana's sends fail (see Alerts) |
| Boot and Docker start | `docker-waits-for-mounts.service` holds Docker back until the media disk and the two loop images have mounted, or have failed to |
| Boot and Docker restart | `update-firewall.service` rebuilds the `DOCKER-USER` rules |
| Boot | `update-release-recover.service` finishes or undoes an install a power cut stopped |

image-backup is not part of this repository: cron runs it from its own checkout (see Related
repositories). It writes the image and its weekly copies into `/mnt/media/.image-backup`, which
root owns with mode `0700`. It refuses to run unless:

- root owns that folder, `/mnt/media`, `/mnt` and `/`;
- no one else can write to them (a folder above the image's may be writable when sticky).

No script or container may change the owner or mode of `/mnt/media`.

The image holds `.env` and every host key, and Jellyfin runs as root, which reads past the
folder's mode. So every service that mounts the whole media disk lays an empty read-only tmpfs
over the folder:

- Jellyfin, Tdarr and its node at `/media`;
- Radarr, Sonarr and Bazarr at `/data/media`.

Two checks hold this:

- CI fails when a service mounts the disk, `/mnt` or `/` without it
  (`scripts/ci/check-image-mask.py`, on the model `docker compose config` builds). Only cAdvisor
  and node-exporter may mount `/` without it.
- `scripts/check-consistency.sh` fails when the cron job in `host/cron.d/jelly-stack` writes the
  image anywhere else.

cAdvisor, which runs privileged with the host's `/` mounted, and Promtail, which holds the Docker
socket, can still reach the image as root, as they can every host file. node-exporter mounts `/`
too, but runs as `nobody`, which the folder's mode keeps out.

## Alerts

Grafana sends every alert to one Discord channel, through the webhook in `.env`.

- A critical alert starts with `@here` while it fires, so the phone rings even when the channel
  notifies only for mentions. Its resolve message, warnings and the daily check carry no mention.
- The daily check, "Alerts work: daily check", posts one line every day at 07:00 UTC (08:00 CET,
  09:00 CEST). It shows that Prometheus, the rule evaluation and the send to Discord all work. No
  mute holds it, and it sends no resolve message.
- The home dashboard shows "Alert sends failed, 24 h" and "Last daily check sent".
- The host checks the alert path itself every 5 minutes (`host/alert-path-watchdog.sh`) and
  posts straight to the webhook, past Grafana and Squid:
  - with `@here`, when Grafana, Prometheus or Loki has not answered for 20 minutes; Docker not
    answering counts as all three. It posts again every 6 hours while that lasts, then one
    all-clear without a mention;
  - with `@here`, when Grafana's failed sends have risen since its last check.
- Once a day while `.env` is not `root:root` with mode `600` or `400`, that check logs an
  `[ERROR]`, which pages. It never changes the mode.

To test the path by hand: in Grafana, open Alerting, Contact points, `discord`, and press Test.
Choose a custom alert with the label `severity` = `critical`: only that one carries `@here`. The
phone must ring. A test send that fails shows its error there; the failed-sends panel does not
count it.

To test the host's own path, run `sudo /srv/jelly-stack/host/alert-path-watchdog.sh --test-post`.
One line that starts with "TEST" and says "No alarm" comes to the channel, and the terminal says
`Test post sent to Discord.` That proves the host reaches Discord past Grafana and Squid. The line
carries no `@here`, so it does not show that a real alarm rings the phone; Grafana's test send
above shows that. A failed test says why on the terminal and pages nobody.

If no daily check came by 10:00:

1. "Last daily check sent" names a time this morning: the rule fired, so the send failed. A test
   send shows why; a webhook that was deleted or rotated answers 401 or 404.
2. It names no time this morning: the rule did not fire. Check that Grafana, Prometheus and Loki
   run, and the rule's state under Alerting, Alert rules.
3. Grafana does not answer: no alert can reach Discord until it runs again. The host's check
   posts that after 20 minutes; its log is `/var/log/alert-path-watchdog.log`.

## Secrets

Kept out of git and created on the host:

- `.env`: tunnel token, Jellyfin API key, Pi-hole password and Discord webhook (see
  `.env.example`); `root:root` with mode `0600`, which the alert path watchdog checks
- `cloudflared/CREDENTIALS.json`: tunnel credentials
- `nginx/certs/` and `jellyfin/jellyfin-cert/`: TLS certificates and keys
- Each app's own configuration and database (Jackett, Tdarr, Seerr, qBittorrent, the
  *arr apps, Pi-hole, Grafana)
- The stack's domain names, so the repository names none:
  - `GRAFANA_HOST` in `.env`;
  - `prometheus/targets/blackbox-internal-lan.yml` and `blackbox-external.yml` (the probe
    targets);
  - `squid/blackbox_targets.txt` (the hostnames the external probes may reach);
  - `cloudflared/config.yml` (the tunnel and its public hostnames).

  Copy each
  `.example` and fill in the real names before `docker compose up`: Compose refuses to
  start Grafana, Prometheus, Squid and cloudflared while one is missing. nginx matches
  each vhost as `<service>.*`, so it needs no domain.
- The subtitle and indexer sites Squid lets the apps reach: `squid/subtitle_domains.txt` and
  `squid/torrent_domains.txt`. The repository names none of them beyond the neutral samples
  `indexers.prowlarr.com` and `.opensubtitles.com`. Copy each `.example`, which explains where
  each host comes from, and list the real hosts; Squid does not start while one is missing.
- `/mnt/media/.image-backup/`: image-backup's image of the system disk and its weekly copies,
  which hold all of the above. Only root can open the folder, and the containers that mount the
  media disk see an empty read-only mount in its place. cAdvisor, which is privileged, and
  Promtail, which holds the Docker socket, can still reach the image as root.

### Tdarr's login

Tdarr asks for a login, and its node connects with a key. Both settings live in
`tdarr/configs/`, not in `docker-compose.yml`. On a new host, copy the two files of
`examples/tdarr/` there before Tdarr's first start. The user behind `PUID` owns them, with mode
`0600`. Fill in the empty values:

- `seededAdminPassword` in `Tdarr_Server_Config.json`: the password for the user `admin`. Tdarr
  creates that account at its start and clears the entry. If Tdarr has any account already, it
  ignores the entry: delete it by hand and sign in with the old password. While the entry is empty,
  the key below is the new admin's password too; with neither, the first visitor creates the account.
- `seededApiKey` in the same file and `apiKey` in `Tdarr_Node_Config.json`: one key for both,
  which `echo "tapi_$(openssl rand -hex 24)"` makes.

On a host where Tdarr already runs without a login:

1. Stop `tdarr` and `tdarr-node`.
2. Set `auth` to `true` and the same values in its two files, then start both containers. If
   `authSecretKey` is a row of `X`, delete that line: it signs the logins, and Tdarr makes its own.
3. A restart can change their addresses, so run `sudo /srv/jelly-stack/host/update-firewall.sh`
   and `sudo docker restart squid`.

To check it, ask without a login. This prints `401`, and the page shows the node after you sign in:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://tdarr.<LAN domain>/api/v2/get-nodes
```

## Related repositories

| Repository | Role here |
|---|---|
| [youtube-manager](https://github.com/Ochsyp/youtube-manager) | Run by this Compose file from its published image, pinned by version and digest. Its database is in `/srv/jelly-stack/youtube-manager/data` |
| [image-backup](https://github.com/Ochsyp/image-backup) | Checked out at a verified release tag in `/opt/image-backup`. Cron runs it through the link `/usr/local/sbin/image-backup`. Grafana monitors its nightly run |

The link `/srv/jelly-stack/image-backup` shows image-backup's checkout in the stack folder.

## Documentation roadmap

Planned under `docs/`, with diagrams:

- Architecture and network topology
- Egress model: the Squid allowlist and the `DOCKER-USER` firewall
- Monitoring and alerting
- Deployment and host setup
- Operations runbook and disaster recovery

## Third-party content

The repository carries no third-party files. Grafana's five community dashboards stay with
their authors:

- Node Exporter Full;
- cAdvisor;
- Blackbox Exporter;
- Pi-hole Exporter;
- dotdc's Prometheus dashboard.

`scripts/fetch-community-dashboards.sh` downloads them on the host into
`grafana/provisioning/dashboards/community/`, each pinned to a version and checked against a
SHA-256 sum. It points the data source input of the cAdvisor, Blackbox and
Pi-hole dashboards at the provisioned Prometheus; the other two pick it through their own data
source variable. They remain under their authors' terms.

## Contributing

Changes reach `main` only through reviewed pull requests, one per change. See
[CONTRIBUTING.md](https://github.com/Ochsyp/jelly-stack/blob/main/CONTRIBUTING.md); [CHANGELOG.md](CHANGELOG.md) lists every change.

## License

MIT License, see [LICENSE](LICENSE). It covers everything in the repository; the community
dashboards the fetch script downloads keep their authors' terms.
