# Secrets and files only the host has

The repository names no domain, site, key or password. This page lists what you create on the host
instead. It also says how Tdarr's login is set up, how Seerr reaches Jellyfin, and how Jellyfin
stops running as root. git ignores all of it.

## The files to fill in

Copy each `.example` to the name in the table, and fill in the real values before
`docker compose up`. Each example explains its own values.

| File | What it holds | While it is missing |
|---|---|---|
| `.env` | tunnel token, Jellyfin API key, Pi-hole password, Discord webhook, host names and paths. `root:root` with mode `0600`, which the alert path watchdog checks | Compose refuses to start without `GRAFANA_HOST`, `JELLYFIN_USER` or `YTM_ALLOWED_HOSTS` |
| `cloudflared/config.yml` | the tunnel and its public hostnames | Compose refuses to start cloudflared |
| `prometheus/targets/blackbox-internal-lan.yml`, `blackbox-external.yml` | the addresses the probes ask | Compose refuses to start Prometheus |
| `squid/blackbox_targets.txt` | the hostnames the external probes may reach | Compose refuses to start Squid |
| `squid/subtitle_domains.txt`, `squid/torrent_domains.txt` | the subtitle and indexer sites Squid lets the apps reach | Squid does not start |

## Before the first start

These have no `.example`, and must exist before the first `docker compose up` too:

- **`nginx/certs/jellyfin.crt` and `jellyfin.key`:** the TLS certificate for Jellyfin's and Seerr's
  names. nginx does not start without them, so no page answers.
- **`cloudflared/CREDENTIALS.json`:** the tunnel's credentials. While the file is missing, Docker
  makes a folder in its place.
