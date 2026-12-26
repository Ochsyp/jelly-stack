# Prowlarr

Prowlarr knows the torrent sites, here called sources. It hands them to Sonarr and Radarr, which search
through it and never ask a site themselves. This page says which kinds of source there are, and in which
order they count.

- **No source is named here.** Prowlarr shows them under "Indexers".
- **Everything is set once, in Prowlarr.** It writes each change into both apps by itself.
- **The settings live in its own database.** The nightly backup image holds them
  ([host.md](../host.md#the-backup-image)).

## The way of a search

```mermaid
flowchart TD
  S[Sonarr or Radarr] --> P[Prowlarr]
  P -->|one site checks for a browser| F[FlareSolverr]
  P -->|all others| Q[Squid]
  F --> Q
  Q --> I[The sites]
```

1. Sonarr or Radarr asks Prowlarr, for one title or for the newest entries.
2. Prowlarr asks the source in the source's own form.
3. One site checks for a real browser first. FlareSolverr opens that site in one.
4. All of it leaves through Squid, which lets only listed hosts pass.
5. Prowlarr gives the answers back in one form, and the app judges them
   ([How a release is chosen](sonarr-radarr.md#how-a-release-is-chosen)).

## The sources

Five public sources are on:

| Priority | Kind | Sonarr | Radarr | Newest entries |
|---|---|---|---|---|
| 10 | site behind a browser check, through FlareSolverr | yes | yes | no, searches only |
| 11 | comes with Prowlarr | yes | yes | yes |
| 11 | JSON by source | yes | yes | yes |
| 25 | comes with Prowlarr | yes | yes | yes |
| 25 | JSON by IMDb id | yes | no, it holds only series | yes |

- **A lower number counts first,** but only between releases that are otherwise equal. Quality and score
  come before it.
- **The first source is used for searches only.** Its browser check often fails. Asked for its newest
  entries all day, it would be paused most of the time, and then its searches would fail too.
- **The two JSON kinds are this repository's own**
  ([setup.md](../setup.md#torrent-sources-with-a-json-interface)). They need no browser, so they still
  work when the first source does not. Each is asked at most 1000 times a day, so that a fault cannot
  flood the site, and gets 30 seconds for an answer.
- **No private source.** Such sites ask for uploads, and the upload is off
  ([qbittorrent.md](qbittorrent.md#no-upload)).

**A source that fails is paused,** for longer after each failure, up to 24 hours. The steps are fixed in
the apps. The [media search](../host.md#the-media-search) tests paused sources and ends the pause.

## The chosen settings

| Setting | Value | Why |
|---|---|---|
| Sync to Sonarr and Radarr | "Full Sync" | a change made here reaches both apps |
| Tag `movies` | on four sources | Radarr gets only sources with this tag |
| Tag `flaresolverr` | on one source | only this one goes through FlareSolverr |
| Sync profile without "Enable RSS" | on the first source | searches only, see above |
| FlareSolverr, time limit | 60 seconds | the app's default |

## Access

- Prowlarr asks for a login on every request, also inside the home network.
- **The list of allowed host names is empty,** for the reason that holds in
  [Sonarr and Radarr](sonarr-radarr.md#access). To fill it: Settings, General, "Allowed Hosts". It needs
  the name in the browser and the container's name, `prowlarr`.

## Setting it up again

On a new host the backup image brings everything back. Without it:

1. Make the folder for the sources' definitions
   ([Before the first start](../setup.md#before-the-first-start)).
2. **Settings, Indexers:** add FlareSolverr at `http://flaresolverr:8191`, with the tag `flaresolverr`.
3. **Settings, Apps:** add Sonarr at `http://sonarr:8989` without a tag, and Radarr at
   `http://radarr:7878` with the tag `movies`. Both on "Full Sync".
4. Put each site's host into `squid/torrent_domains.txt`; that file explains how.
5. Add the sources with the priorities and tags above.
6. In Sonarr and Radarr, open each new source and set "Fail Downloads" to refuse executable and
   dangerous files. Prowlarr does not set it.

**When Radarr refuses a source** although its searches work, its newest entries may name no categories.
Radarr's test of it then always fails. Add it switched off, and switch it on through Radarr's interface
with `forceSave=true`, which skips the test.
