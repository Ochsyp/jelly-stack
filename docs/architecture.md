# Architecture

This page says how the 26 services are separated, how they reach the internet, and who can reach
them. The services and their area are in the [README](../README.md#services).

## The networks

| Docker network | Who is on it | A way out |
|---|---|---|
| `jelly_internal` | the apps, with Squid, nginx, cloudflared and blackbox-exporter | none (`internal: true`) |
| `monitoring` | the monitoring services, with Squid, nginx, cloudflared and Pi-hole | none (`internal: true`) |
| `proxy_lan` | Squid, nginx, cloudflared, Pi-hole, qBittorrent, blackbox-exporter, youtube-manager, its worker and its token provider | yes, the only bridge with a route out |

A service can be on more than one network.

```mermaid
flowchart LR
  I["Internet"] <--> CF["Cloudflare edge"]
  CF <--> T["cloudflared<br>(tunnel)"]
  T --> J["Jellyfin, Seerr"]
  L["Home network"] --> N["nginx"]
  N --> J
  N --> A["The other apps' pages,<br>Grafana, Pi-hole"]
  L --> P["Pi-hole (DNS)"]
  J --> S["Squid<br>(allowlist)"]
  A --> S
  S --> I
  Q["qBittorrent"] --> I
  P --> I
```

The picture as text:

1. From the internet, only Jellyfin and Seerr are reachable, through the Cloudflare tunnel.
2. From the home network, nginx serves every app's page, and Pi-hole answers DNS.
3. Out to the internet, the containers go through Squid, which lets only listed hosts pass. Three
   direct ways exist beside it, below.

## The way out

Everything is denied unless it is listed. Containers reach the internet only through Squid's
allowlist (`squid/squid.conf`), with three direct exceptions:

| Service | Where it may go directly |
|---|---|
| qBittorrent | to trackers and peers: any public address, any port. Other devices on the home network are blocked, services on the host itself are not |
| cloudflared | to the Cloudflare edge on 7844 |
| Pi-hole | to its upstream DNS on 53 |

**The firewall backs it up.** `host/update-firewall.sh` enforces this in `DOCKER-USER`, the IPv4
chain Docker keeps for the owner's own rules:

- Its rules are always the same ones. The four services that go out have fixed addresses in
  `docker-compose.yml`; every other container may reach only its own network.
- So the rules need no container to run, and they hold when one gets another address.
- They go in as one step. A run that fails or is stopped leaves the old rules or the new ones, never
  a mix.
- After a boot the chain is open until the first run, which comes right after Docker. When that run
  fails, the boot unit tries again every two minutes.

**Squid's addresses are another matter.** Squid reads the addresses of the containers that
`squid.conf` names only at its start. The script records them, and `squid-watchdog.sh` restarts Squid
within minutes when one has moved.

## The way in

**From the internet,** only through the tunnel. Jellyfin and Seerr are published through
Cloudflare. The LAN-facing ports bind every host interface and are not filtered by
`update-firewall.sh`, so this relies on the router not forwarding them.

**From the home network,** through nginx, for the `<service>.<LAN domain>` hosts:

- Only Jellyfin and Seerr use TLS. The other pages are plain HTTP, where any other name or the bare
  address gets no answer.
- nginx matches each host as `<service>.*`, so it needs no domain in the repository.
- youtube-manager has no authentication, so the LAN must be a trusted network. Tdarr asks for a
  login ([setup.md](setup.md#tdarrs-login)).

## Monitoring

| Step | Who does it |
|---|---|
| Measures | Prometheus scrapes the exporters and the blackbox probes, which ask each page by its name, as a visitor does, and its container directly |
| Collects logs | Alloy ships every container and host-script log to Loki |
| Shows and warns | Grafana provisions the dashboards and alert rules, which notify Discord ([alerts.md](alerts.md)) |

Alloy normalises the level for the host scripts and most containers; the rest fall back to Loki's
own level detection.
