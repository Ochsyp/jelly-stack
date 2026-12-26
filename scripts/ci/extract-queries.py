# -------------------------------------------------------
# Alert-rule query extractor
#
# Prints the queries inside Grafana's alert rules so the matching tool parses them
# before deploy: Grafana never parses a query itself, so a broken one provisions
# fine and then fails every evaluation on the Pi. Needs PyYAML (yamllint brings it).
#   extract-queries.py rules.yaml prometheus   Prometheus rule file, for promtool
#   extract-queries.py rules.yaml loki         one LogQL query per line
#   extract-queries.py dashboard.json loki     the dashboard's LogQL without variables
# -------------------------------------------------------

import json
import sys

import yaml


# Yield (uid, expr) for each rule query that targets the datasource uid given.
# Aliased threshold blocks resolve on load; they query __expr__ and never match.
def queries(path, datasource):
    with open(path, encoding="utf-8") as f:
        doc = yaml.safe_load(f)
    for group in doc.get("groups", []):
        for rule in group.get("rules", []):
            for query in rule.get("data", []):
                if query.get("datasourceUid") == datasource:
                    yield rule["uid"], query["model"]["expr"]


# Yield (title, expr) for each Loki query of the dashboard that holds no Grafana
# variable: only Grafana can fill in a $variable, so Loki cannot parse such a query.
def dashboard_queries(path, datasource):
    with open(path, encoding="utf-8") as f:
        doc = json.load(f)
    # A closed row holds its panels itself.
    for panel in [q for p in doc.get("panels", []) for q in [p, *p.get("panels", [])]]:
        default = panel.get("datasource", {}).get("type")
        for target in panel.get("targets", []):
            kind = target.get("datasource", {}).get("type", default)
            expr = target.get("expr", "")
            if kind == datasource and expr and "$" not in expr:
                yield panel.get("title", ""), expr


# Print the queries; exits non-zero when none match, which means the file's shape
# changed rather than that every query is valid.
def main():
    path, datasource = sys.argv[1], sys.argv[2]
    if path.endswith(".json"):
        if datasource != "loki":
            sys.exit(f"a dashboard gives loki queries only, not {datasource}")
        found = list(dashboard_queries(path, datasource))
    else:
        found = list(queries(path, datasource))
    if not found:
        sys.exit(f"no {datasource} queries found in {path}")
    if datasource == "prometheus":
        rules = [{"alert": uid, "expr": expr} for uid, expr in found]
        yaml.safe_dump({"groups": [{"name": "grafana-promql", "rules": rules}]},
                       sys.stdout, sort_keys=False)
    else:
        # One per line for a shell loop; LogQL treats a newline like any space.
        for _, expr in found:
            print(" ".join(expr.splitlines()))


if __name__ == "__main__":
    main()
