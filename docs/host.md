# The host

This page says where things lie on the host, which jobs run when, and how the backup image is kept
from the containers.

## Where things lie

The repository root is deployed to `/srv/jelly-stack`, which is also `${DOCKERCONFDIR}`. Each
container's configuration is bind-mounted from a subfolder there. Jellyfin's is the exception: it
lives in the loop-mounted image `jellyfin/jellyfin-config.img` at `/mnt/jellyfin-config`.

The runtime state the apps write into those folders (databases, API keys, certificates, logs) is
excluded by `.gitignore` and never leaves the host.

## What runs when

| When | Job |
|---|---|
| 03:00 | image-backup: live, bootable image of the system disk (root and boot, without `downloads.img`) to `/mnt/media/.image-backup/pi.img` on the USB disk, plus a weekly copy beside it (the newest three kept) |
| 04:57 | `update-release.sh` from `/usr/local/lib/jelly-stack/`: checks the newest sealed release, tests it against the host, installs a patch or minor one, and rolls back on failure ([releases.md](releases.md)) |
| 05:07 | `update-containers.sh`: pull images, recreate containers, remove old images, rewrite the firewall's rules, rotate Squid's logs, restart Squid |
| 06:00 | `update-host.sh`: apt upgrade |
| Every 3 minutes | `squid-watchdog.sh` |
| Every 5 minutes | `pihole-exporter-watchdog.sh` and the cron heartbeat |
| Every 5 minutes, at :01, :06 and so on | `mount-watchdog.sh`: restarts a container that sees the empty folder under a data mount instead of the disk, with an `[ERROR]` that pages |
| Every 5 minutes, at :02, :07 and so on | `alert-path-watchdog.sh`: posts to Discord itself when Grafana, Prometheus or Loki stop answering, or Grafana's sends fail ([alerts.md](alerts.md)) |
| Boot and Docker start | `docker-waits-for-mounts.service` holds Docker back until the media disk and the two loop images have mounted, or have failed to |
| Boot and Docker restart | `update-firewall.service` writes the `DOCKER-USER` rules |
| Boot | `update-release-recover.service` finishes or undoes an install a power cut stopped |

**One lock.** The cron jobs that change something in Docker share
`/var/lock/jelly-stack-docker.lock`; the alert path watchdog only asks Docker and does without. The
05:07 and 06:00 jobs wait up to 30 minutes for it and log an `[ERROR]` when they give up. Every run
of the firewall script, including the boot unit's, also serialises on
`/run/jelly-stack-firewall.lock`.

## Cron, units and fstab

The files in `host/` belong to the host, not to a container: no service mounts them as
configuration.

| File | Where it goes |
|---|---|
| `host/cron.d/jelly-stack` | installed as `/etc/cron.d/jelly-stack`. It runs the scripts from `/srv/jelly-stack/host/` |
| `host/update-firewall.service`, `host/update-release-recover.service`, `host/docker-waits-for-mounts.service` | installed as systemd units |
| `host/fstab.example` | nowhere: a reference copy. Compare it with `/etc/fstab` before changing either; no check reads it |

On a new host, in this order:

1. **Units:** copy each to `/etc/systemd/system`, owned by root with mode `0644`. Then run
   `sudo systemctl daemon-reload`, and `sudo systemctl enable` with the unit's name. That makes a
   unit run at the next boot; it does not start it.
2. **The firewall now:** once the stack's networks exist, start it by hand with
   `sudo systemctl start update-firewall.service`. Until its first run the firewall holds nothing
   back.
3. **Cron:** copy the file to the name in the table, owned by root with mode `0644`.

**Without the release updater,** leave out `update-release-recover.service`. It runs the updater, so
it fails at every boot on a host without
[a recorded release](repair.md#recording-a-release-by-hand).

A host that still runs the jobs from root's crontab uses the same lines without the `root` field.

`scripts/check-consistency.sh` checks the cron file's form, that every script cron or a unit
runs is tracked with its executable bit, and that every host log has an Alloy target.

## The backup image

image-backup is not part of this repository: cron runs it from its own checkout
([Related repositories](../README.md#related-repositories)). It writes the image and its weekly
copies into `/mnt/media/.image-backup`, which root owns with mode `0700`. It refuses to run unless:

- root owns that folder, `/mnt/media`, `/mnt` and `/`;
- no one else can write to them (a folder above the image's may be writable when sticky).

No script or container may change the owner or mode of `/mnt/media`.

### Who can reach the image

The image holds `.env` and every host key, and root in a container reads past the folder's
mode. So every service that mounts the whole media disk lays an empty read-only tmpfs over the
folder:

- Jellyfin, Tdarr and its node at `/media`;
- Radarr, Sonarr and Bazarr at `/data/media`.

Two checks hold this:

- CI fails when a service mounts the disk, `/mnt` or `/` without it
  (`scripts/ci/check-image-mask.py`, on the model `docker compose config` builds). Only cAdvisor
  and node-exporter may mount `/` without it.
- `scripts/check-consistency.sh` fails when the cron job in `host/cron.d/jelly-stack` writes the
  image anywhere else.

cAdvisor, which runs privileged with the host's `/` mounted, and Alloy, which holds the Docker
socket, can still reach the image as root, as they can every host file. node-exporter mounts `/`
too, but runs as `nobody`, which the folder's mode keeps out.
