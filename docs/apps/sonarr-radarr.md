# Sonarr and Radarr

Sonarr looks after series, Radarr after films. Both decide which release is good enough, hand it to
qBittorrent, and put the finished file into the library. This page says how they decide, and why.

- **The base is the [TRaSH guide](https://trash-guides.info/).** What differs from it stands in
  [What differs from the guide](#what-differs-from-the-guide), with the reason.
- **One profile in each app is in use.** The others came with the app, and nothing uses them.
- **The settings live in each app's own database,** not in this repository. The nightly backup image
  holds them ([host.md](../host.md#the-backup-image)).

## How a release is chosen

```mermaid
flowchart TD
  A[A source offers a release] --> B{Quality and size allowed?}
  B -->|no| X[Refused]
  B -->|yes| C{Score at least -6500, no rule against it?}
  C -->|no| X
  C -->|yes| D{Better than the file that is there?}
  D -->|no| X
  D -->|yes| E[qBittorrent downloads it]
  E --> F{Program files inside?}
  F -->|yes| G[Refused and blocked]
  F -->|no| H[Renamed and copied into the library]
  H --> I[Jellyfin shows it, Tdarr converts it]
```

1. New releases come from the sources' feeds: every 15 minutes in Sonarr, every 30 in Radarr. A search
   asks for one title.
2. A release of a quality or a size that is not allowed is refused.
3. The release collects points, see [The scores](#the-scores). Below -6500 it is refused.
4. "Better" means a higher quality first. Between equal qualities, the higher score wins.
5. A release that holds program files counts as failed, and is blocked.
6. The file gets its name and goes into the library. The old one goes into the recycle bin.
7. The app tells Jellyfin at once. Tdarr converts the file later.

What the apps miss, the [media search](../host.md#the-media-search) looks for again.

## The quality profiles

| | Sonarr | Radarr |
|---|---|---|
| Profile | `WEB-DL (1080p)` | `HD Bluray + WEB` |
| Best, all equal | WEB 1080p, Bluray 1080p | WEB 1080p, Bluray 1080p |
| Also allowed, best first | HDTV 1080p, WEB 720p, Bluray 720p, HDTV 720p | Bluray 720p |
| Replaces a file by a better one | yes, up to a score of 10000 | the same |
| Lowest score allowed | -6500 | -6500 |

- **No 4K:** every file ends at 1080p, because that plays everywhere without conversion.
- **No Remux:** it is several times as large, and Tdarr would shrink it again.
- **10000 is never reached,** so a better release can always replace a file. The guide does the same.
- Seerr asks for new titles with these two profiles.

## The scores

A release gets points for everything that fits it. Sonarr and Radarr call such a rule a custom format.

| Points | Sonarr | Radarr | Meaning |
|---|---|---|---|
| 1600 to 1800 | `WEB Tier 01` to `03`, `WEB Scene` | `HD Bluray Tier 01` to `03`, `WEB Tier 01` to `03` | release groups known for good work |
| 800 | - | `IMAX`, `IMAX Enhanced` | more picture |
| 125 | - | `Special Edition` | longer or special version |
| 75 | 17 streaming services; `HD Streaming Boost` adds 75 for some of them | - | decides between equal groups |
| 15 to 25 | - | five remasters and collections, three services | small plus for a good edition |
| 10 and 9 | `Prefer Original`, `Prefer English` | the same | the original language first, then English |
| 5 to 7 | `Repack/Proper`, `Repack2`, `Repack3` | the same | a corrected release beats the first one |
| -3000 | `x265 (HD)` | `x265 (HD)` | only when nothing else exists |
| -10000 | see below | see below | never |

**Never taken:**

- in both apps: a sound track that is neither English nor German, HDR or Dolby Vision, AV1, unpacked
  discs (`BR-DISK`), extras, groups with poor work (`LQ`, `Bad Dual Groups`), hidden names
  (`Obfuscated`);
- in Radarr also: 3D, sing-along and black-and-white versions, HDR made afterwards, scene releases.

No sum of good points lifts such a release over -6500, but `x265` stays above it. That is why the limit
is -6500.

Which groups belong to a format is the guide's list. It is taken over by hand and not repeated here.

## What differs from the guide

| What | Guide | Here | Why |
|---|---|---|---|
| Language | no rule | English or German sound only, the original language first | only these two are wanted here |
| Lowest score | 0 | -6500 | lets `x265` in, when nothing else exists |
| `x265 (HD)` | -10000 | -3000 | some old series exist in nothing else; Tdarr converts them |
| HDR and Dolby Vision | no rule in its 1080p profiles | -10000 | every file ends in normal colours, and a normal release needs no conversion of them |
| Qualities in Sonarr | WEB 1080p only | HDTV and 720p too | old series need it. The guide's second profile allows the same |
| WEB and Bluray 1080p | one above the other | equal | the gain is small, and Tdarr would convert it away |
| Two release groups | on the list of poor groups | also refused by a rule on the title | many sources leave out the group, so the list alone misses them |
| Names of series files, film folders | title without special characters | title as it is | another pattern would rename every file for no gain |
| `Scene` in Sonarr, `Retags`, `No-RlsGroup` | optional, off | 0 points | no difference: the guide leaves them off too |

The file sizes are the guide's tables for series and films. Only Sonarr's two lowest sizes for 4K Bluray
are smaller, and no profile here allows 4K.

## From the download to the library

| Setting | Value | Why |
|---|---|---|
| Program files in a download | the download counts as failed | some releases brought them. qBittorrent also leaves out such files |
| Finished and failed downloads | taken out of qBittorrent | the upload is off, so nothing needs to stay there |
| Subtitle files beside the video | imported (`.srt`) | they usually fit the release they came with |
| `Propers and Repacks` | "Do Not Prefer" | the scores above decide it |
| Recycle bin | `.recycle` on the media disk, 14 days | a bad replacement can be taken back. It lies outside the libraries, so no app shows it |
| Hard links | not possible | downloads and library are two file systems, so each import is a copy |
| Jellyfin | told at each import, new name and deletion | a new episode shows at once |
| Import lists, tags, waiting time before a download | none | not needed |

Each source comes from [Prowlarr](prowlarr.md), which also sets the order in which they count.

## Access

- Both apps ask for a login on every request, also inside the home network.
- **The list of allowed host names is empty.** With a login that is safe, and a name forgotten there would
  cut the apps off from each other. To fill it: Settings, General, "Allowed Hosts". It needs the name in
  the browser and the names the other containers use, `sonarr` and `radarr`.

## Setting it up again

On a new host the backup image brings everything back. Without it, in each app:

1. **Media Management:** root folder `/data/media/Series` or `/data/media/Movies`, renaming on, then the
   table above.
2. **Quality:** the guide's sizes for series or films.
3. **Custom Formats:** import the guide's files. Four are not among them: the original language, English,
   "neither English nor German", and "HDR or Dolby Vision" in the title.
4. **Profiles:** one profile as above, with its scores. In Radarr set its language to "Any", because the
   format decides about the language.
5. **Download Clients:** `qbittorrent`, port `8090`, category `tv-sonarr` or `radarr`.
6. **Connect:** Jellyfin at `jellyfin`, port `8096`, "Update Library" on, path `/data/media` to `/media`.
7. **Sources:** Prowlarr adds them by itself. In each one, set "Fail Downloads" to refuse executable and
   dangerous files.
