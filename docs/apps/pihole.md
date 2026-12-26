# Pi-hole

Pi-hole answers the names for the whole home network, and refuses those of advertising and tracking. It
also gives the stack's pages their names. This page says what it blocks, whom it asks, and where each
setting is changed.

- **While Pi-hole is down, nothing at home finds a name,** so the internet seems dead.
- **Some settings stand in `docker-compose.yml`,** the others in Pi-hole's own files. The nightly backup
  image holds those ([host.md](../host.md#the-backup-image)).

## The way of a question

```mermaid
flowchart TD
  D[A device asks for a name] --> O([One of the stack's own names?])
  O -->|yes| H[The host's address]
  O -->|no| B([On a list or in a rule?])
  B -->|blocked| N[An empty address]
  B -->|allowed| C([Answered a short time ago?])
  C -->|yes| K[The kept answer]
  C -->|no| U[Asks Cloudflare and checks the signature]
```

1. A device asks for a name.
2. The names of the stack's own pages lead to the host.
3. A name on a list or in a blocking rule gets an empty address. A rule that allows a name wins over the
   lists.
4. For any other name Pi-hole gives the answer it still has, or asks Cloudflare.

## What it blocks

| List | Names, about | Why |
|---|---|---|
| [HaGeZi Multi](https://github.com/hagezi/dns-blocklists) | 178,000 | the main list: advertising, tracking and fraud |
| [StevenBlack](https://github.com/StevenBlack/hosts) | 92,000 | a second, older collection |
| [OISD small](https://oisd.nl/) | 70,000 | made to break no pages |

- Many names stand on more than one list. Together they are about 280,000.
- Pi-hole loads the lists again every Sunday night.
- **There are also rules of our own and a second group of devices.** They are not listed here; Pi-hole's
  page shows them.

## Settings in the repository

These stand in `docker-compose.yml`. Pi-hole's page shows them, but cannot change them:

| Setting | Value | Pi-hole's default | Why |
|---|---|---|---|
| Upstream servers | `1.1.1.1` and `1.0.0.1`, Cloudflare's | none | a rebuilt Pi-hole must find names at once |
| DNSSEC | on | off | a forged answer is refused, where the name's owner signs it |
| Answers devices of | every network | its own only | in Docker, every question seems to come from another network |
| Query log goes back | 30 days | 91 days | enough to look something up. It also holds who opened what |
| Warns about a high load | off | on | Tdarr's work looks like overload, while names are answered as fast as ever |
| Password of the page | from `.env` | - | |

## Settings on Pi-hole's page

| Setting | Value |
|---|---|
| Blocking | on. Grafana warns when it has been off for a minute |
| What the log shows | everything, with names and devices |
| Questions of one device | at most 1000 a minute, the default |
| Addresses for devices (DHCP) | off, the router gives them |
| Names of the stack's pages | under Settings, Local DNS Records |

## Access

- The page asks for a password. Its name at home is `dns`, and it cannot be reached from the internet.
- Pi-hole asks its upstream servers directly, not through Squid. The firewall lets it out only for that
  ([architecture.md](../architecture.md#the-way-out)).

## Setting it up again

On a new host the backup image brings everything back. Without it:

1. Start the stack. The upstream servers and the other values of the first table are there already.
2. Add the lists under Lists, and load them with Tools, Update Gravity.
3. Point each page's name at the host, and let the devices use Pi-hole
   ([README](../../README.md#get-it)).
4. The own rules and the group are gone. Make the ones you miss again.
