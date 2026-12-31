# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The host installs only sealed
releases (see [docs/releases.md](docs/releases.md)). A change that needs a step on the host
names it under `### Migration`.

## [Unreleased]

## [4.6.0] - 2026-12-31

A minor: a host on 4.5.0 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.6.0`. **It needs one file
first,** the marker below. It keeps the disks from filling up and new films from being damaged.

**What works at once:**

- **The picture check,** if you use it, reads each new film before it replaces the old one. It also
  finds films with missing scenes.
- **Videos from YouTube** are filed only while the media disk is there.
- **Every app has a page** that says how it is set up, and why: [docs/apps.md](docs/apps.md).

**What you can switch on,** as described under Migration:

- **qBittorrent reads each finished download again** and fetches damaged pieces once more.
- **The download guard** pauses the downloads before a disk is full, and starts them again.
- **Dead downloads go** after 14 days in which they received nothing.
- **Subtitles that do not fit are repaired.** The old files are kept for two days.
- **The conversion flow for Tdarr** comes with the release. Your own flow goes on until you change
  over.

**What the install does:**

- **Away for a minute or two:** Pi-hole, so names do not resolve for a moment, Tdarr, Grafana,
  Alloy, cAdvisor and the worker for YouTube. A film that Tdarr is converting begins again.
  Jellyfin goes on playing.
- **One new cron job:** `host/download-guard.py`, every 5 minutes.
- **Pi-hole's upstream servers** are Cloudflare's from now on, and its query log goes back 30 days.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back
  4.5.0. Read "Before a rollback" below first.

### Migration

**Before the install,** make the marker file. The preflight refuses the release without it, and the
installed release keeps running:

```bash
mountpoint /mnt/media && sudo install -D -m 0644 /dev/null /mnt/media/Videos/.library-mounted
```

**If Pi-hole uses other upstream servers than Cloudflare's,** note them first: the install sets
`1.1.1.1` and `1.0.0.1`.

**In qBittorrent,** switch on "Recheck torrents on completion" under Options, Advanced. Nothing
breaks without it, but a piece that was damaged on the disk then goes into the library.

**The download guard** only watches after the install. Look at what it sees, then switch it on:

```bash
sudo /srv/jelly-stack/host/download-guard.py --look
sudo /srv/jelly-stack/host/download-guard.py --on
```

**Dead downloads** are counted from the install on, so nothing is due before 14 days are over. The
job removes none until you switch that on:

```bash
sudo /srv/jelly-stack/host/media-search.py --look
sudo /srv/jelly-stack/host/media-search.py --stalled-on
```

**Subtitles:** let it repair ten files by day, and look at the three films it names. Then switch it
on:

```bash
sudo /srv/jelly-stack/host/subtitle-check.py --trial 10
sudo /srv/jelly-stack/host/subtitle-check.py --on
```

**The new Tdarr flow** waits for you. A flow you use already has its own blocks and goes on. To
change over, whenever you like:

1. Set the variables of [docs/apps/tdarr.md](docs/apps/tdarr.md#setting-it-up-again) in each
   library. The flow's own defaults are English only.
2. If flows of yours are called `1 - Settings` or `2 - Convert`, rename them to tell them apart.
3. Import both files and choose the new `1 - Settings` in each library
   ([docs/apps/tdarr-flow.md](docs/apps/tdarr-flow.md#bring-it-into-tdarr)).

**Before a rollback,** do what applies:

- **The guard is on:** run `download-guard.py --off`. Otherwise the downloads it has paused stay
  paused.
- **The picture check is on:** run `picture-check.py --off`, and wait until its downloads are
  through. 4.5.0 would never give one that is held back to Sonarr or Radarr.
- **Subtitles were repaired:** run `subtitle-check.py --back` if you want the old files. 4.5.0
  neither puts them back nor deletes them.
- **Tdarr uses the new flow:** choose your earlier flow again in each library. The new one has no
  blocks then: each film fails before it begins, and the original stays.

### Added

- The conversion flow for Tdarr is part of this repository, in `tdarr-flow/`, with its tests and a
  guide ([docs/apps/tdarr-flow.md](docs/apps/tdarr-flow.md)). It works in any Tdarr.
- `youtube-worker` files a video only while a marker file is on the media disk. Without the disk,
  videos would otherwise land on the system disk. The hourly media check says when the marker is
  missing.
- Documents for the apps, from [docs/apps.md](docs/apps.md) on: how each one is set up, and why.
  That covers the way from a request to the finished film, Pi-hole, Grafana and Discord.
- `host/app-settings.py` compares those documents with the apps. It only reads, and shows no key, no
  account and no name of a source ([docs/apps.md](docs/apps.md#keeping-the-pages-true)).
- The picture check finds files with missing scenes: 10 seconds or more without picture and sound.
  It replaces them like files without sound ([docs/host.md](docs/host.md#the-picture-check)).
- The download guard, `host/download-guard.py`: it pauses the downloads below 60 GB free, and starts
  the same ones again at 100 GB. Discord gets one message for each. It is off after the
  install ([docs/host.md](docs/host.md#the-download-guard)).
- The media search can remove downloads that received nothing for 14 days, and block their release.
  At most 3 a day, and it has a switch of its own
  ([docs/host.md](docs/host.md#downloads-that-stand-still)).
- The subtitle check can repair files that do not fit, with the other language or with the sound. A
  copy replaces the file only if it fits the sound, and the old file is kept for two days
  ([docs/subtitle-check.md](docs/subtitle-check.md)).
- The daily line says how many subtitles were repaired, on days with one.

### Changed

- The picture check reads each film it downloads before Sonarr or Radarr may import it. Until then
  it holds the download back in qBittorrent. So a damaged one never replaces the old file.
- qBittorrent reads each finished download once more and fetches damaged pieces again. Sonarr and
  Radarr wait for that ([docs/apps/qbittorrent.md](docs/apps/qbittorrent.md#the-other-settings)).
- The media search and the picture check start nothing new while the downloads are paused.
- Tdarr takes the blocks of its flow from this repository, read-only. A release changes them, and a
  rollback brings the old ones back.
- The flow's setting `test_mode` is called `keep_original`, and `test_folder` is `result_folder`. If
  an old name is still set, the job stops before it begins and says so.
- Pi-hole's upstream servers and DNSSEC now stand in `docker-compose.yml`, so that a rebuilt host
  resolves names at once. Its page can no longer change them.
- Pi-hole keeps its query log for 30 days instead of 91. It deletes the older entries in its first
  night.
- Five plugins of Jellyfin that nothing used are no longer part of the setup. Its
  [page](docs/apps/jellyfin.md#the-plugins) lists the 15 that stay.

### Fixed

- The test of the media search no longer fails now and then on GitHub: a late answer of one case
  could change the next one.
- The test of Prowlarr's sources waits until Prowlarr gives its lists. Right after its start it can
  answer with an error, which failed the test on GitHub now and then.
- The firewall test also passes when it is started in the background.

## [4.5.0] - 2026-12-26

A minor: a host on 4.4.0 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.5.0`. Nothing is needed by hand.
It can fetch better files for what you have. **Both new jobs are off after the install,** and only
write down what they would do.

