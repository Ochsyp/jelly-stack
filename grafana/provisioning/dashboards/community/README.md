# Community dashboards

Grafana's Community provider (`../dashboards.yml`) reads every `.json` file in this folder. None
is in the repository: `scripts/fetch-community-dashboards.sh` downloads them from grafana.com and
their authors' repositories, each pinned to a version and checked against a SHA-256 sum, and
`.gitignore` keeps them out. They remain under their authors' terms.
