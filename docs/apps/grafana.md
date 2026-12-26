# Grafana and Discord

Grafana shows how the host and the apps are, and writes to Discord when something needs a person. This page
says where its parts come from, how to change one, and who else writes to that channel.
[alerts.md](../alerts.md) says which alerts there are and what to do about them.

- **Nearly everything comes from this repository:** the sources, the pages, the alerts and the way to
  Discord. A change on Grafana's own page would not last.
- **Only the accounts and each account's choices live in Grafana's database.** The nightly backup image
  holds it ([host.md](../host.md#the-backup-image)).

## The way of a message

```mermaid
flowchart TD
  E[Exporters measure the host and the apps] --> P[Prometheus keeps the numbers]
  L[Alloy collects every log] --> K[Loki keeps the lines]
  P --> G[Grafana asks both once a minute]
  K --> G
  G --> R([Is a rule broken for long enough?])
  R -->|yes| Q([Nightly maintenance?])
  Q -->|no| D[Message in Discord]
  Q -->|yes, for most rules| W[Waits until it is over]
```

1. Prometheus keeps numbers, Loki keeps log lines, each for 30 days.
2. Grafana asks both once a minute.
3. Each rule has its own time. What ends sooner causes no message.
4. During the nightly maintenance most rules send nothing
   ([alerts.md](../alerts.md#quiet-during-maintenance)).
5. The message goes to Discord through Squid.

## Where each part comes from

| Part | File below `grafana/provisioning/` | Takes effect |
|---|---|---|
| Sources: Prometheus and Loki | `datasources/` | at Grafana's next start |
| The start page and the page of logs | `dashboards/jelly-stack/` | within half a minute |
| Five pages by others | `dashboards/community/`, loaded by `scripts/fetch-community-dashboards.sh` | the same |
| The rules | `alerting/rules.yaml` | at the next start |
| What a message says, and where it goes | `alerting/contactpoints.yaml`, `alerting/policies.yaml` | the same |
| The quiet times | `alerting/mutetimes.yaml` | the same |

**To change a page:** change it in Grafana, export it as JSON, and put that file into the repository. To
change a rule, edit the file. Both reach the host with the next release.

## Chosen settings

| Setting | Value | Why |
|---|---|---|
| History of the alerts | in Loki | Grafana's own database loses entries when many come at once |
| Usage reports to Grafana's makers | off | Squid would refuse them anyway |
| Log | no line for each request and each question of a rule | those lines would fill Loki |

They stand in `docker-compose.yml`, beside Grafana's own address.

## Who writes to Discord

All messages go to one channel. Three senders write there:

| Sender | What it sends | With `@here` | Where it is set |
|---|---|---|---|
| Grafana | alerts, the daily check, the daily line about the media | for a critical alert | the files above; the address in `.env` |
| Seerr | failed requests and reported problems | never | in Seerr itself ([seerr.md](seerr.md#the-messages-in-discord)) |
| The host's own check | Grafana, Prometheus or Loki does not answer, or Grafana cannot send | yes | `host/alert-path-watchdog.sh`; the address in `.env` |

- **The third one asks nobody else.** It goes past Grafana and Squid, so it still works when they are down.
- **When the channel's address changes,** change it in `.env` and in Seerr, then recreate Grafana. The tests
  are in [alerts.md](../alerts.md#testing-grafanas-way-to-discord).
- **If the whole host is off,** none of them can write. Then the daily check is missing.
- No other app writes to Discord. Sonarr, Radarr, Tdarr and the others are watched by the
  [media check](../host.md#the-media-check).

## Access

- Grafana asks for a login. Only the home network reaches it.
- It has no list of allowed host names. nginx passes on only Grafana's own name.

## Setting it up again

1. Everything but the accounts is there at the first start, when `.env` holds the channel's address and
   `GRAFANA_HOST`.
2. Load the five pages by others with their script.
3. Sign in as `admin` with the password `admin`. Grafana asks for a new one.
4. Choose "Jelly Stack - Home" as the start page: Administration, Default preferences.
