# The apps

This page says which app does what between a request and the finished film. Each app's own page says how
it is set up, and why.

```mermaid
flowchart TD
  U[Someone asks for a title] --> S[Seerr]
  S --> A[Sonarr or Radarr]
  A <--> P[Prowlarr asks the sources]
  A --> Q[qBittorrent downloads]
  Q --> L[Copied into the library]
  L --> B[Bazarr adds subtitles]
  L --> T[Tdarr converts the file]
  L --> J[Jellyfin shows it]
  B --> J
  T --> J
```

1. Someone asks for a series or a film in Seerr.
2. Seerr hands a series to Sonarr, a film to Radarr.
3. That app asks the sources through Prowlarr and picks the best release.
4. qBittorrent downloads it.
5. The app gives the file its name, copies it into the library and tells Jellyfin.
6. Bazarr adds English and German subtitles.
7. Tdarr converts the file, so that every device plays it without conversion.

New episodes of a series that is known take the same way from step 3 on, without a request. YouTube Manager
puts its videos into the library by itself; Tdarr and Jellyfin treat them like the others.

## The pages

| App | What it does | Its page |
|---|---|---|
| Sonarr, Radarr | choose releases of series and films, and keep the library in order | [sonarr-radarr.md](apps/sonarr-radarr.md) |
| Prowlarr | knows the sources, and asks them for the two | [prowlarr.md](apps/prowlarr.md) |
| qBittorrent, Jackett | download; search by hand | [qbittorrent.md](apps/qbittorrent.md) |
| Bazarr | subtitles | [bazarr.md](apps/bazarr.md) |
| Tdarr | converts every file into one form | [tdarr.md](apps/tdarr.md), and its flow in [tdarr-flow.md](apps/tdarr-flow.md) |
| Jellyfin | shows the library and plays it | [jellyfin.md](apps/jellyfin.md) |
| Seerr | takes requests | [seerr.md](apps/seerr.md) |
| YouTube Manager | downloads videos and channels from YouTube | [youtube.md](apps/youtube.md) |
| Pi-hole | answers names, and blocks advertising | [pihole.md](apps/pihole.md) |
| Grafana, Discord | show how all is, and say when something needs a person | [grafana.md](apps/grafana.md) |

Squid, nginx, the tunnel and the firewall are in [architecture.md](architecture.md).

## Where a setting lives

| Settings | Where | How to change them |
|---|---|---|
| Image, folders, network, memory | `docker-compose.yml` | a pull request |
| Profiles, limits, languages and the like | the app's own files on the host | the app's page in the browser |
| Keys, passwords, accounts, names of sources | the app's own files on the host | the same. The pages here only say that they exist |

The nightly [backup image](host.md#the-backup-image) holds everything on the host. Every app's page ends
with the steps for a host without one.

## Keeping the pages true

`host/app-settings.json` lists the settings that the pages name, with their values:

- **On every pull request** a check compares the list with the pages.
- **Before a release** the script compares the list with the apps, on the host:

  ```bash
  sudo /srv/jelly-stack/host/app-settings.py
  ```

It changes nothing and asks no app. It shows only settings on the list, so never a key, an account or
the name of a source. Three things it does not compare:

- which release groups a format or a rule of Sonarr and Radarr holds;
- what Tdarr's flow does with a file;
- what stands in `docker-compose.yml` or in Grafana's files, because the host takes it from there.

Where an app and its page differ, correct the one that is wrong. A change to a page
needs the same change in the list.
