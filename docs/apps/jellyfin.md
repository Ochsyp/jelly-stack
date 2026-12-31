# Jellyfin

Jellyfin shows the library and plays it, at home and from outside. This page says how it learns of new
files, when it converts, who gets in, and why its plugins update themselves.

- **It runs as a normal user,** not as root ([setup.md](../setup.md#jellyfins-user)).
- **The settings live in its own files and database.** The nightly backup image holds them
  ([host.md](../host.md#the-backup-image)).

## How a new file shows up

```mermaid
flowchart TD
  A[Sonarr, Radarr, Bazarr<br>or YouTube Manager] -->|tell Jellyfin at once| J[Jellyfin looks at the folder]
  T[Its own scan] --> J
  J --> D[Data and pictures from the internet]
  D --> H[It shows on the home page]
  H --> P([Can the device play it as it is?])
  P -->|yes| S[Sent as it is]
  P -->|no| C[Converted while someone watches]
```

1. The app that adds a file tells Jellyfin at once.
2. Jellyfin also looks through all libraries by itself, twice a day.
3. It fetches the description and the pictures. For a YouTube video it takes the files beside it.
4. The title shows up on the home page.
5. The device asks for it. [Tdarr](tdarr.md) has made a form that nearly every device plays as it is.
6. Otherwise Jellyfin converts it while someone watches.

## The libraries

| Setting | Movies | Series | Videos |
|---|---|---|---|
| Description and pictures from | TheMovieDb, TheTVDB | the same | the files that [YouTube Manager](youtube.md) writes |
| Writes the description beside the film (`.nfo`) | yes | yes | no, it is there already |
| Groups films of one series into a collection | yes | - | yes |

A fourth one, Collections, holds those groups. The same for all three:

| Setting | Value | Why |
|---|---|---|
| Watch the folders all the time | off | the apps tell Jellyfin themselves |
| Search for subtitles | off, no language is chosen | [Bazarr](bazarr.md) does that, and it knows the release |
| Preview pictures and chapter pictures | off | each file would cost the processor extra work |
| Measure the loudness | on | the app's default |

## Playing

| Setting | Value | Why |
|---|---|---|
| Conversion | by the processor, without help from a graphics chip | the host has none that encodes. So the fewer films need it, the better |
| Converts to HEVC or AV1 | no | H.264 costs the processor less, and every device plays it |
| Goes on where you stopped | from 5 to 90 percent of a film | the app's default |

**The quality is a choice in each player,** not on the server. Some TV apps ask for only 1.5 Mbit/s until
someone sets it, and then every film is converted and looks poor. In the TV's app, open the settings,
Playback, Video Quality. Set both qualities, for the home network and the internet, to 20 Mbps, and save.

## Who gets in

| Setting | Value | Why |
|---|---|---|
| Quick Connect | off | a login by a short code is one way in more |
| Old kinds of login for apps | off | the app's default |
| Lock after wrong passwords | after 10, except for the administrator | nobody can guess on without end, and nobody can lock the administrator out |
| Names on the login page | hidden, for every account | the page can be reached from outside |
| Delete media, change collections, change subtitles | no account may do it | deleting is left to Sonarr and Radarr |
| Open a port in the router (UPnP) | off | the tunnel is the only way in |
| "Allow remote connections" | off | see below |
| Known proxies | none | see below |

**Visitors from outside get in although remote connections are off.** They come through the tunnel or
nginx, and Jellyfin sees only those two. So everyone counts as a device at home. Whoever enters known
proxies must allow remote connections too, or visitors from outside are locked out.

Jellyfin has no list of allowed host names. nginx and the tunnel pass on only their own names
([architecture.md](../architecture.md#the-way-in)).

## The certificate

nginx and Jellyfin use the same certificate. It signs itself, was made by hand and **ends on 22 January
2036. Nothing renews it.** Grafana warns 14 days before. Then:

1. Make a new certificate and key for the names of Jellyfin and Seerr.
2. Put them into `nginx/certs/`, as [setup.md](../setup.md#before-the-first-start) says.
3. Pack both into a `.p12` file with a password, and put it into `jellyfin/jellyfin-cert/`, owned by
   Jellyfin's user.
4. In Jellyfin, Dashboard, Networking: enter the file's path below `/certs` and its password.
5. Restart Jellyfin and nginx.

"Require HTTPS" is off, because Seerr uses the plain port inside the stack
([setup.md](../setup.md#seerrs-way-to-jellyfin)).

## The plugins

| For | Plugins |
|---|---|
| Descriptions and pictures | TheTVDB, Artwork, TMDb Box Sets, Theme Songs |
| Skipping intros and credits | Intro Skipper, Chapter Segments Provider |
| The home page and the menus | Home Screen Sections, Editor's Choice, Plugin Pages, Jellyfin Tweaks |
| Requests | Jellyfin Enhanced |
| Upkeep | Session Cleaner, Jellysleep, File Transformation, JavaScript Injector |

**All 15 update themselves,** at each start and once a day. Jellyfin itself is updated at night, and some
plugins are built for exactly one version of it. Without their own update they could stop working after
Jellyfin's. The price is that a bad update of a plugin arrives by itself too.

They come from 6 sources. Each stands in Jellyfin's dashboard under Plugins. A source that no plugin needs
any more is removed there, because every source may offer programs that run inside Jellyfin.

Chosen in them:

| Plugin | Setting | Value |
|---|---|---|
| Jellyfin Enhanced | after 20 minutes of a film that belongs to a series of films | requests the next film, if it is out |
| Jellyfin Enhanced | 2 episodes before the end of a season | requests the next season |
| Jellyfin Enhanced | new item in the library | asks Seerr to look at once |
| Jellyfin Enhanced | gives every account of Jellyfin one in Seerr | yes |
| Jellyfin Enhanced | sending usage data | off |
| Jellyfin Tweaks | remembers the chosen sound and subtitles | for every account |
| TMDb, which comes with Jellyfin | shows missing and future episodes | yes, without specials |
| Home Screen Sections | own order of the home page for each account | no, it is the same for all |
| Session Cleaner | forgets a device | after 30 days |
| TMDb Box Sets | makes a collection | from 2 films on |
| Theme Songs | address for theme songs | empty ([README](../../README.md#services)) |

**If Seerr ever gets a new key,** enter it in the settings of Home Screen Sections and Jellyfin Enhanced.
Until then the rows "Discover Movies" and "Discover TV Shows" stay empty.

**The look** is a theme of three style sheets, under Dashboard, Branding. Each visitor's browser loads them
from an outside server.

A download can start without a click, from the requests of Jellyfin Enhanced. They go through
[Seerr](seerr.md) and use its profiles.

## Setting it up again

On a new host the backup image brings everything back. Without it:

1. **Owner and certificate:** as [setup.md](../setup.md#before-the-first-start) says. Then the first start
   asks for the administrator.
2. **Libraries:** `/media/Movies`, `/media/Series` and `/media/Videos`, with the values above.
3. **Networking:** the certificate, "Require HTTPS" off, remote connections off.
4. **Plugins:** each one's source under Dashboard, Plugins, then the plugin and the values above. Squid
   must know the source's host.
5. **Keys:** one for each app that talks to Jellyfin: Seerr, Sonarr, Radarr, Bazarr, and YouTube Manager
   (`JELLYFIN_TOKEN` in `.env`).
