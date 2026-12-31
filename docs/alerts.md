# Alerts

Grafana sends every alert to one Discord channel, through the webhook in `.env`. This page says what
arrives there, when it stays quiet, how to test it, and what to do when nothing comes.

## What arrives

- A critical alert starts with `@here` while it fires, so the phone rings even when the channel
  notifies only for mentions. Its resolve message, warnings and the daily check carry no mention.
- The daily check, "Alerts work: daily check", posts one line every day at 07:00 UTC (08:00 CET,
  09:00 CEST). It shows that Prometheus, the rule evaluation and the send to Discord all work. No
  mute holds it, and it sends no resolve message.
- Errors in a container's log page only when they go on for 20 minutes, and a busy CPU after 30.
  Tdarr's share of the CPU does not count. A line at the level fatal or critical pages at once.
- "Something needs a hand" names what the hourly media check found, such as downloads that cannot be
  imported. It comes once, then once a day while it lasts ([host.md](host.md#the-media-check)).
- "Downloads are paused" comes once when a disk is nearly full, and its resolve message once when they
  go on ([host.md](host.md#the-download-guard)).
- "Media: daily line" comes every day at 08:00 host time: what is new, what is missing, the torrent
  sources, Tdarr, the free space and what needs a hand.
- The home dashboard shows all alerts that fire now, "Alert sends failed, 24 h" and "Last daily check
  sent". Below them stand the media numbers, the last backup and update, and the free space.
- The host checks the alert path itself every 5 minutes (`host/alert-path-watchdog.sh`) and
  posts straight to the webhook, past Grafana and Squid:
  - with `@here`, when Grafana, Prometheus or Loki has not answered for 20 minutes; Docker not
    answering counts as all three. It posts again every 6 hours while that lasts, then one
    all-clear without a mention;
  - with `@here`, when Grafana's failed sends have risen since its last check.
- Once a day while `.env` is not `root:root` with mode `600` or `400`, that check logs an
  `[ERROR]`, which pages. It never changes the mode.

## Quiet during maintenance

The availability, error-log, dropped-log, load and disk-I/O rules are muted during the nightly
windows:

- 02:55-04:30 for the image backup;
- 04:55-07:00 for the updates.

The backup, update, cron, disk-space, memory and certificate rules still page.

## Testing Grafana's way to Discord

1. In Grafana, open Alerting, Contact points, `discord`, and press Test.
2. Choose a custom alert with the label `severity` = `critical`: only that one carries `@here`.
3. The phone must ring.

A test send that fails shows its error there; the failed-sends panel does not count it.

## Testing the host's own way

```bash
sudo /srv/jelly-stack/host/alert-path-watchdog.sh --test-post
```

One line that starts with "TEST" and says "No alarm" comes to the channel, and the terminal says
`Test post sent to Discord.` That proves the host reaches Discord past Grafana and Squid.

- The line carries no `@here`, so it does not show that a real alarm rings the phone; Grafana's
  test send above shows that.
- A failed test says why on the terminal and pages nobody.

## No daily check came

If no daily check came by 10:00, look at "Last daily check sent" on the home dashboard:

1. **It names a time this morning:** the rule fired, so the send failed. A test
   send shows why; a webhook that was deleted or rotated answers 401 or 404.
2. **It names no time this morning:** the rule did not fire. Check that Grafana, Prometheus and Loki
   run, and the rule's state under Alerting, Alert rules.
3. **Grafana does not answer:** no alert can reach Discord until it runs again. The host's check
   posts that after 20 minutes; its log is `/var/log/alert-path-watchdog.log`.
