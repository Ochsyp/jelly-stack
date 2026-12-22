# jelly-stack

My self-hosted media, download and monitoring stack on a Raspberry Pi: 26 Docker Compose services.
A deny-all proxy with an allowlist guards the way out, and a Cloudflare tunnel is the only way in
from the internet. This repository holds the configuration that runs, with the host's firewall,
updates and alerts, for its owner and for anyone who wants to see how the pieces fit together.

The host joined through the one-time [bootstrap](docs/bootstrap.md). It installs only releases the
owner sealed, that is, signed with an offline key ([how releases work](docs/releases.md)).

## Services

| Area | Services |
|---|---|
| Media | Jellyfin, Seerr |
| Downloads and indexers | qBittorrent, Jackett, Prowlarr, Radarr, Sonarr, Bazarr, FlareSolverr |
| YouTube | youtube-manager and youtube-worker (from [youtube-manager](https://github.com/Ochsyp/youtube-manager)'s image), plus the bgutil-provider PO-token sidecar |
| Transcoding | Tdarr server and node |
| Network and access | Cloudflare tunnel, Squid egress proxy, nginx reverse proxy, Pi-hole DNS |
| Monitoring | Prometheus, blackbox, node and Pi-hole exporters, cAdvisor, Loki, Promtail, Grafana |

- Most images track `:latest` and are pulled again every night. youtube-manager, its token
  provider, cAdvisor and Promtail are pinned ([Pinned images](docs/releases.md#pinned-images)).
- Jellyfin's Theme Songs plugin downloads nothing on purpose: its URL template is left empty,
  because the stack allows no outside host for theme songs. A `theme.mp3` placed in a show's
  folder still plays.

## How it fits together

- **Three networks.** The apps and the monitoring have no route out; one small network has.
- **Nothing leaves unless it is listed.** Containers go out through Squid's allowlist, and a
  firewall on the host backs that up. qBittorrent, the tunnel and Pi-hole's DNS go out directly.
- **From the internet, only Jellyfin and Seerr** are reachable, through the tunnel. The router must
  not forward the host's ports.
- **From the home network,** nginx serves every page as `<service>.<LAN domain>`, where the LAN
  domain is the home network's own name. youtube-manager asks for no login, so that network must be
  a trusted one.
- **Grafana watches it all** and posts alerts to Discord.

[docs/architecture.md](docs/architecture.md) has the diagram and the details.

## What you need

This is one host's configuration, not a product: expect to adapt it. It relies on:

- a Raspberry Pi with a Debian-based system, cron, systemd 244 or later, git, python3, and Docker
  with Compose 2.8.0 or later;
- `iptables`, without which the firewall is not set up, and `curl` for the watchdogs;
- a USB disk for the media library, mounted at `/mnt/media`, and two loop images, for downloads and
  for Jellyfin's configuration (`host/fstab.example`);
- a domain on Cloudflare with a tunnel, and a Discord webhook;
- a LAN domain that Pi-hole answers for, and a TLS certificate for Jellyfin's and Seerr's names;
- for updates by release: a signing key of your own that stays offline, git 2.35 or later and
  OpenSSH 8.8 or later.

## Get it

There is no installer, and no tested guide for an empty host. The files go in as follows:

1. Put a release's files into `/srv/jelly-stack`. The host scripts expect them there, and the
   services keep their configuration there and their media under `/mnt`.
2. Copy `.env.example` and the other `.example` files, and fill in the real values.
   [docs/setup.md](docs/setup.md) lists each file and what refuses to start without it, and
   [what else must exist](docs/setup.md#before-the-first-start) before the first start.
3. Set up Tdarr's login before its first start ([Tdarr's login](docs/setup.md#tdarrs-login)).
4. Run `scripts/fetch-community-dashboards.sh`, which downloads five Grafana dashboards.
5. Start the services for the first time: `sudo docker compose up -d`, in `/srv/jelly-stack`.
6. Right after that, install the systemd units and the cron file
   ([docs/host.md](docs/host.md#cron-units-and-fstab)). Start the firewall first, with
   `sudo systemctl start update-firewall.service`. It needs the running containers, and until its
   first run completes it holds nothing back.
7. In Pi-hole, point each `<service>.<LAN domain>` at the host, and let your devices use Pi-hole as
   their DNS server.

These steps leave two cron jobs and one unit without their program:

- The 03:00 job needs [image-backup](https://github.com/Ochsyp/image-backup).
- The 04:57 job and `update-release-recover.service` need the release updater, on a host that has
  been through the whole [bootstrap](docs/bootstrap.md). Leave that unit out until then: it would
  fail at every boot.

That runbook moves a host with the older layout: jobs in root's crontab and no `host/` folder. A
host set up by the steps above does not pass its step 0.4, and has no tested path onto sealed
releases yet.

## Use it

- **Open a page:** `http://<service>.<LAN domain>`, for example `grafana`, `sonarr` or `tdarr`.
  Pi-hole's name is `dns`, youtube-manager's is `ytdl`. Jellyfin and Seerr use `https://`.
- **Check that the containers run,** in `/srv/jelly-stack`. Each shows `Up`, and none `unhealthy`:

  ```bash
  sudo docker compose ps --all
  ```

- **See what is installed,** and what the last nightly check reported, on a host that went through
  the bootstrap:

  ```bash
  sudo /usr/local/lib/jelly-stack/update-release.sh --status
  ```

- **Check everything,** on such a host. This takes a minute or more. It checks that every existing
  container runs and is healthy, that the firewall is in place and that nginx accepts its config:

  ```bash
  sudo /usr/local/lib/jelly-stack/update-release.sh --health
  ```

- **Every day** at 07:00 UTC one line in the Discord channel says that the alerts work.
- **Every night** the host backs itself up at 03:00, installs a new sealed release at 04:57, updates
  the containers at 05:07 and the system's packages at 06:00
  ([docs/host.md](docs/host.md#what-runs-when)).

## What can go wrong

| You see | Do this |
|---|---|
| No daily line in Discord by 10:00 | [No daily check came](docs/alerts.md#no-daily-check-came) |
| Compose or Squid refuses to start and names a file or a variable | Fill in that file ([docs/setup.md](docs/setup.md#the-files-to-fill-in)) |
| A subtitle or indexer site is denied | Add it to that list in `squid/`, then restart Squid; the list's `.example` says how |
| Any other site is denied | Allow it in `squid/squid.conf` by a release. A tracked file changed on the host makes the host refuse every release |
| A page gives no answer at the bare address | Open it by its name: nginx answers no other name on plain HTTP |
| A release is published, and the host reports that it has no seal | Seal it, or stop it ([Stopping a release](docs/releases.md#stopping-a-release)) |
| The log says the stack needs manual repair | [Manual repair](docs/repair.md#manual-repair) |
| A new release misbehaves | Go back with `--rollback`; right after a major it refuses ([Stopping a release](docs/releases.md#stopping-a-release)) |

## Layout

| Folder | What it holds |
|---|---|
| `ci/` | the CI stages: `lint` (check-local.sh twice), `test` (every config with its own tool), `system` (preflight and watchdog on real Docker) |
| `cloudflared/` | the example of the tunnel's local config |
| `docs/` | the pages named below, the bootstrap's helpers and the writing rules |
| `docker-compose.yml`, `.env.example` | all services, networks and shared defaults; every variable Compose and the scripts read |
| `examples/` | sanitised seed configs for Jackett and Tdarr, which rewrite their own files |
| `grafana/` | provisioning: data sources, dashboards, alert rules |
| `host/` | the update scripts, the release updater, the watchdogs, cron jobs, systemd units and a reference copy of `/etc/fstab` |
| `loki/`, `promtail/` | log storage and collection |
| `nginx/` | the reverse proxy |
| `prometheus/` | scrape and probe config, with the probe targets' examples |
| `scripts/` | `check-local.sh`, the consistency checks, the dashboard fetch, and the test harnesses in `ci/` |
| `squid/` | the egress proxy and the examples of its host-only lists |
| `.github/`, `.githooks/` | the [standard's](https://github.com/Ochsyp/repo-standard) workflows, checks and hooks, and this repository's config |

## Related repositories

| Repository | Role here |
|---|---|
| [youtube-manager](https://github.com/Ochsyp/youtube-manager) | Run by this Compose file from its published image, pinned by version and digest. Its database is in `/srv/jelly-stack/youtube-manager/data` |
| [image-backup](https://github.com/Ochsyp/image-backup) | Checked out at a verified release tag in `/opt/image-backup`. Cron runs it through the link `/usr/local/sbin/image-backup`. Grafana monitors its nightly run |

The link `/srv/jelly-stack/image-backup` shows image-backup's checkout in the stack folder.

The files that `.github/standard/MANIFEST` lists come from the
[shared repository standard](https://github.com/Ochsyp/repo-standard).

## Where the details are

| Page | What it says |
|---|---|
| [docs/architecture.md](docs/architecture.md) | networks, the way out, the way in, monitoring |
| [docs/setup.md](docs/setup.md) | secrets, files only the host has, Tdarr's login |
| [docs/host.md](docs/host.md) | folders, nightly jobs, units, the backup image |
| [docs/alerts.md](docs/alerts.md) | what pages, quiet hours, tests |
| [docs/releases.md](docs/releases.md) | how a release reaches the host, how to stop one, commands |
| [docs/release-checks.md](docs/release-checks.md) | what the host checks, install and rollback in detail |
| [docs/repair.md](docs/repair.md) | repairs by hand, a new key, HTTPS |
| [docs/bootstrap.md](docs/bootstrap.md) | moving a host onto the release path, once |
| [CONTRIBUTING.md](https://github.com/Ochsyp/jelly-stack/blob/main/CONTRIBUTING.md) | how a change gets in, the checks, releasing |
| [SECURITY.md](SECURITY.md) | reporting a vulnerability, the trust model |
| [CHANGELOG.md](CHANGELOG.md) | every change |

## Licence

MIT License, see [LICENSE](LICENSE). It covers everything in the repository, which carries no
third-party files.

Grafana's five community dashboards stay with their authors, under their terms:

- Node Exporter Full;
- cAdvisor;
- Blackbox Exporter;
- Pi-hole Exporter;
- dotdc's Prometheus dashboard.

`scripts/fetch-community-dashboards.sh` downloads them on the host into
`grafana/provisioning/dashboards/community/`, each pinned to a version and checked against a
SHA-256 sum. It points the data source input of the cAdvisor, Blackbox and Pi-hole dashboards at the
provisioned Prometheus; the other two pick it through their own data source variable.