- **`/mnt/jellyfin-config`, owned by Jellyfin's user.** While it belongs to root, Jellyfin cannot write
  its configuration and does not start. With the folder mounted, give it the UID and GID of
  `JELLYFIN_USER` ([Jellyfin's user](#jellyfins-user)):

  ```bash
  sudo chown UID:GID /mnt/jellyfin-config
  ```

- **The folder for the backup image,** which holds every secret below. While it is missing, Docker
  creates it with mode `0755`, so that every user on the host can list it. With the media disk
  mounted, make it readable for root only:

  ```bash
  sudo install -d -o root -g root -m 0700 /mnt/media/.image-backup
  ```

- **The marker on the media disk.** youtube-worker files a video only while this file is there, so
  nothing lands on the system disk when the media disk is missing. Make it with the disk mounted. While
  it is missing, no release installs:

  ```bash
  mountpoint /mnt/media && sudo install -D -m 0644 /dev/null /mnt/media/Videos/.library-mounted
  ```

- **The folders four services write to,** each owned by the user its service runs as. Docker creates
  a missing folder as root, and these services do not start when they cannot write. Put the values
  of `.env` in place of `PUID` and `PGID`; the other numbers are fixed in the images:

  ```bash
  cd /srv/jelly-stack
  sudo install -d -o PUID -g PGID loki/data
  sudo install -d -o 65534 -g 65534 prometheus/data
  sudo install -d -o 1000 -g 1000 seerr/config seerr/data
  sudo chown 472:0 grafana
  ```

- **`prowlarr/Definitions`, owned by the user behind `PUID`.** Compose mounts two files of this
  repository below it, and Docker would make the missing folder as root. Prowlarr would start, but
  could not store the sources it downloads:

  ```bash
  sudo install -d -o PUID -g PGID /srv/jelly-stack/prowlarr/Definitions
  ```

**When the first start fails with `Pool overlaps`,** Docker has given the network `monitoring` the
range of `proxy_lan`, because only the others have a range of their own. In `/srv/jelly-stack`:

1. `sudo docker compose down` removes the networks and containers made so far.
2. `sudo docker compose up --no-start qbittorrent` makes `proxy_lan` first.
3. `sudo docker compose up -d` starts everything.

## The other secrets

Beside `.env`, the tunnel's credentials and nginx's certificate:

- `jellyfin/jellyfin-cert/`: Jellyfin's own TLS certificate and key.
- Each app's own configuration and database: Jackett, Tdarr, Seerr, qBittorrent, the *arr apps
  (Radarr, Sonarr, Bazarr, Prowlarr), Pi-hole and Grafana.
- `/mnt/media/.image-backup/`: image-backup's image of the system disk and its weekly copies, which
  hold all of the above. Only root can open the folder;
  [host.md](host.md#who-can-reach-the-image) says which containers can still reach it.

## Torrent sources with a JSON interface

Prowlarr reads most sites' pages, and some sites check for a real browser first. `indexer-definitions/`
adds two kinds of source to Prowlarr that ask an open JSON interface instead, without FlareSolverr:

- **JSON by IMDb id:** a source of series. It finds a show by its IMDb id and also gives its newest
  entries.
- **JSON by source:** a search engine that holds the entries of many sites. Each source in Prowlarr is
  one of these sites.

The files name no site. To add one:

1. Put the interface's host in `squid/torrent_domains.txt` and restart Squid, as that file explains.
2. In Prowlarr, "Add Indexer", pick one of the two. Take out the tick "Enable", because the address is
   still a placeholder. For "JSON by source", enter the site's name as the interface writes it. Save.
3. Set the address with the name you gave the source. Prowlarr offers no field for it. It asks the
   source once and prints `NAME: on`, or the reason why not:

   ```bash
   sudo docker exec -i prowlarr bash -s -- 'NAME' 'https://ADDRESS/' <<'EOF'
   api=http://127.0.0.1:9696/api/v1/indexer
   key="X-Api-Key: $(sed -n 's|.*<ApiKey>\(.*\)</ApiKey>.*|\1|p' /config/config.xml)"
   ask() { curl -sS --noproxy '*' -H @<(echo "$key") -H 'Content-Type: application/json' "$@"; }
   source="$(ask "$api" | jq --arg name "$1" --arg address "$2" '.[] | select(.name == $name) |
     (.fields[] | select(.name == "baseUrl")).value = $address | .enable = true')"
   [[ -n "$source" ]] || { echo "no source is called $1"; exit 1; }
   ask -X PUT --data-binary @- "$api/$(jq .id <<< "$source")" <<< "$source" | jq -r '
     if type == "array" then .[].errorMessage elif .enable then "\(.name): on" else .message end'
   EOF
   ```

4. In Sonarr and Radarr, open the new source and set "Fail Downloads" to refuse executable and
   dangerous files, as for every public source.

A source that has its address keeps it through updates of the stack. The mount lies over
`prowlarr/Definitions/Custom`, so Prowlarr does not see a file there: a definition of your own goes
into `indexer-definitions/`, and git leaves it alone.

## Tdarr's login

The login and the node's key are set in `tdarr/configs/`, not in `docker-compose.yml`. On a new
host, copy `Tdarr_Server_Config.json` and `Tdarr_Node_Config.json` from `examples/tdarr/` there before
Tdarr's first start, owned by the user behind `PUID` and with mode `0600`. Fill in the empty values:

- `seededAdminPassword` in `Tdarr_Server_Config.json`: the password for the user `admin`. Tdarr
  creates that account at its start and clears the entry. If Tdarr has any account already, it
  ignores the entry: delete it by hand and sign in with the old password. While the entry is empty,
  the key below is the new admin's password too; with neither, the first visitor creates the account.
- `seededApiKey` in the same file and `apiKey` in `Tdarr_Node_Config.json`: one key for both,
  which `echo "tapi_$(openssl rand -hex 24)"` makes.

On a host where Tdarr already runs without a login:

1. Stop `tdarr` and `tdarr-node`.
2. Set `auth` to `true` and the same values in its two files, then start both containers. If
   `authSecretKey` is a row of `X`, delete that line: it signs the logins, and Tdarr makes its own.
3. A restart can change their addresses, which Squid reads only at its start. So run
   `sudo docker restart squid`, then `sudo /srv/jelly-stack/host/update-firewall.sh`, which records
   them.

To check it, ask without a login. This prints `401`, and the page shows the node after you sign in:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://tdarr.<LAN domain>/api/v2/get-nodes
```

## Seerr's way to Jellyfin

Seerr checks every certificate, and Jellyfin's is not made for the name `jellyfin`. So Seerr reaches it
by its plain port, inside a network without a way out. Seerr keeps the address in its own settings.
Take the steps in this order:

1. In Jellyfin, Dashboard, Networking: take the tick out of "Require HTTPS" and restart Jellyfin.
   This then prints `200`; with `307` the tick is still in force:

   ```bash
   sudo docker exec seerr node -e "
     fetch('http://jellyfin:8096/System/Info/Public', {redirect: 'manual'})
       .then(r => console.log(r.status))"
   ```

2. In Seerr, Settings, Jellyfin: take the tick out of "Use SSL", enter `jellyfin` and port `8096`,
   and save. This then prints `false jellyfin 8096`:

   ```bash
   sudo docker exec seerr node -e "
     const j = require('/app/config/settings.json').jellyfin;
     console.log(j.useSsl, j.ip, j.port)"
   ```

Visitors still reach Jellyfin over HTTPS only: nginx and the tunnel use its other port, and `8096`
is not published.

## Jellyfin's user

`JELLYFIN_USER` in `.env` says who Jellyfin runs as. As a normal user, a hole in Jellyfin or a plugin
gets only that user's rights; as root it could write the whole media disk. Take `PUID` and `PGID` as
UID and GID. That user must be able to:

- read the media;
- read the one certificate file that Jellyfin's network settings name, in `jellyfin/jellyfin-cert/`.
  A loose key beside it stays root's, because Jellyfin does not use it;
- write the library folders, if Jellyfin saves subtitles or deletes films there.

**On a new host,** give the empty folder that owner
([Before the first start](#before-the-first-start)).

**On a host where Jellyfin already ran as root.** It is away for about a minute, at step 3:

1. Set `JELLYFIN_USER=UID:GID` in `.env`.
2. `sudo docker exec -u 0 jellyfin chown -R UID:GID /config /cache` prints nothing. Jellyfin runs on
   meanwhile.
3. At once, in `/srv/jelly-stack`: `sudo docker compose up -d jellyfin`.
4. `sudo docker exec -u 0 jellyfin find /config /cache ! -user UID` prints nothing. A file it names was
   written by root during step 2: repeat step 2, then `sudo docker restart jellyfin`.
5. `sudo docker exec jellyfin id -u` prints UID. Sign in, play a film, and play one that Jellyfin
   must convert.

**The way back:** set `JELLYFIN_USER=0:0`, which is root, then step 3. Root reads and writes every
file, so no owner changes back. To leave root again, start at step 1.
