# YouTube Manager

YouTube Manager downloads videos, playlists and channels from YouTube and puts them into Jellyfin's
library Videos. It is a [project of its own](https://github.com/Ochsyp/youtube-manager), whose documents
explain the app. This page says how it is set up here.

- **Two containers share one database:** `youtube-manager` is the page, `youtube-worker` does the work.
  A third one, `bgutil-provider`, gives the worker the tokens that YouTube asks for.
- **Every setting stands in `docker-compose.yml`.** Only the list of videos and subscriptions is in the
  app. The nightly backup image holds it ([host.md](../host.md#the-backup-image)).

## The way of a video

```mermaid
flowchart TD
  S[A subscription, or an address you enter] --> D[Downloaded to the download disk]
  D --> M([Is the marker file on the media disk?])
  M -->|yes| F[Copied into the library]
  M -->|no| W[Waits, and the media check says so]
  W --> M
  F --> J[Jellyfin is told]
  F --> T[Tdarr converts it later]
```

1. The worker checks each subscription every 30 minutes. You can also enter an address on the page.
2. It downloads the video in the best quality YouTube offers.
3. It copies the video into the library, with a picture and a file that describes it. While the marker
   file is missing it copies nothing, and the video waits on the download disk.
4. It asks Jellyfin to look through its libraries.
5. [Tdarr](tdarr.md) finds the new file and converts it, to 1080p at most.

## The chosen settings

| Setting | Value | Why |
|---|---|---|
| Version | fixed, with its checksum | a new one can change the database, so it comes with a release of this stack ([releases.md](../releases.md#pinned-images)) |
| Marker file | `.library-mounted` in the folder Videos | without the media disk, videos would land on the system disk |
| Time to stop | 60 seconds | a large file can take longer than Docker's 10 seconds to copy |
| Subscriptions | "New videos only", and all are on | older ones are fetched only when someone asks for them |

What the program itself decides, such as how often it tries again, is in its
[own documents](https://github.com/Ochsyp/youtube-manager/blob/main/docs/deployment.md#retries-and-stops).

**It loads no subtitles.** Bazarr does not look after this library either.

## The library Videos

A single video becomes a film. A playlist or a channel becomes a series with one season. Jellyfin takes the
descriptions from the files beside the videos and asks no other site
([jellyfin.md](jellyfin.md#the-libraries)).

**The marker** proves that the media disk is there. How to make it is in
[setup.md](../setup.md#before-the-first-start). Nobody needs to touch it later. If it is gone although the
disk is there, make it again.

**The copies of the database** lie in `youtube-manager/data/backups`: one a day, the newest 7. The worker
writes it at 00:30 UTC, so before the nightly backup image.

## Access

- **The page asks for no login,** so the home network must be one you trust. It cannot be reached from the
  internet.
- **The list of allowed host names is filled,** by `YTM_ALLOWED_HOSTS` in `.env`. Any other name gets the
  answer 400.
- The three containers reach YouTube through Squid, which lets them ask only YouTube's and a few related
  hosts.

## Setting it up again

On a new host the backup image brings everything back. Without it:

1. Fill in `YTM_ALLOWED_HOSTS`, `JELLYFIN_URL` and `JELLYFIN_TOKEN` in `.env`. The token is a key made in
   Jellyfin.
2. Make the marker file.
3. Start the stack and add the subscriptions again. Videos in the library stay as they are.
