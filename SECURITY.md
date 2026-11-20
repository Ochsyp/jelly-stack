# Security policy

This is a single-maintainer repository.

## Reporting a problem

Report a vulnerability privately with **Report a vulnerability** on the repository's
Security tab, not in an issue. Never paste tokens, keys or logs that contain them into
issues, pull requests or commits.

## Secrets

- Live values exist only on the host: `.env`, the tunnel credentials, TLS keys and each
  app's own configuration and database. `.gitignore` excludes all of them;
  `.env.example` lists the variable names.
- `examples/` holds sanitised seed configs. Never copy a live host config over them:
  the apps write API keys and session cookies back into their files.
- If a secret is ever committed, rotate it first (Cloudflare tunnel token, Jellyfin
  API key, Pi-hole password, Discord webhook), then remove it from history: deleting
  the file leaves it in earlier commits.

## Automated checks

- gitleaks scans the commits each push and pull request adds, and the whole history every
  week (`.github/workflows/secret-scan.yml`). GitHub pauses the weekly run after 60 days
  without activity; re-enable it under Actions.
- `.github/workflows/validate.yml` checks nginx, Squid, Prometheus, blackbox_exporter,
  Loki, Promtail and Grafana provisioning, plus the PromQL and LogQL inside the alert
  rules, with those tools at image tags bumped by hand to match the Pi. Compose and
  systemd-analyze are the runner's own. `scripts/check-consistency.sh` checks the cron jobs
  in `host/cron.d/` for the form cron reads, and that every script they or a unit run is
  tracked with its executable bit; `host/fstab.example` is not checked.
- `scripts/ci/update-release-test.sh` runs the release updater against a throwaway repository
  with test keys: a good seal passes, and unsigned, foreign, renamed, moved or misplaced tags are
  refused, also when the caller's environment or the checkout's config names another verifier.
  CI runs it on the runner and inside Debian 12, for the git and ssh-keygen the Pi runs; a stub
  stands in for the ssh client.
- Dependabot keeps the pinned GitHub Actions up to date.
