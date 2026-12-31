# Bazarr

Bazarr fetches subtitles for every series and film that Sonarr and Radarr know. This page says when a
subtitle is good enough, and how it is fitted to the sound.

- **Two languages:** English and German, for every title.
- **It writes `.srt` files beside the video.** Jellyfin shows them there.
- **No subtitle site is named here.** Bazarr shows them under "Settings", "Providers".
- **The settings live in its own files.** The nightly backup image holds them
  ([host.md](../host.md#the-backup-image)).

## How a subtitle is chosen

```mermaid
flowchart TD
  A[A language is missing] --> B([Track inside the film?])
  B -->|yes| G[Written as a file, Jellyfin is told]
  B -->|no| C[Asks the sites]
  C --> D([Which score has the best answer?])
  D -->|too low| W[Tries again later]
  D -->|high enough| F[Fitted to the sound]
  D -->|very high| G
  F --> G
```

1. Bazarr learns of a new file from Sonarr or Radarr. It looks for subtitles in its next run, not at once.
2. A text track inside the film counts as a source of its own. It fits best, because it belongs to the
   film.
3. Otherwise Bazarr asks the sites. Each answer gets a score: how well it matches the release.
4. Below 90 of 100 for an episode, or 80 for a film, it is refused.
5. From 96 for an episode, or 86 for a film, it is taken as it is. Below that, Bazarr moves it until it
   fits the sound.
6. Bazarr tells Jellyfin at once.

## The chosen settings

| Setting | Value | Why |
|---|---|---|
| Lowest score, episodes and films | 90 and 80 | the [TRaSH guide](https://trash-guides.info/)'s values. A lower one brings files for other versions |
| Fit to the sound below | 96 and 86 | the guide's values. A file with a higher score was made for this very release |
| Correct the speed while fitting | on, only between the usual speeds | some files are made for 25 pictures a second, the film for 24 |
| Search for missing ones | every 6 hours | the app's default |
| "Defer searching", for Sonarr and for Radarr | on | a new file waits for the next of these runs. That gives Tdarr time to convert it first |
| Search less often for old gaps | after 3 weeks only once a week | the sites limit the requests of a day |
| Look for a better file | every 12 hours, for 7 days | the app's default |
| Count tracks inside the film as done | off | Bazarr writes them as a file, so that every film has the same form |
| Clean-up of the text | styles, emoji and notes for the deaf are removed | easier to read |
| Sites | 5, and the tracks inside the film | |

## Machine-made subtitles

Many old episodes have no German file at any site. So the sites that mark machine-made files may deliver
them too.

- **They stay for good.** The choice was a poor translation or none.
- **Bazarr cannot prefer files made by people,** and it does not mark the others.
- A better file replaces one only in the first 7 days.

To switch it off: "Settings", "Providers", then in each site the options for AI and machine translation.

## Files that do not fit

Fitting moves the whole file by one amount, or changes its speed. It cannot repair a file made for a
version with other breaks. The [subtitle check](../host.md#the-subtitle-check) finds those at night and
lists them.

## Access

- Bazarr asks for a login.
- **Its trusted proxy is the stack's own network.** Every visitor comes through nginx. Without this
  setting, one wrong password would count against everybody.
- **The list of allowed host names is filled.** A request with any other name is refused. It holds the
  name in the browser and the container's name, `bazarr`. To change it: Settings, General,
  "Allowed hosts".

## Setting it up again

On a new host the backup image brings everything back. Without it:

1. **Languages:** one profile with English and German, as the default for series and films.
2. **Sonarr and Radarr:** at `sonarr`, port `8989`, and `radarr`, port `7878`, each with its key. The paths
   are the same in all three, so no path mapping.
3. **Providers:** the sites with their accounts, and "Embedded Subtitles". Put each site's host into
   `squid/subtitle_domains.txt`; that file explains how.
4. **Subtitles:** the values of the table above.
5. **Jellyfin:** at `http://jellyfin:8096` with a key of its own, and both libraries.
