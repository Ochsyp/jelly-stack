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
| 01:20, 07:20 and every 3 hours until 22:20 | `media-search.py`: wakes paused torrent sources, removes empty and stalled downloads, searches for missing items and better versions; until you switch it on, it only writes ([below](#the-media-search)) |
| 01:50, 07:50 and every 3 hours until 22:50 | `picture-check.py`: finds films with missing scenes, without sound, with wrong colours or with far too little data, and fetches better ones; until you switch it on, it only writes ([below](#the-picture-check)) |
| Every hour, at :00 | `media-check.py`: only reads, and notes what needs a hand, the numbers of Grafana's home page and, at 08:00, the daily line ([below](#the-media-check)) |
| Every 5 minutes, at :03, :08 and so on | `download-guard.py`: pauses the downloads while a disk is nearly full; until you switch it on, it only writes ([below](#the-download-guard)) |
| 23:00 until 02:30 at the latest | `subtitle-check.py`: finds subtitle files that do not fit the film and lists them ([below](#the-subtitle-check)) |
| Boot and Docker start | `docker-waits-for-mounts.service` holds Docker back until the media disk and the two loop images have mounted, or have failed to |
| Boot and Docker restart | `update-firewall.service` writes the `DOCKER-USER` rules |
| Boot | `update-release-recover.service` finishes or undoes an install a power cut stopped |

**One lock.** The cron jobs that change something in Docker share
`/var/lock/jelly-stack-docker.lock`. The alert path watchdog, the two media jobs, the picture check,
the download guard and the subtitle check change nothing in Docker and do without. The 05:07 and 06:00 jobs wait up to
30 minutes for the lock and log an `[ERROR]` when they give up. Every run of the firewall script,
including the boot unit's, also serialises on `/run/jelly-stack-firewall.lock`.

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

## The media search

Sonarr and Radarr take new releases by themselves. They do not look again for what they once missed,
and a source they paused after failures can stay paused for days. `host/media-search.py` does five
things about that, in this order:

1. **Paused sources:** it tests each one, first in Prowlarr, then in Sonarr or Radarr where the app
   paused it too. A good test ends the pause at once. A source whose pause ran out is tested as well,
   before any search, because its next failure would start the next long pause.
2. **Downloads of 0 bytes:** they held only programs, which qBittorrent leaves out. Three hours after
   it first saw one, it removes it, blocks that release and lets the app search again.
3. **Missing episodes and films:** once a week, from Sunday on, it searches for each season, episode
   and film that is missing. It does so once more when a paused source works again, at most once a day.
4. **Better versions:** it searches for what is below the target quality of its profile, each once in
   30 days. Where every file of a season is below, one search covers the season; elsewhere each
   episode has its own. This part has a switch of its own.
5. **Downloads that stand still:** it removes what has received nothing for 14 days
   ([below](#downloads-that-stand-still)). This part has a switch of its own too.

The first round starts with the first run after you switch it on.

**Its limits:**

- 20 searches a day for everything together, and 3 in one run for missing items and better versions;
- better versions come last, and leave 5 of the 20 searches for the rest of the day;
- 8 tests a day of one source in one app;
- no search while 20 downloads wait in that app, no source works, the downloads are paused, or less
  than 100 GB would stay free on the download disk;
- more than 5 downloads of 0 bytes at once: it touches none and logs an `[ERROR]`, because something
  else is wrong then.

**After the install it changes nothing.** It writes into `/var/log/media-search.log` what it would
do. The log holds numbers and the names of sources, no titles.

**A better version replaces the file.** Sonarr and Radarr move the old one into their recycle bin, if
one is set, and Tdarr converts the new one like any other. So switch this part on only when Tdarr
keeps up with new files.

| Command | What it does |
|---|---|
| `sudo /srv/jelly-stack/host/media-search.py --look` | Shows what a run would do now, and changes nothing |
| `sudo /srv/jelly-stack/host/media-search.py --on` | From the next run on it works |
| `sudo /srv/jelly-stack/host/media-search.py --off` | It only writes down again. Downloads that run go on |
| `sudo /srv/jelly-stack/host/media-search.py --better-on` | From the next run on it also searches for better versions |
| `sudo /srv/jelly-stack/host/media-search.py --better-off` | It no longer does. Downloads that run go on |
| `sudo /srv/jelly-stack/host/media-search.py --stalled-on` | From the next run on it also removes downloads that stand still |
| `sudo /srv/jelly-stack/host/media-search.py --stalled-off` | It no longer does. It goes on counting their days |

### Downloads that stand still

A torrent without anyone who has the rest of it never ends. The media search deletes such a download with
the data that is there, and Sonarr or Radarr blocks the release. The library does not change.

**How the 14 days are counted:** qBittorrent itself says how much a download has received. The time
between two runs counts when it was neither stopped nor in the queue at both of them. The days begin
with the first run that sees it, also before you switch this on. Time does not count while:

- no torrent source works, or the download guard has paused the downloads;
- qBittorrent has no connection, or has received nothing for 3 days for any download. Then the
  connection is the fault, not the download.

**What stays:**

- a download that you stopped, one with the tag `keep`, and one you started by hand in qBittorrent;
- one the [picture check](#the-picture-check) started. It ends its own after 7 days;
- one the app has no record of, because it could not block the release.

At most 3 go in a day, the longest first. No search starts at that moment. What is missing now comes up
in the next runs of the media search, within its limits.

**What goes for good:** the data that was there, also the finished episodes of a season that never
ended as a whole.

**Where you see it:** each one is a line in the log, and the daily line at 08:00 says how many went.
`--look` lists what has received nothing for a day or more, by app, date and share. The title is in
Sonarr or Radarr under Activity, Blocklist.

**To take one back,** delete its line in the Blocklist and choose it again in the app's own search. It
starts from nothing.

## The media check

Sonarr, Radarr, Prowlarr and Tdarr show their problems on their own pages, where nobody looks every
day. `host/media-check.py` reads them once an hour and changes nothing. What ends by itself is not
reported, so each problem has its own time:

| What needs a hand | After |
|---|---|
| An app has no torrent source that works | 2 hours |
| A download cannot be imported | 2 hours |
| The download disk has less than 100 GB free, so the media search stands still | 1 hour |
| The media disk or its marker file is missing, so no YouTube video is filed | at once |
| Tdarr could not convert a file | at once |
| Files wait in Tdarr, and no conversion has ended | 24 hours, once you switch it on |

Grafana makes one alert of these ([alerts.md](alerts.md)). At 08:00 the check also writes one line
about the last day, which comes to Discord. Its log, `/var/log/media-check.log`, holds numbers and
the names of sources, no titles.

| Command | What it does |
|---|---|
| `sudo /srv/jelly-stack/host/media-check.py --look` | Shows what it sees now, with the daily line, and changes nothing |
| `sudo /srv/jelly-stack/host/media-check.py --tdarr-on` | From now on it also reports a Tdarr that stands still |
| `sudo /srv/jelly-stack/host/media-check.py --tdarr-off` | No longer, such as while files wait on purpose |

## The picture check

`host/picture-check.py` looks for episodes and films with one of these faults, and fetches a better
file. The worst come first:

| Fault | How it is found |
|---|---|
| Broken | No sound at all, scenes missing for 10 seconds or more, or Tdarr's last job for it ended with `BROKEN:` |
| Grey | It has the marks of HDR, but only 8 bit |
| Green | Black lies below what a normal picture has. It is listed, and replaced only when you say so |
| Your own word | It stands in `Review/looks-bad.txt` on the media disk, one a line: `Title S01E02` or `Title (2001)` |
| Too little data | 1080p below 0.03 bits per pixel, which is about 1.5 Mbit/s |

It leaves out extras and videos, because no app can search for them.

**What counts as missing:** places where neither the picture nor any sound track has anything, all
together. A picture that stands still while the sound goes on is no fault. A different length alone is
none either. In an MP4 the index tells, so the job does not read the film. In other files Tdarr finds
it when it works on them.

In a file you named, silence counts as missing sound too. Any release will then do for it.

**What it does with a hit:**

1. **It asks Sonarr or Radarr for the releases.** Where several episodes of a season are poor, one
   search covers them all.
2. **It takes one only when it is clearly better.** The app itself must allow it. It needs at least
   half as much data again as the file has, and more than the limit above. For a broken file any
   release the app allows will do.
3. **It holds the download back.** The apps move the old file away before they take the new one. So the
   job takes the app's category off the download in qBittorrent, and the app does not see it.
4. **It reads the finished film.** Without sound, or with 10 seconds missing, the download is deleted
   and its release blocked. The old file stays where it is, and the job takes another release.
5. **The app replaces the file.** A good download gets its category back, and the app imports it. The
   old file goes into the app's recycle bin. Without a recycle bin the job does not start.
6. **It compares the size.** With less data than promised, it blocks that release too.

After three tries the file is only listed. When a search finds nothing better, that is a try too, and
the next one comes 30 days later.

**A download that is held back** shows the tag `picture-check` in qBittorrent, and no category. Please
leave it: only the next run after its end reads it, so that can take some hours. The job logs in to
qBittorrent with the login that Sonarr and Radarr have in their own settings.

**What an app fetches by itself is not held back.** The job looks at it once it is in the library.

A file that Tdarr's present flow made is judged by its download, because a quiet film may need little
data.

**Still bad?** Write the line into `looks-bad.txt` once more, below the first one. The job then blocks
the release it had taken and starts again with three new tries. This also works for a file it had
replaced for another reason, for one it gave up, and for one that `--back` put back.

**Its limits:**

- it shares the 20 searches a day of [the media search](#the-media-search), comes after what is
  missing, starts 3 in one run, and leaves 5 of the 20;
- it holds back when the media search does: with 20 downloads waiting, no source that works, or a
  download disk that is nearly full;
- a file must have been seen unchanged for 20 hours, and Tdarr must not be working on it.

**What it writes:** the list `Review/pictures.txt` on the media disk names the green pictures, the
files on their way, the replaced ones and those it gave up. The log, `/var/log/picture-check.log`,
holds numbers only. Once it is on, the daily line says how many poor pictures are left.

| Command | What it does |
|---|---|
| `sudo /srv/jelly-stack/host/picture-check.py --look` | Shows what a run would do now, and changes nothing |
| `sudo /srv/jelly-stack/host/picture-check.py --status` | Shows how many of each fault there are, and the list |
| `sudo /srv/jelly-stack/host/picture-check.py --trial 5` | It works for five episodes in all, and for nothing else |
| `sudo /srv/jelly-stack/host/picture-check.py --on` | From the next run on it works for everything |
| `sudo /srv/jelly-stack/host/picture-check.py --off` | It only writes down again. Downloads that run go on, and are still read |
| `sudo /srv/jelly-stack/host/picture-check.py --back` | Switches it off, stops its downloads, and puts the old files back that are still in a recycle bin |

**After `--back`** the files that came back are left alone, also when you switch it on again. To have
one replaced after all, write it into `looks-bad.txt`, or once more if it stands there.

## The download guard

A full system disk stops every app, because their databases lie there. The downloads can fill it.
`host/download-guard.py` pauses them in time.

**Why it looks at two disks.** The download disk is an image file on the system disk. The file grows
when a part of it is written for the first time. It shrinks only when `fstrim` gives deleted parts
back, which the host does once a week. So the system disk can be full while the image still has room,
and the other way round.

```mermaid
flowchart TD
  A[Every 5 minutes] --> B([Below 60 GB on the system disk or in the image?])
  B -->|no| Z[Nothing happens]
  B -->|yes| T[System disk low: the image gives deleted parts back]
  T --> S([Still below 60 GB?])
  S -->|no| Z
  S -->|yes| P[Downloads are paused, one message]
  P --> G([100 GB free on the disk that was full?])
  G -->|no| P
  G -->|yes| R[The same downloads go on, one message]
```

1. Below 60 GB on one of the two, it stops every download that still loads, and gives it the tag
   `low-disk`.
2. If the system disk is the low one, it first runs `fstrim` on the image. Often that is enough.
3. Once the disk that was too full has 100 GB again, it starts the downloads with that tag. The other
   one needs 60 GB. If both were too full, both need 100 GB.

**Why these limits:**

- **60 GB:** Grafana warns of a full disk at 10 %, which is 47 GB of the system disk and 37 GB of the
  image. In a month the system disk lost at most 9 GB in an hour. So the pause comes more than an hour
  before that warning.
- **100 GB:** the media search starts nothing below it either. The gap keeps the downloads from
  stopping and starting in turn.

**What it leaves alone:**

- a download that you stopped, also after a restart of the host or of qBittorrent;
- one that is finished or is being read again: once it is in the library, it makes room;
- everything, when it cannot read one of the disks. The log says so.

While the downloads are paused, the media search and the picture check start nothing new. The days a
download may take start again after the pause. If you start one by hand meanwhile, it runs until less
than 60 GB are free again.

**After the install it changes nothing.** It writes into `/var/log/download-guard.log` what it would
do. The log holds numbers, no titles.

| Command | What it does |
|---|---|
| `sudo /srv/jelly-stack/host/download-guard.py --look` | Shows the free space and the paused downloads, and changes nothing |
| `sudo /srv/jelly-stack/host/download-guard.py --on` | From the next run on it works |
| `sudo /srv/jelly-stack/host/download-guard.py --off` | It starts what it had paused, and only writes down again |

**Before you go back to a release without this job,** run `--off`. The pause itself is in qBittorrent,
so nothing would start those downloads again.

## The subtitle check

A subtitle file made for another version of an episode comes too early or too late. Bazarr moves a new
file by one amount, but it does not see that a file still does not fit. `host/subtitle-check.py` does:

1. **It compares** the English with the German file of each episode and film. Two files that fit each
   other are taken as right.
2. **Where they do not fit, it finds the wrong one.** A file Bazarr took out of the film itself is
   right. Otherwise three pieces of sound of 4 minutes decide.
3. **Where there is only one of the two languages,** it compares that file with the sound.

**It changes no subtitle.** The files that do not fit, and how many seconds they are off, are in the
list `Review/subtitles-that-do-not-fit.txt` on the media disk. The log,
`/var/log/subtitle-check.log`, holds numbers only.

**It keeps out of the way:** it works from 23:00 to 02:30, on one file at a time, with the lowest
priority. It leaves out files that changed in the last day, and it stands still while a release is
being installed. The first round takes some nights; after that it looks only at what is new or changed.

**What it cannot tell:**

- Two files that are off by the same amount fit each other, so it takes both as right.
- A file that is off by more than a minute is found only if the other language fits the sound. It is
  then listed without the number of seconds.
- Music and effects can cover the speech. Then the file counts as unclear and is not listed.

`sudo /srv/jelly-stack/host/subtitle-check.py --look` shows how far it is, and changes nothing.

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
