# -------------------------------------------------------
# Alert-rule query extractor
#
# Prints the queries inside Grafana's alert rules so the matching tool parses them
# before deploy: Grafana never parses a query itself, so a broken one provisions
# fine and then fails every evaluation on the Pi. Needs PyYAML (yamllint brings it).
#   extract-queries.py rules.yaml prometheus   Prometheus rule file, for promtool
#   extract-queries.py rules.yaml loki         one LogQL query per line
# -------------------------------------------------------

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


# Print the queries; exits non-zero when none match, which means the file's shape
# changed rather than that every query is valid.
def main():
    path, datasource = sys.argv[1], sys.argv[2]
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
