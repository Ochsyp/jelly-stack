# Seerr

Seerr is the page where people ask for a series or a film. It knows what the library holds, and hands a
request to Sonarr or Radarr. This page says who may ask, what a request starts, and which messages come.

- **It can be reached from outside,** through the tunnel, like Jellyfin.
- **The settings live in its own file and database.** The nightly backup image holds them
  ([host.md](../host.md#the-backup-image)).

## The way of a request

```mermaid
flowchart TD
  U[Someone asks for a title] --> P([May this account ask without approval?])
  E[Jellyfin Enhanced asks] --> P
  P -->|yes| H[Handed to Sonarr or Radarr]
  P -->|no| W[Waits on Seerr's page]
  W -->|approved| H
  H --> S[That app searches at once]
  S --> A[Seerr shows it as available when Jellyfin has it]
```

1. Someone asks for a title. The plugin Jellyfin Enhanced asks too, for the next film or season
   ([jellyfin.md](jellyfin.md#the-plugins)).
2. A new account may ask without approval. An older account can have rights of its own. Its request then
   waits until the administrator approves it.
3. Seerr hands a series to Sonarr, a film to Radarr, with the profile below.
4. That app searches at once ([How a release is chosen](sonarr-radarr.md#how-a-release-is-chosen)).
5. Seerr learns from Jellyfin that the title is there.

## The chosen settings

| Setting | Value | App's default | Why |
|---|---|---|---|
| Login | with the Jellyfin account only | both | one password for each person, not two |
| New accounts | may log in, ask, and need no approval | ask with approval | every account comes from Jellyfin, so the owner knows the person |
| Requests in a time | no limit | no limit | |
| A part of a series | may be asked for | the same | |
| Specials | may be asked for | no | |
| Profile for films | `HD Bluray + WEB` | - | the one profile in use in Radarr |
| Profile for series, anime too | `WEB-DL (1080p)` | - | the one in use in Sonarr |
| Folders | `/data/media/Movies` and `/data/media/Series` | - | the two libraries |
| A film counts as out | when it is released to buy or stream | the same | before that, only cinema recordings exist |
| Looks for new titles in Jellyfin | every 60 minutes | every 5 | Jellyfin Enhanced tells Seerr of a new item at once |
| Compares everything with Jellyfin | every 8 hours | once a day | |
| Libraries it looks at | Movies and Series | - | nobody asks for a YouTube video here |

## The messages in Discord

Seerr sends only two kinds: **a request that failed,** and **a reported problem.** It mentions the person
in Discord if their account in Seerr names one. All other ways to send messages are off.

No message says that a request waits for approval. Look at Seerr's page for that.

The channel's address stands in Seerr's own settings, not in `.env`. When it changes, change both
([grafana.md](grafana.md#who-writes-to-discord)).

## Access

- **Outside comes in** only through the tunnel, and at home through nginx.
- **Seerr trusts the proxy** in front of it, so its log shows the visitor's address.
- **Its own way out** is Squid, set in Seerr under Settings, Network. Seerr does not read the proxy from
  `docker-compose.yml`.
- **Jellyfin** is reached at its plain port inside the stack
  ([setup.md](../setup.md#seerrs-way-to-jellyfin)).
- It has no list of allowed host names.

## Setting it up again

On a new host the backup image brings everything back. Without it:

1. Open the page, choose Jellyfin, and sign in with its administrator. Use the address `jellyfin` and port
   `8096`, without SSL.
2. **Network:** the proxy `squid`, port `3128`, and "Trust Proxy".
3. **Services:** `radarr`, port `7878`, and `sonarr`, port `8989`, each with its key, and the profiles and
   folders above.
4. **Users:** the login and the rights of the table.
5. **Notifications:** Discord with the channel's address, and the two kinds of message.