**What you can switch on:**

- **Better versions of what is below the target quality:** `media-search.py --better-on`.
- **Better files for poor pictures:** `picture-check.py --trial 5` works for five episodes first,
  and `--on` for everything. A new file comes only when it has clearly more data. The old one goes
  into the app's recycle bin.
- **Your own word counts:** write a film or an episode that looks bad into `Review/looks-bad.txt` on
  the media disk. `Review/pictures.txt` beside it says what became of it.

Both share the 20 searches a day of the media search, and come after what is missing.

**What the install does:**

- **Away for some seconds:** Alloy, which reads the logs. Nothing else restarts.
- **One new cron job:** `host/picture-check.py`, half an hour after each media search. By day it
  looks at three frames of each film, at most ten minutes in a run, to find green pictures. The
  first round over the whole library takes some days.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back
  4.4.0. Run `picture-check.py --back` before it, when files were replaced that you want back.

### Added

- The media search can also look for better versions of what is below the target quality, inside
  its 20 searches a day. It is off after the install: `media-search.py --look` shows what it would
  do, and `--better-on` switches it on ([docs/host.md](docs/host.md#the-media-search)).
- `host/picture-check.py` finds episodes and films without sound, with wrong colours or with far too
  little data, and fetches a better file. It is off after the install: `--look` shows what it would
  do, and `--trial 5` tries it with five episodes ([docs/host.md](docs/host.md#the-picture-check)).
- When a file from `looks-bad.txt` got a new one that is bad too, write its line once more. The
  picture check then blocks that release and searches for another one.

### Changed

- The media search tests a source whose pause has just run out before it searches there. A search
  that failed at such a source paused it again for up to 24 hours.

## [4.4.0] - 2026-12-26

A minor: a host on 4.3.0 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.4.0`. Nothing is needed by hand.
It tells you when a media app needs a hand, and it finds subtitles that do not fit.

**What is new to see:**

- **Grafana's home page** starts with what needs a hand. Below that stand the media numbers, the
  last backup and update, and the free space. The numbers come after the next full hour.
- **One line a day in Discord, at 08:00:** what is new, what is missing, the torrent sources, Tdarr
  and the free space.
- **One new alert, "Something needs a hand":** for example, a download that cannot be imported, or a
  film that Tdarr could not convert. It comes once, then once a day while it lasts.
- **A list of subtitles that do not fit the film,** `Review/subtitles-that-do-not-fit.txt` on the
  media disk. It comes after the first night and grows for some nights. No subtitle is changed.

**What the install does:**

- **Away for a minute or two:** Grafana, and Alloy, which reads the logs. No media app restarts, so
  a film goes on playing and Tdarr goes on converting.
- **Two new cron jobs:** `host/media-check.py` every hour, and `host/subtitle-check.py` from 23:00
  to 02:30. Both change nothing in the apps. With `--look` each shows at once what it knows.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back
  4.3.0. Grafana keeps the four new alert rules, and after three hours "Media check hasn't run
  recently" comes. A silence in Grafana quiets it. The list and the notes of both jobs stay.

### Added

- An hourly check of Sonarr, Radarr, Prowlarr and Tdarr. Grafana sends one alert for what needs a
  hand, such as a download that cannot be imported, and repeats it once a day.
- One line a day in Discord, at 08:00: what is new, what is missing, the torrent sources, Tdarr and
  the free space.
- An alert when the media check or the media search no longer runs.
- A nightly check finds subtitle files that do not fit the film and lists them in
  `Review/subtitles-that-do-not-fit.txt` on the media disk. It works from 23:00 to 02:30 and
  changes no subtitle. `sudo /srv/jelly-stack/host/subtitle-check.py --look` shows how far it is.

### Changed

- Grafana's home page starts with what needs a hand, the media numbers, the last backup and update,
  and the free space. Its old panels stay below, in closed rows.
- Fewer alerts about what passes by itself:
  - a container's errors page after 20 minutes instead of 5;
  - a busy CPU pages after 30 minutes instead of 10;
  - dropped log lines are muted in the nightly windows.

### Removed

- The alert "Indexer failing". It also came when one torrent source paused for a while.

### Fixed

- CI gets the images of its tests once, before the first test, from a public mirror first and with
  some tries. If one cannot be had, the stage ends there with one line instead of a long list.
- `scripts/fetch-community-dashboards.sh` tries a refused download again for about two minutes, on
  the host and in CI. Then one line names the dashboard and its site.

## [4.3.0] - 2026-12-26

A minor: a host on 4.2.1 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.3.0`. Nothing is needed by hand.
It brings two more kinds of torrent source, and a small job that searches again for what is missing.

- **Away for some seconds:** Prowlarr, and Alloy, which reads the logs. A search started in that
  moment fails; start it again.
- **Your sources stay as they are,** with their names, addresses and priorities. If your host has
  its own copies of the two files, Prowlarr reads the release's files instead. The copies stay for
  the way back.
- **The new job changes nothing until you switch it on.** Until then it only writes into
  `/var/log/media-search.log` what it would do. `sudo /srv/jelly-stack/host/media-search.py` takes
  one of three words:
  - `--look` shows what a run would do now, and changes nothing;
  - `--on` lets it work from its next run on;
  - `--off` lets it only write down again; downloads that run go on.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back
  4.2.1. Prowlarr then reads the host's own copies again; a host without them loses the two kinds
  of source until it goes forward again. The job is gone, and what it downloaded stays.

### Added

- Prowlarr knows two more kinds of torrent source, which ask an open JSON interface and need no
  FlareSolverr. The files name no site; [docs/setup.md](docs/setup.md) says how to add one.
- `host/media-search.py`, from cron seven times a day, wakes paused torrent sources, removes
  downloads of 0 bytes and searches once a week for what is missing, with at most 20 searches a day
  ([docs/host.md](docs/host.md#the-media-search)).
- CI runs the real Prowlarr with these files against made-up sources, on a new host, on a host
  with its own copies of the files, and on the way back.

### Changed

- Definitions of your own in `prowlarr/Definitions/Custom` are hidden from now on: copy them into
  `indexer-definitions/`.

## [4.2.1] - 2026-12-25

A patch: a host on 4.2.0 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.2.1`. Nothing is needed by hand.
It takes youtube-manager from 1.5.0 to 1.6.0.

- **Away for a few minutes:** youtube-manager with its worker. A download it was working on goes on
  after the install.
- **The database stays as it is.** yt-dlp and the token provider keep their versions too.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back 4.2.0
  with youtube-manager 1.5.0. No data needs a step.

### Changed

- youtube-manager: the history has a search by title, channel, playlist or address, also for videos
  inside a playlist.
- youtube-manager: the button that downloads what was skipped or removed says so: "Download video",
  or "Download all videos" for a playlist or channel, which asks first. It was called "Refresh
  details".

### Fixed

- youtube-manager: an address that begins with "HTTPS://" in capitals is taken.

## [4.2.0] - 2026-12-25

A minor: a host on 4.1.1 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.2.0`. Nothing is needed by hand.
It takes youtube-manager from 1.3.0 to 1.5.0.

- **Away for a few minutes:** youtube-manager with its worker. A download it was working on goes on
  after the install.
- **Away for up to two minutes:** the apps' way to the internet, while Squid restarts.
- **The database gains three columns.** At its first start youtube-manager copies the database to
  `youtube-manager/data/backups/` in the stack's folder, as `youtube-pre-v5-from-v3-<UTC time>.db`,
  then adds them. The worker waits for that. If the copy cannot be written, the database stays as it
  was and the host goes back to 4.1.1 by itself.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back 4.1.1
  with youtube-manager 1.3.0. No data needs a step: 1.3.0 runs on the new database, and both of its
  services log one warning about the newer schema at each start. youtube-manager's side tested this
  with a stand-in for yt-dlp, not with the published images. A check asked for with "Check now" that
  has not run yet waits until you go forward again.

### Added

- youtube-manager: a subscription's "…" menu has "Check now", and a subscription says why its checks
  fail.
- youtube-manager: the start page says how much disk space is free, for downloads and in the
  library, and warns below 20 GB.

### Changed

- When YouTube limits the connection, all pages of youtube-manager say so in the same words, and a
  failed download waits longer before the next try.
- "Refresh details" of many downloads downloads nothing new: what was cancelled, removed or skipped
  stays as it is.
- A release that migrates data is a major only when the installed release cannot run on that data
  any more. Until now every migration made one, and right after a major `--rollback` refuses.
  `CONTRIBUTING.md` and `docs/release-checks.md` have the new rule.
- Two comments in `docker-compose.yml` and `squid/squid.conf` say what the token provider is for:
  only some of yt-dlp's clients need its tokens.

### Fixed

- youtube-manager: a finished video stays finished when refreshing its details fails or is
  cancelled, and it keeps its day, so Jellyfin does not list it as new.
- youtube-manager: a playlist or channel that is gone is given up on after 8 tries, and its page
  shows YouTube's own reason.

## [4.1.1] - 2026-12-24

A patch: a host on 4.1.0 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.1.1`. Nothing is needed by hand.

- **Away for a few minutes:** youtube-manager with its worker. A download it was working on goes on
  after the install.
- **Away for a moment:** every other page and the apps' way to the internet, while nginx and Squid
  restart.
- **The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back 4.1.0
  with youtube-manager 1.2.9. No data needs a step.

### Changed

- youtube-manager 1.3.0. Its pages have a new design that fits a phone and follows the device's
  light or dark setting. A failed download says why, and when the next try comes. Times are shown in
  the device's own time zone. No setting, volume or database changes.
- The documents are checked against the code once more, and what they said twice stands in one
  place now. For a new host, [docs/setup.md](docs/setup.md#before-the-first-start) names the folders
  that need an owner before the first start, and what to do when Docker's network ranges collide.
- Four comments in `squid/squid.conf`, `nginx/nginx.conf`, `host/update-release.sh` and
  `scripts/check-consistency.sh` say what is true today. No setting and no code changes.

### Removed

- The way back to 2.2.0 in [docs/repair.md](docs/repair.md). It needs code and an image that no
  registry has, and since 4.0.0 its commands lead to another release.

## [4.1.0] - 2026-12-23

A minor: a host on 4.0.0 installs it by itself between 04:55 and 06:15, or you install it by day
with `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.1.0`. The firewall gets a short,
fixed list of rules.

- **Away for up to two minutes:** the tunnel and the apps' way to the internet. The install creates
  Squid and cloudflared again, with their new fixed addresses. Every other container runs on.

### Migration

Nothing is needed before the install. The health gate does not try the ways out to the internet, so
try them after it:

1. Open a page through the tunnel.
2. Start a download that has peers.
3. Open a website on a device at home that uses Pi-hole.
4. Let one app look for updates or search an indexer.

**The way back:** `sudo /usr/local/lib/jelly-stack/update-release.sh --rollback` brings back 4.0.0
with its firewall rules. It must reach GitHub. If the new rules cut off the way there, first load
the ones of 4.0.0 from the host's own copy. That also restarts Seerr, and the 05:07 container update
writes the new rules again, so run the rollback on the same day:

```bash
sudo git -C /srv/jelly-stack show v4.0.0:host/update-firewall.sh |
  sudo tee /root/firewall-4.0.0.sh > /dev/null
sudo bash /root/firewall-4.0.0.sh
```

**When the power fails during the install,** the host finishes or undoes it at its next start. The
updater of 4.0.0 runs this install, and one case it cannot undo alone: a stop after the new files
are there and before the new rules are. The log then says `the stack needs manual repair`, and the
tunnel and the apps have no internet. An install that fails while it creates the two containers can
end the same way. Then:

1. `cat /srv/jelly-stack/VERSION` prints `4.0.0`. If not, stop and follow
   [Manual repair](docs/repair.md#manual-repair).
2. `sudo /srv/jelly-stack/host/update-firewall.sh` writes the rules of 4.0.0. It prints no
   `[ERROR]`.
3. `sudo /usr/local/lib/jelly-stack/update-release.sh --health` ends with `the health gate passed`.
4. `sudo mv /var/lib/jelly-stack/transaction /var/lib/jelly-stack/transaction.repaired` prints
   nothing. The next nightly run installs 4.1.0 again.

### Changed

- The repository's privacy check knows two more of the stack's own fixed container addresses, for
  Squid and cloudflared.
- The firewall has a fixed list of 21 rules instead of one it built from the addresses of 23
  containers. Squid and cloudflared get fixed addresses, as qBittorrent and Pi-hole have, and every
  other container may reach only its own network. What may go out to the internet is the same.
- The rules are in force right after Docker starts, also while a container is down, and they hold
  when a container gets another address. They go in as one step.
- `update-firewall.sh` no longer restarts Seerr. It still waits for Squid, but only after the rules
  are in place, to record the addresses that Squid read.
- Squid restarts by itself only when a container that `squid.conf` names has moved, not for every
  container.

### Fixed

- Undoing an install brings the old firewall rules back also when the install stopped before it
  wrote its own, for example in a power cut.

## [4.0.0] - 2026-12-23

A major release: the nightly run only reports it, and you install it by hand with the steps below.
Grafana Alloy takes over the logs from Promtail, `JELLYFIN_USER` becomes a must, and Seerr checks
certificates again.

- **Away for a few minutes:** Seerr, which the install recreates. If a container is not back after
  five minutes, the host goes back to 3.1.0 by itself.
- **Away for up to two minutes:** Grafana, and the apps' way to the internet, while Squid restarts.
  Prometheus and Loki restart too. Jellyfin runs on.

### Migration

Start only when `sudo /usr/local/lib/jelly-stack/update-release.sh --status` shows v3.1.0 as
installed: an older updater refuses a release without Promtail.

**Before the install, Jellyfin's user:** `.env` must have `JELLYFIN_USER`, or the preflight refuses
the release. If the line is missing, first follow [Jellyfin's user](docs/setup.md#jellyfins-user),
because the files need the new owner. `JELLYFIN_USER=0:0` keeps Jellyfin running as root.

**Before the install, Seerr:** it must reach Jellyfin by its plain port. Otherwise nobody can sign
in to Seerr after it. Both commands only read:

1. This prints `200`, so Jellyfin answers there without a redirect:

   ```bash
   sudo docker exec seerr node -e "
     fetch('http://jellyfin:8096/System/Info/Public', {redirect: 'manual'})
       .then(r => console.log(r.status))"
   ```

2. This prints `false jellyfin 8096`, the address Seerr has saved:

   ```bash
   sudo docker exec seerr node -e "
     const j = require('/app/config/settings.json').jellyfin;
     console.log(j.useSsl, j.ip, j.port)"
   ```

If one prints something else, first follow
[Seerr's way to Jellyfin](docs/setup.md#seerrs-way-to-jellyfin), in its order.

**The install, and the change from Promtail to Alloy:**

1. `sudo /usr/local/lib/jelly-stack/update-release.sh --preflight v4.0.0` checks the seal and ends
   with `v4.0.0 passed the preflight`.
2. Set a Grafana silence, then install with
   `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v4.0.0`, while Promtail still runs. It
   ends with `v4.0.0 installed (was v3.1.0)`. Alloy goes on where Promtail has read to.

   Never stop Promtail before: a failed install could then not go back by itself, because the
   firewall script of 3.1.0 needs the address of a running Promtail.
3. Once the install has ended well, stop Promtail and remove its container. Until then, a new line
   of a host script can arrive twice, and a container that only stands still fails `--health`:

   ```bash
   sudo docker stop promtail && sudo docker rm promtail
   ```

   The alert "Container has vanished" then names Promtail, and clears by itself within six hours.

4. In Grafana's Logs dashboard, new lines must arrive from a container and from a host script.
5. After a week without trouble, remove its image too:

   ```bash
   sudo docker image rm \
     grafana/promtail@sha256:a761cb834cfaeee29745440d4884d6748f0a08d8f68928db1d707018c1dcfbe9
   ```

When the install fails, it goes back by itself and Promtail goes on. Before you try again, delete
`alloy/data/loki.source.file.files` in the stack's folder. Otherwise Alloy sends again what Promtail
sent in between. After an install that ended well, `--rollback` alone stops above 3.1.0: see
[The way back to 3.1.0](docs/repair.md#the-way-back-to-310).

### Changed

- `JELLYFIN_USER` in `.env` is a must, and Compose refuses to start without it. Up to now Jellyfin
  then ran as root.
- Grafana Alloy collects the logs instead of Promtail, which gets no fixes any more. The labels, the
  levels and the redaction of secrets stay the same. Lines of the host scripts now lose their colour
  codes too, and blank ones are dropped. Alloy sends no usage report.
- The alert "Alloy is dropping log lines" replaces the one about Promtail.
- The preflight checks Alloy's config with `alloy validate` instead of a Promtail that ran for 15
  seconds. It leaves that check out for a release without Alloy, so 3.1.0 stays within reach
  ([The way back to 3.1.0](docs/repair.md#the-way-back-to-310)).

### Fixed

- CI's test of Jellyfin's user no longer fails by chance. Compose makes the networks in any order,
  and `monitoring` could take the address range of `proxy_lan`; the test gives it one of its own.
- The same test repeats the change of owner once, as `docs/setup.md` says, when Jellyfin still wrote
  a file as root meanwhile.

### Security

- Seerr checks certificates again. The check was off for all its HTTPS calls, also those to the
  internet, because Jellyfin's certificate is not made for the name `jellyfin`.

## [3.1.0] - 2026-12-22

A minor: a host on 3.0.1 installs it by itself between 04:55 and 06:15. Nothing is needed by hand.

- **Away for a few minutes:** Jellyfin, Seerr, youtube-manager and qBittorrent, with their
  downloads. The install recreates them, and cAdvisor and Promtail. If one is not back after five
  minutes, the host goes back to 3.0.1 by itself.
- **Away for up to two minutes:** every other page and the apps' way to the internet, while nginx
  and Squid restart.

### Added

- Jellyfin can run as a normal user instead of root. `JELLYFIN_USER` in `.env` names it, and without
  that line nothing changes. `docs/setup.md` has the steps, under "Jellyfin's user".

### Changed

- youtube-manager 1.2.9. A finished download shows up in Jellyfin 12 by itself again. A download
  whose server hangs up tries another one, and a failed entry can be removed from the list.
- The firewall drops 79 rules that never matched: one for Cloudflare's addresses to Jellyfin, which
  publishes no port, and 78 for Docker's DNS inside each container. It no longer fetches
  Cloudflare's address lists, and the host no longer needs `ipset`.
- The preflight takes a release without a service `promtail`, and then leaves out its check. A later
  release replaces Promtail, which gets no fixes any more.
- cAdvisor comes from `ghcr.io/google/cadvisor`, where it is published now, at 0.61.1; `gcr.io` gets
  no new version after 0.55.1. cAdvisor and Promtail (3.6.11) are pinned by version and digest,
  because either could take over the host. Dependabot proposes newer versions.
- The updater writes every step of an install through to the disk, and its record of the step, so
  the repair after a power cut finds both.
- The updater's messages about a repair name `docs/repair.md`, which holds the steps.
- Every script that logs a command's output skips a blank last line. In the watchdogs such a line
  ended the run with an error.

### Removed

- Squid's second DNS server, 1.1.1.1. The firewall blocks it, so it was no fallback.
- `JELLYFIN_URL` and `JELLYFIN_TOKEN` in Seerr's container. Seerr reads neither: it keeps Jellyfin's
  address and key in its own settings.
- Squid's rules for the token provider, which `NO_PROXY` keeps away from Squid, and
  `www.google-analytics.com` in its list of allowed hosts.
- qBittorrent's second DNS server, Docker's own resolver, which is in charge anyway.
- The one-time guide that moved the host onto sealed releases, with its helper functions and their
  tests. `docs/repair.md` keeps what a repair still needs, under "Recording a release by hand".

### Fixed

- After a boot, the firewall closes before it waits for any container. Up to now a container that
  was down kept it open, for as long as it was down. Now its rules are left out, the others go in,
  and the run still fails with an error and is tried again.
- Squid's `access.log` and `cache.log` no longer grow without a limit. The nightly container update
  rotates them, and seven old ones of each stay.

### Security

- The nightly container update no longer puts Jellyfin's API key on a command line, where every user
  of the host could read it.

## [3.0.1] - 2026-12-22

A patch: a host on 3.0.0 installs it at night by itself. The install restarts nginx and then Squid,
so all pages and the apps' way to the internet are away for a moment.

### Changed

- The documentation is easier to read. The README says what you need, how to get and use the stack
  and what can go wrong; `docs/` holds the details, one page per subject, with diagrams.
- `docs/releases.md` is split: `docs/release-checks.md` holds the checks, the install and the
  rollback, `docs/repair.md` the repairs. A documentation finding now fails CI.

### Security

- nginx answers 403 to a WebSocket that another site's page opens, for every app. Up to 3.0.0 such a
  page, opened in a browser at home, could reach Tdarr's live connection. Tdarr accepts it without
  the `Connection` header, which is all that 2.2.0 took away.
- The Tdarr example turns the login on, and `docs/setup.md` says how to set it up. The example no
  longer carries a placeholder for the key that signs logins, so Tdarr makes its own.

## [3.0.0] - 2026-12-22

A major release: the nightly run only reports it, and you install it by hand with the steps below.
youtube-manager moves from code copied to the host to its published image 1.2.8, which migrates the
database at its first start. The install recreates youtube-manager, its worker and the token
provider, so the page is away for a few minutes, and restarts Squid.

### Migration

Start only when `sudo /usr/local/lib/jelly-stack/update-release.sh --status` shows v2.2.0 as
installed: the way back leads there.

1. Add `YTM_ALLOWED_HOSTS=` with the page's own name, `ytdl.<LAN domain>`, to `.env`. Without it
   the preflight refuses the release; with a wrong name the page answers 400 to everyone, which
   the health gate does not notice.
2. `sudo /usr/local/lib/jelly-stack/update-release.sh --preflight v3.0.0` checks the seal and ends
   with `v3.0.0 passed the preflight`. Then pull both pinned images by hand, because the updater of
   2.2.0 does not do it yet:

   ```bash
   sudo git -C /srv/jelly-stack show v3.0.0:docker-compose.yml |
     awk '/image: .*@sha256:/ { print $2 }' | sort -u | xargs -n 1 sudo docker pull
   ```

3. Set a Grafana silence, then install with
   `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v3.0.0`. It ends with
   `v3.0.0 installed (was v2.2.0)`. When it fails, it goes back to 2.2.0 by itself.
4. Add a short video on the page. It must arrive in full quality and play in Jellyfin.

Until that download is proven, keep the old code in `youtube-manager/` and the old image
`jelly-stack/youtube-manager:latest`: 2.2.0 needs both. Then you may remove them, in this order:

1. Pack the old code without `data/` into an archive outside `/srv/jelly-stack`, and check that
   the archive opens. No registry and no git history has this code.
2. Delete the old code, but never `youtube-manager/data/`, which holds the database.
3. Remove the old image.

**After that, 2.2.0 is no simple way back any more**
([releases, The way back to 2.2.0](docs/releases.md#the-way-back-to-220)).

### Added

- `YTM_ALLOWED_HOSTS` in `.env`: the names youtube-manager's page answers to. Any other gets 400.
- The nightly container update removes old images that were pinned by digest, which Docker's own
  prune can leave behind ([releases, Pinned images](docs/releases.md#pinned-images)).
- `scripts/check-image-pin.sh` checks youtube-manager's pin before it moves: the seal, the
  release's own digest and what the registry serves
  ([CONTRIBUTING](https://github.com/Ochsyp/jelly-stack/blob/main/CONTRIBUTING.md#pinned-images)).
- The preflight pulls every image a release names and the host lacks. Before, a release that
  changed the image of most services failed and rolled back. The updater of this release does it,
  so it works from the next install on ([releases, The preflight](docs/releases.md#the-preflight)).

### Changed

- youtube-manager and youtube-worker run youtube-manager's published image, pinned by version and
  digest. The host builds no image any more, so a new yt-dlp arrives with a release of this
  repository and no longer every night.
- The PO-token provider is pinned to 2.0.2, the release of the image's plugin, which refuses a
  provider of another major version. It followed `latest` before.

## [2.2.0] - 2026-12-21

A minor release: the host installs it at night by itself, with nothing to do by hand. The install
recreates nginx and youtube-manager, so all `<service>.<LAN domain>` pages are away for some
seconds, and restarts Squid. It rebuilds the firewall, which restarts Seerr.

### Changed

- On plain HTTP nginx gives no answer to an unknown name, to the host's bare address, or to
  Jellyfin's and Seerr's names, which work over HTTPS only. All of these showed Bazarr. The other
  `<service>.<LAN domain>` names work as before.
- The firewall blocks qBittorrent from other devices on the home network, torrent peers there
  included. Public peers and trackers stay open; services on the host itself are not covered. Port
  mapping (UPnP, NAT-PMP) loses nothing: its requests never left Docker's bridge for the router.
- nginx also starts while Tdarr is down. Squid still needs Tdarr, so neither an install nor
  `--rollback` starts while Tdarr is stopped ([releases, Rollback](docs/releases.md#rollback)).
- The release guide says what a rollback and a repair by hand need, what Grafana keeps after a
  rollback, and which watchdogs stay silent during an install.
- The consistency check fails when the release guide's table "Files on the host" and the state
  files of the host scripts differ. Nothing changes on the host.

### Removed

- Ports 8085 (youtube-manager) and 8266 (Tdarr's server) are closed on the home network. The pages
  of both apps stay at `ytdl.<LAN domain>` and `tdarr.<LAN domain>`, and Tdarr's node connects
  inside Docker.

### Fixed

- Live updates work through nginx: it passes WebSockets on to the apps, where they failed before.
  It does so only for an app's own page and for clients that send no `Origin` header, not for a
  page of another site.

## [2.1.0] - 2026-12-21

A minor release: the host installs it at night by itself, with nothing to do by hand as long as
`.env` is `root:root` with mode 600 or 400 (see Added). The install recreates Grafana and
Prometheus, whose data stays, and restarts nginx, Promtail and Squid. It rebuilds the firewall,
which restarts Seerr, and adds the new check's cron line.

### Added

- A daily check posts one line to Discord at 07:00 UTC; a missing line means the alert path is
  broken. Critical alerts start with `@here` while they fire. The home dashboard shows failed sends
  and the last daily check. For the failed sends Prometheus now reads Grafana's own metrics, and
  the firewall allows it ([README, Alerts](README.md#alerts)).
- The host checks the alert path every 5 minutes and posts to Discord itself, with `@here`,
  when Grafana, Prometheus or Loki stop answering for 20 minutes or Grafana's sends fail. It
  also logs an `[ERROR]` once a day while `.env` is not `root:root` with mode 600 or 400
  ([README, Alerts](README.md#alerts)).
- `sudo /srv/jelly-stack/host/alert-path-watchdog.sh --test-post` sends one TEST line to Discord
  from the host, without a mention, so a check by hand can prove that path without an outage
  ([README, Alerts](README.md#alerts)).
- The Logs dashboard counts and lists the release updater's `[WARN]` lines of the last 7 days.
  Those lines page nobody ([releases, Logs and alerts](docs/releases.md#logs-and-alerts)).

### Changed

- CI runs the harnesses of the bootstrap helpers and of every host script that uses awk inside
  Debian 12, with mawk, the awk the Pi runs; before, only the updater's and the preflight's. The
  step fails if that awk is not mawk. Nothing changes on the host.
- The local checks run that Debian 12 step too, also from a git worktree, when podman or Docker is
  installed; otherwise their Skipped line names it. Nothing changes on the host.
- The guards and mount watchdog tests run no real curl or flock where `/usr/sbin` is `/usr/bin`,
  and never the `update-firewall.sh` of a stack in `/srv/jelly-stack`. Nothing changes on the
  host.

### Fixed

- The health gate warns when Docker cannot return Grafana's log. It used to pass in silence,
  without checking Grafana's provisioning. It still passes, without a rollback. This works from
  the install after this one, since the installed updater runs the gate.
- Grafana's `/metrics` pages no longer answer on the home network: nginx returns 404, and Compose
  no longer publishes port 3000. The bootstrap runbook's helper `grafana_rules` reads them on the
  monitoring network.
- The bootstrap runbook reads Prometheus at its container address, with two new helpers, `mon_url`
  and `prom_ready`. Port 9090 never answered on the host, and Compose no longer publishes it.
- The bootstrap runbook expects what this release prints; it still named 2.0.0's output. It asks
  for `.env` as `root:root` with mode 600 or 400, and its rollback deletes the daily check's rule.
  The consistency check holds its rule count and that delete list to `rules.yaml`. Nothing changes
  on the host.

## [2.0.2] - 2026-12-19

A patch release: the host installs it at night by itself, with nothing to do by hand. On the host
only the health gate's Grafana check changes (see Fixed); the rest is the repository's standard,
CI, docs and release flow. It is the first release that GitHub Actions drafts.

### Changed

- Repository standard 2.2.2: adopted, with the hooks, checks, workflows and blocks.
- CI runs in the standard's `ci` workflow. The stages `ci/lint`, `ci/test` and `ci/system` run
  the checks of `validate.yml`, now on the standard's ubuntu-26.04 runners. The system stage runs
  on amd64, and all three also run every Monday.
- Test data is synthetic: the firewall harness uses three documentation ranges, and the examples
  name hosts under `example.invalid`. Only the stack's own Docker network addresses are exempt
  from the privacy scan (CONTRIBUTING.md, Test data).
- The older changelog sections list Migration first, in the standard's order.
- The README, SECURITY.md and the release and bootstrap docs read more plainly: long sentences
  and paragraphs became lists. No command, path, number or check changed.
- `docs/bootstrap.md` says at each check of the cron jobs whether it runs before or after step
  7.6 moves them from root's crontab to `/etc/cron.d/jelly-stack`.
- The repository is public: its config says so, and a sync wrote the standard's public texts.
  The docs say the host reads it over HTTPS; the deploy key is only for a private repository.
- Releases follow the standard's flow with seals: GitHub Actions drafts each release, and the
  maintainer seals it with the standard's seal tool. The host checks the seal as before.
- The release guide says a check by hand that waits for the install window ends with exit 75,
  without its completion line.
- The README links image-backup as a public repository. The release guide keeps the deploy key
  only as the way to reach a private image-backup repository.

### Removed

- `.github/workflows/validate.yml`, which the standard's `ci` workflow and the three stages
  replace, and the old hooks, which the standard's hooks replace.

### Fixed

- The health gate no longer misses an error in Grafana's provisioning log: once its `grep -q`
  quit, the grep before it could die of SIGPIPE under `pipefail`. It now reads the whole log,
  and a failing `docker logs` no longer hides an error line it printed.

## [2.0.1] - 2026-12-18

A patch release: the host installs it at night by itself, with nothing to do by hand. Its
install puts the new unit `docker-waits-for-mounts.service` and the mount watchdog's cron line
in place, as it does for every unit and cron file of a release.

### Added

- CI runs `scripts/check-local.sh` a second time under `en_US.UTF-8`, in a job of its own
  (`locale`), so a test that depends on C sort order fails in CI too. The job fails if the
  runner lacks that locale. Nothing changes on the host.
- CI's `preflight` job runs the preflight and the mount watchdog on real Docker a second time
  under `en_US.UTF-8`, passed through `sudo env`, after a check that the runner has that locale;
  on the host, cron can hand both scripts the system locale. `scripts/check-consistency.sh`
  checks that each script runs once in each locale. Nothing changes on the host.
- CI runs `host/mount-watchdog.sh` against a real container whose bind went stale
  (`scripts/ci/mount-watchdog-real.sh`, in the `preflight` job). It checks the real
  `docker inspect` line, the kernel's mount tables, one `[ERROR]` and one restart of that
  container only, the healed mount and a silent second run. Nothing changes on the host.

### Changed

- README: the Theme Songs plugin downloads nothing on purpose; a `theme.mp3` in a show's
  folder still plays.

### Fixed

- The updater, preflight and install tests looped until their time limit when the `rm` found
  first on PATH was a wrapper (a shim or a guard) that runs the next `rm` on PATH: the tests'
  own `rm` stub called that wrapper, and the wrapper found the stub again. The stubs that hand
  on to the real `rm`, `chmod`, `date`, `sleep` and `python3` now run it with the caller's PATH,
  and a new updater test case proves it with such a wrapper. Nothing changes on the host.
- After an unclean stop the media disk can mount after Docker has started its containers, and
  every container that binds it then sees the empty folder under the mount point: Jellyfin plays
  nothing until the containers are restarted by hand. Two parts fix this:
  - `host/docker-waits-for-mounts.service` makes Docker wait for `/mnt/media`, `/mnt/downloads`
    and `/mnt/jellyfin-config` at boot, or until each mount has failed. Docker still starts
    without a disk, so DNS, Grafana and the alerts keep working.
  - `host/mount-watchdog.sh`, from cron every 5 minutes, restarts a container that still sees
    the empty folder under a data mount the host has mounted, and logs an `[ERROR]`, so
    `jelly-stack-cron-error` pages. A disk that is not mounted at all is left to
    `jelly-stack-mount-missing`. A container is restarted at most once in 30 minutes.
  - Promtail ships `/var/log/mount-watchdog.log` under `job="jelly-stack-cron"`.
  - `docs/bootstrap.md` installs and enables the new unit in step 7.7 and removes it in the
    Rollback; `docs/releases.md` lists it among the files on the host.
- The bootstrap helpers harness failed one case under a locale that sorts unlike C, such as
  `en_US.UTF-8`: it sorted the helper names with the caller's collation but compared them with
  a list in C order. It now sorts them in C order, and `scripts/check-local.sh` runs the harness
  once more under `en_US.UTF-8` where that locale is installed; it reads the locale list
  before searching it, because under `pipefail` an early-exiting `grep -q` could skip that run.
  Nothing changes on the host.
- `youtube-worker` gets 60 seconds to stop (`stop_grace_period: 60s`), as youtube-manager
  advises: Docker's default of 10 seconds can cut off a copy into the library or the database
  snapshot. `scripts/check-consistency.sh` keeps the line. The nightly install recreates the
  worker once; nothing to do by hand.
- `scripts/check-local.sh` names each tool it could not find once in its "Skipped" line, and
  names PyYAML only when promtool is there. Its helpers move to `scripts/check-local-lib.sh`,
  which a new harness tests. Nothing changes on the host.

## [2.0.0] - 2026-12-09

A major release: a host on image-backup 2.x needs a step by hand before it installs it (see
Migration). No host installs it at night by itself.

### Migration

- **A host on image-backup 2.x** (`/usr/local/sbin/image-backup --version` prints
  `image-backup 2.x.y`) first moves image-backup to 3.0.0 by hand, as image-backup's own notes
  say. Without 3.0.0 the new line grows the image no more, and the nightly backups fail.
  - **Its image-backup component switched off** (`--status` says so): that move is all.
  - **Switched on:** stay on v1.x. The updater cannot yet take image-backup across a major: it
    only reports one, and `--record` refuses a component that already has a version.
- **Then, and on a host already on image-backup 3.0.0 or later:** install this release with
  `sudo /usr/local/lib/jelly-stack/update-release.sh --apply v2.0.0`, as every major needs.
  Nothing else by hand.
- **A host that has not joined yet** joins through `docs/bootstrap.md` from this release; step
  0.5 names what it needs.

### Changed

- The 03:00 image-backup line in `host/cron.d/jelly-stack` drops `-g 12288`, for image-backup
  3.0.0 or later. That version keeps a reserve of 4096 MB free in the image and grows it only
  when less is free; `-g` sets that reserve, and no longer grows a shrunk image before each copy.
  The comment above the line says so.
- Step 0.5 of `docs/bootstrap.md`, the fresh image, follows image-backup 3.0.0: the build runs
  without `-g`, a check of its last three log lines proves the weekly copy, the run summary and
  the success line, and the rollback first removes the `pi.img.partial` or `pi.img.inprogress`
  that a failed build leaves.
- The runbook's example release is v2.0.0.

## [1.0.0] - 2026-12-04

### Migration

The host still runs the files from before the import. It moves to v1.0.0 in one sitting,
through the bootstrap in
[docs/bootstrap.md](https://github.com/Ochsyp/jelly-stack/blob/v3.0.1/docs/bootstrap.md), which
covers every change listed above. The deploy steps that stood here until then, one block per phase,
are in this file's history.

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
- `docs/bootstrap-helpers.sh`: the shell functions the one-time bootstrap uses on the host:
  reading Squid ACLs and Prometheus targets, hiding secrets in output,
  checking the firewall's catch-all DROPs, the docker lock, stale single-file mounts and
  Grafana's rule count. `scripts/ci/bootstrap-helpers-test.sh` tests each one on made-up files
  and against stubs, and runs in `check-local.sh` (phase 25f).
- `docs/releases.md`: making a release, with the checks before and after the hand seal;
  stopping a release; repairing the updater from a verified seal; a new release key; and the
  host's steps once the repository is public (phase 25f).
- `scripts/check-consistency.sh` checks that every updater option and every `/etc/jelly-stack`
  and `/var/lib/jelly-stack` file the docs name exists in `host/update-release.sh` (phase 25f).
- `docs/bootstrap.md`, the runbook that moves a host from its pre-import files to a root-owned
  checkout of the first sealed release in one sitting. It covers:
  - the trust anchor, the read-only deploy key and GitHub's pinned host key;
  - the seal checked by hand, and the updater installed from the verified tree;
  - a review of every change git would make, and the host-only files built from the host's own
    values;
  - the preflight, root-only backups and the checkout;
  - the cron file, both units and `--record`;
  - a check after every step, and a full rollback.

  It also says which secrets the backup image exposed and how to replace the image. Values only
  one host knows stay in its own note. `check-consistency.sh` checks that the helpers the
  runbook loads are exactly those `docs/bootstrap-helpers.sh` defines, and that every rule uid it
  names exists (phase 25f).
- `scripts/check-consistency.sh` checks that `VERSION` and the CHANGELOG name one release: its
  newest dated section and the links to the release and to the changes since it.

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
  keeps the first night of every open notice.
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
- CONTRIBUTING's "Deploying" became "Releasing": a merge changes nothing on the host, which
  installs only sealed releases; host steps go under `### Migration`, required for a major.
  SECURITY.md describes the sealed releases and the deploy key. The README names the recovery
  unit and the installs at 04:57. The pull request template asks for Migration on the host
  instead of deploy steps (phase 25f).
- The CHANGELOG's deploy steps gave way to a `### Migration` section that points to the
  bootstrap runbook (phase 25f).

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
- The preflight on real Docker in CI points the release's recover unit at the test bed's
  installed updater, as a host always has one before a preflight. Before, `systemd-analyze`
  refused the unit on GitHub's runner, which has no `/usr/local/lib/jelly-stack`, and every case
  stopped there. A failed case now also shows the preflight's tool output.
- A manual `--apply` or `--rollback` starts its own transient unit also from a shell that already
  runs inside another unit, such as a CI runner's step or a shell a service started. Before, any
  `INVOCATION_ID` made it skip the unit, so a closed terminal could stop the install halfway.
  It now skips only inside its own unit, which `systemd-run` marks with `JELLY_STACK_UNIT`.
- The preflight's Promtail check no longer waits for ever on a host whose Docker client ignores
  TERM. Promtail's dry run never ends by itself, so the check looks after 15 seconds whether its
  container still runs, then removes the container. Before, it expected `timeout`'s TERM to end
  a client started with `--sig-proxy=false`. On GitHub's runner that client ignored TERM and was
  killed, so every preflight waited, and no release would ever have been called ready.
  The test bed's real-Docker cases use the real `sleep` for that wait, as a host does, and its
  stand-in Docker answers at once and takes a moment to start the check container. The
  real-Docker harness's nightly case stops at "would install", as the stand-in harness's does.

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
  Jellyfin could change it until the mount. The bootstrap runbook, `docs/bootstrap.md`, says
  what that means for the secrets in it and for the image and its copies. cAdvisor, which is
  privileged, and Promtail, which holds the Docker socket, can still reach the image as root, as
  they can every host file. node-exporter mounts `/` too, but runs as
  `nobody`, which the folder's mode keeps out.
- `.gitleaksignore` accepts two gitleaks findings by fingerprint: a made-up token and a made-up
  `curl -u` login in the test of the masking helper, from the merge of pull request 12. Neither
  is real. The test now builds both inputs from fragments at run time, so the tree holds neither
  whole and no new finding comes from it. Its sample addresses move from private ranges to the
  documentation ranges.

[Unreleased]: https://github.com/Ochsyp/jelly-stack/compare/v4.6.0...HEAD
[4.6.0]: https://github.com/Ochsyp/jelly-stack/compare/v4.5.0...v4.6.0
[4.5.0]: https://github.com/Ochsyp/jelly-stack/compare/v4.4.0...v4.5.0
[4.4.0]: https://github.com/Ochsyp/jelly-stack/compare/v4.3.0...v4.4.0
[4.3.0]: https://github.com/Ochsyp/jelly-stack/compare/v4.2.1...v4.3.0
[4.2.1]: https://github.com/Ochsyp/jelly-stack/compare/v4.2.0...v4.2.1
[4.2.0]: https://github.com/Ochsyp/jelly-stack/compare/v4.1.1...v4.2.0
[4.1.1]: https://github.com/Ochsyp/jelly-stack/compare/v4.1.0...v4.1.1
[4.1.0]: https://github.com/Ochsyp/jelly-stack/compare/v4.0.0...v4.1.0
[4.0.0]: https://github.com/Ochsyp/jelly-stack/compare/v3.1.0...v4.0.0
[3.1.0]: https://github.com/Ochsyp/jelly-stack/compare/v3.0.1...v3.1.0
[3.0.1]: https://github.com/Ochsyp/jelly-stack/compare/v3.0.0...v3.0.1
[3.0.0]: https://github.com/Ochsyp/jelly-stack/compare/v2.2.0...v3.0.0
[2.2.0]: https://github.com/Ochsyp/jelly-stack/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/Ochsyp/jelly-stack/compare/v2.0.2...v2.1.0
[2.0.2]: https://github.com/Ochsyp/jelly-stack/compare/v2.0.1...v2.0.2
[2.0.1]: https://github.com/Ochsyp/jelly-stack/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/Ochsyp/jelly-stack/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/Ochsyp/jelly-stack/releases/tag/v1.0.0
