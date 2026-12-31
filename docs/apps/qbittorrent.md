# qBittorrent and Jackett

qBittorrent downloads what Sonarr and Radarr choose. Jackett belongs to it: it fills the search page
inside qBittorrent, for searches by hand.

- **The upload is as good as off.** See [No upload](#no-upload).
- **qBittorrent reaches the internet directly,** without Squid. The firewall keeps it out of the home
  network ([architecture.md](../architecture.md#the-way-out)).
- **The settings live in both apps' own files.** The nightly backup image holds them
  ([host.md](../host.md#the-backup-image)).

## The way of a download

```mermaid
flowchart TD
  A[Sonarr or Radarr] --> Q[qBittorrent]
  H[Search by hand] --> J[Jackett]
  J --> Q
  Q --> I[Folder incomplete]
  I --> R([Read again: every piece right?])
  R -->|no| Q
  R -->|yes| C[Folder completed]
  C --> L[Copied into the library]
```

1. Sonarr or Radarr hands over a release, with its own category.
2. qBittorrent loads it into `/data/torrents/incomplete`, without files that are programs.
3. When it is finished, qBittorrent reads it from the disk once more. It fetches a damaged piece again.
4. It moves to `/data/torrents/completed`, into the category's folder.
5. The app copies the video into the library and removes the download from qBittorrent.
6. A download started by hand has no category. No app fetches it, and it stays until someone deletes it.
7. One with the tag `picture-check` has no category for a while either. The
   [picture check](../host.md#the-picture-check) reads it before the app may have it.

## No upload

Uploading is not allowed here. qBittorrent has no switch for that, so each limit has its lowest value:

| Setting | Value |
|---|---|
| Upload speed for everything | 1 KiB/s |
| Upload slots, in all and for each torrent | 1 |
| Torrents that upload at a time | 1 |
| Ratio at which a torrent stops | 0, so at once when it is finished |
| Alternative speed limits, and their schedule | off. The upload in them is 1 KiB/s too |

Please leave these as they are. In the speed limit, 0 means "no limit".

## The other settings

| Setting | Value | App's default | Why |
|---|---|---|---|
| Downloads at a time | 10 | 3 | one stuck download does not hold up the rest |
| Active torrents | 20 | 5 | leaves room beside the 10 downloads |
| Connections, in all and for each torrent | 300 and 50 | 500 and 100 | a careful value for a small host, not measured |
| Protocol | TCP only | TCP and µTP | the [TRaSH guide](https://trash-guides.info/) recommends it |
| Torrent management | automatic | manual | the category decides the folder |
| Folder for unfinished downloads | on | off | the apps never see half a file |
| Excluded file names | on, 27 patterns | off | see below |
| Space reserved at the start | none | none | a download takes only the space it has filled |
| Read again when finished | on | off | a piece can break on its way to the disk. The apps wait meanwhile |
| Size of the log file | 1 MiB | 65 KiB | most lines are logins, and they pushed the real events out |

**"Read again when finished"** is "Recheck torrents on completion" under Options, Advanced. Sonarr and
Radarr show a download as queued while it runs, and take the file only after it.

**The tag `low-disk`** marks a download that the [download guard](../host.md#the-download-guard) has
paused. It starts it again by itself. Take the tag off, and the download stays paused.

**The tag `keep`** is yours. A download with it stays, however long it
[receives nothing](../host.md#downloads-that-stand-still).

**Program files are never loaded.** Some releases brought them. The 27 patterns cover:

- **programs:** `*.exe`, `*.scr`, `*.com`, `*.pif`, `*.cpl`, `*.msi`, `*.msp`, `*.dll`, `*.jar`, `*.apk`;
- **scripts:** `*.bat`, `*.cmd`, `*.vbs`, `*.vbe`, `*.js`, `*.jse`, `*.wsf`, `*.wsh`, `*.hta`, `*.ps1`,
  `*.psm1`, `*.sh`;
- **what starts or hides one:** `*.lnk`, `*.reg`, `*.arj`, `*.lzh`, `*.zipx`.

A release that holds nothing else ends with 0 bytes. The [media search](../host.md#the-media-search)
removes it. Sonarr and Radarr refuse such a release too, when they see its files.

**The two categories** are `tv-sonarr` and `radarr`. Each app looks only at its own.

## Jackett

Jackett searches several sites at once. It serves only the "Search" page of qBittorrent, where you look
for something by hand. Sonarr and Radarr do not use it: their sources come from [Prowlarr](prowlarr.md).

| Setting | Value | Why |
|---|---|---|
| Sites | 5 | enough for a search by hand |
| FlareSolverr | set | for sites that check for a real browser |
| Way out | through Squid | each site's host must stand in `squid/torrent_domains.txt` |
| Requests at a time, in the search page's plugin | 20 | the plugin's default |

The two talk through a plugin in qBittorrent, "Jackett". Its file `jackett.json` holds Jackett's address
and key. When the key in Jackett changes, that file needs the new one.

## Access

- Both pages ask for a login. Sonarr and Radarr log in to qBittorrent too, with the same account.
- **qBittorrent accepts every host name.** With the login that is safe. To limit it: Options, WebUI,
  "Server domains". It needs the name in the browser and the container's name, `qbittorrent`.
- Jackett has no such list.

## Setting it up again

On a new host the backup image brings everything back. Without it, in qBittorrent:

1. Log in with the password that its log shows at the first start, and set your own.
2. **Downloads:** automatic management, the two folders, the excluded file names.
3. **Connection, Speed, BitTorrent, Advanced:** the values of the two tables above.
4. The two categories, without a folder of their own.
5. Add qBittorrent in [Sonarr and Radarr](sonarr-radarr.md#setting-it-up-again).

Then Jackett:

1. Set an admin password and add the sites. FlareSolverr is at `http://flaresolverr:8191`.
2. In qBittorrent, open "Search", "Search plugins", and add the Jackett plugin.
3. Write `http://jackett:9117` and Jackett's key into
   `qbittorrent/qBittorrent/nova3/engines/jackett.json`, and restart qBittorrent.
