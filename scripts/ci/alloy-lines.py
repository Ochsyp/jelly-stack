# -------------------------------------------------------
# Made-up log lines, and what Loki must hold of them
#
# alloy-real.sh writes these lines to made-up containers and log files, sends them through
# alloy/config.alloy and compares. A case is (level, line) or (level, line, stored): `level` is
# what Alloy must set, OWN when it must set none and leave the guess to Loki, GONE when the line must
# not arrive; `stored` is the text in Loki where it differs from the line. Every secret is made up.
#
#   python3 -I alloy-lines.py names                  the containers
#   python3 -I alloy-lines.py write FOLDER           one file of lines per source
#   python3 -I alloy-lines.py check LOKI_URL [files] 0 when Loki holds exactly these entries, all
#                                                    or only those from files
# -------------------------------------------------------

import json
import os
import sys
import time
import urllib.parse
import urllib.request

OWN, GONE = "own", "gone"
R = "REDACTED"
# In two parts, so that no scanner takes it for a real webhook.
WEBHOOK = "https://discord" + ".com/api/webhooks/1/"

CONTAINERS = {
    # No match block: the shared stages only.
    "pihole": [
        (OWN, "plain line"),
        (OWN, "\x1b[32mgreen\x1b[39m line", "green line"),
        (GONE, "   "),
        (OWN, '{"user": "a", "Password": "made-\\"up"}', '{"user": "a", "Password": "' + R + '"}'),
        (OWN, "GET /x?api_key=madeup1&y=2 token: madeup2", f"GET /x?api_key={R}&y=2 token: {R}"),
        (OWN, "jellyfinApiKey=madeup3 accessToken='madeup4'", f"jellyfinApiKey={R} accessToken='{R}'"),
        (OWN, "tokens_used=5 stays"),
        (OWN, "Authorization: Bearer madeup5", f"Authorization: Bearer {R}"),
        (OWN, "proxy http://user:madeup6@host.example/", f"proxy http://user:{R}@host.example/"),
        (OWN, f"post {WEBHOOK}madeup-7 failed", f"post {WEBHOOK}{R} failed"),
    ],
    "cadvisor": [
        (GONE, "E1222 08:00:00.000000 1 sysinfo.go:227] Found node without any CPU, nodeDir: /x"),
        ("info", "I1222 08:00:00.000000 1 a.go:1] started"),
        ("warn", "W1222 08:00:00.000000 1 a.go:2] an error in the text"),
        ("error", "E1222 08:00:00.000000 1 a.go:3] failed"),
        ("critical", "F1222 08:00:00.000000 1 a.go:4] gone"),
        ("unknown", "no klog line"),
    ],
    "cloudflared": [
        ("info", "2026-12-22T08:00:00Z INF Registered tunnel connection"),
        ("warn", '2026-12-22T08:00:01Z WRN retrying error="x"'),
        ("error", "2026-12-22T08:00:02Z ERR Failed to dial"),
        ("info", '2026-12-22T08:00:03Z ERR error="stream 1 canceled by remote with error code 0"'),
        ("error", '2026-12-22T08:00:04Z ERR error="stream 1 canceled by remote with error code 7"'),
        ("info", '2026-12-22T08:00:05Z ERR error="Incoming request ended abruptly: context canceled"'),
        ("info", "2026-12-22T08:00:06Z ERR update check failed"),
        ("critical", "2026-12-22T08:00:07Z FTL gone"),
        ("unknown", "no level here"),
    ],
    "loki": [
        ("error", 'level=error ts=1 caller=a.go:1 msg="failed"'),
        ("info", 'level=error ts=2 caller=scheduler_processor.go:1 msg="x" err="context canceled"'),
        ("info", 'level=error ts=3 message="closing iterator" err="context canceled"'),
        ("info", 'level=warn ts=4 msg="could not determine query overlaps on tsdb"'),
        ("warn", 'level=warn ts=5 msg="slow"'),
        ("unknown", "no level"),
    ],
    "blackbox-exporter": [
        ("warn", 'time=1 level=ERROR msg="Probe failed" duration_seconds=1'),
        ("error", 'time=2 level=ERROR msg="Error loading config"'),
        ("info", 'time=3 level=INFO msg="Listening"'),
        ("unknown", "no level"),
    ],
    "jellyfin": [
        ("info", "[08:00:00] [INF] [8] Main: started"),
        ("error", "[08:00:01] [ERR] [9] Player: failed\nSystem.Exception: x\n   at A.B()\n   at C.D()"),
        ("error", "[08:00:02] [ERROR] [9] Plugin: spelled out"),
        ("info", "[08:00:03] [WRN] [9] Health: Health check StartupCheck with status Degraded"),
        ("warn", "[08:00:04] [WRN] [9] Library: slow"),
        ("critical", "[08:00:05] [FTL] [9] Main: gone"),
        ("unknown", "[08:00:06] no level"),
    ],
    "bazarr": [
        ("info", "2026-12-22 08:00:00|INFO    |root    |started|"),
        ("error", "2026-12-22 08:00:01|ERROR   |root    |failed|\nTraceback (most recent call last):\n  File \"a.py\""),
        ("warn", "2026-12-22 08:00:02|WARNING |root    |slow|"),
        ("info", "2026-12-22 08:00:03 no pipes"),
    ],
    "jackett": [
        ("info", "12-22 08:00:00 Info started"),
        ("error", "12-22 08:00:01 Error failed\n   at A.B()"),
        ("unknown", "12-22 08:00:02 Other x"),
    ],
    "nginx": [
        ("info", '192.0.2.1 - - [22/Dec/2026:08:00:00 +0000] "GET /error HTTP/1.1" 500 1 "-" "x"'),
        ("warn", "2026/12/22 08:00:00 [warn] 1#1: a temporary file"),
        ("error", "2026/12/22 08:00:01 [crit] 1#1: failed"),
    ],
    "radarr": [
        ("info", "[Info] Main: started"),
        ("error", "[Error] Api: failed\n[v5.0.0] System.Exception: x\n   at A.B()"),
        ("warn", "[Warn] Indexer: slow"),
    ],
    "prowlarr": [("debug", "[Debug] X: y")],
    "seerr": [
        # The colours defeat the pattern unless they went first.
        ("info", "2026-12-22T08:00:00.000Z [\x1b[32minfo\x1b[39m][Server]: started",
         "2026-12-22T08:00:00.000Z [info][Server]: started"),
        ("error", "2026-12-22T08:00:01.000Z [error][Jobs]: failed\n    at a (b.js:1:1)"),
        ("debug", "2026-12-22T08:00:02.000Z [debug][Jobs]: x"),
    ],
    "squid": [
        ("info", "1.000 5 192.0.2.1 TCP_TUNNEL/200 5 CONNECT a.example:443 - HIER_DIRECT/192.0.2.9 -"),
        ("warn", "2.000 0 192.0.2.1 TCP_DENIED/403 5 CONNECT b.example:443 - HIER_NONE/- text/html"),
        ("error", "3.000 0 192.0.2.1 TCP_TUNNEL/503 0 CONNECT c.example:443 - HIER_NONE/- -"),
        ("info", "4.000 0 192.0.2.1 TCP_TUNNEL/503 0 CONNECT d.example:443 - HIER_DIRECT/0.0.0.0 -"),
        ("info", "5.000 0 192.0.2.1 TCP_TUNNEL/503 0 CONNECT brunhild.challenges.cloudflare.com:443 - HIER_NONE/- -"),
    ],
    "tdarr": [
        ("info", "[2026-12-22T08:00:00.000] [INFO] Tdarr_Server - started"),
        ("error", "[2026-12-22T08:00:01.000] [ERROR] Tdarr_Server - failed"),
        ("info", "[2026-12-22T08:00:02.000] [WARN] Tdarr_Server - Deleting report: x"),
        ("warn", "[2026-12-22T08:00:03.000] [WARN] Tdarr_Server - slow"),
        ("info", 'mediaInfo {\n  "ErrorDetectionType": "x"\n}'),
    ],
    "bgutil-provider": [
        ("info", "Started POT server"),
        ("error", "Error: failed\n    at a (b.js:1:1)"),
        ("info", "An Error: in the text"),
    ],
    "youtube-worker": [
        ("info", "[INFO]  [2026-12-22 08:00:00] started"),
        ("error", "[ERROR] [2026-12-22 08:00:01] failed\n  Traceback\n  ValueError: x"),
        ("critical", "[CRIT]  [2026-12-22 08:00:02] gone"),
    ],
}

# The label that names the source, its value, and the file below the folders alloy-real.sh mounts.
FILES = {
    ("script", "update-release", "host-logs/update-release.log"): [
        ("info", "[INFO]  [2026-12-22 08:00:00] started"),
        ("warn", "[WARN]  [2026-12-22 08:00:01] an ERROR in the text"),
        ("error", "[ERROR] [2026-12-22 08:00:02] failed"),
        ("info", "[INFO]  [2026-12-22 08:00:03] fetch https://user:madeup8@host.example/",
         f"[INFO]  [2026-12-22 08:00:03] fetch https://user:{R}@host.example/"),
        ("unknown", "no tag"),
        (GONE, ""),
    ],
    ("script", "cron-canary", "host-logs/cron-canary.log"): [("info", "[INFO]  [2026-12-22 08:00:00] alive")],
    ("app", "qbittorrent", "stack/qbittorrent/data/logs/qbittorrent.log"): [
        ("info", "(N) 2026-12-22T08:00:00 - started"),
        ("warn", "(W) 2026-12-22T08:00:01 - slow"),
        ("error", "(W) 2026-12-22T08:00:02 - File error alert. No space left on device"),
        ("critical", "(C) 2026-12-22T08:00:03 - Input/output error"),
        ("unknown", "no level"),
    ],
    ("app", "jellyfin-enhanced", "mnt/jellyfin-config/log/JellyfinEnhanced_2026-12-22.log"): [
        ("error", "[2026-12-22 08:00:00] [ERROR] failed"),
        ("info", "[2026-12-22 08:00:01] [WARN] Could not update Plugin Pages live"),
        ("info", "[2026-12-22 08:00:02] [INFO] token=madeup9", f"[2026-12-22 08:00:02] [INFO] token={R}"),
    ],
    ("app", "ffsubsync", "stack/bazarr/log/ffsubsync.log"): [(OWN, "plain line")],
}


def write(folder):
    out = {f"containers/{name}": cases for name, cases in CONTAINERS.items()}
    out.update({path: cases for (_, _, path), cases in FILES.items()})
    for path, cases in out.items():
        path = os.path.join(folder, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.writelines(case[1] + "\n" for case in cases)


# What Loki holds for one label: (level, line), sorted, because lines of one file can share a time.
def stored(url, label, value):
    query = urllib.parse.urlencode({"query": '{%s="%s"}' % (label, value), "limit": 1000, "since": "1h"})
    # With this flag Loki lists what Alloy sent beside a line apart from the stream's labels.
    request = urllib.request.Request(f"{url}/loki/api/v1/query_range?{query}",
                                     headers={"X-Loki-Response-Encoding-Flags": "categorize-labels"})
    with urllib.request.urlopen(request, timeout=10) as answer:
        streams = json.load(answer)["data"]["result"]
    return sorted((entry[2].get("structuredMetadata", {}).get("level", OWN), entry[1])
                  for stream in streams for entry in stream["values"])


def check(url, only_files):
    sources = [] if only_files else [("container", name, cases) for name, cases in CONTAINERS.items()]
    sources += [(label, value, cases) for (label, value, _), cases in FILES.items()]
    wrong = 0
    for label, value, cases in sources:
        want = sorted((case[0], case[-1]) for case in cases if case[0] != GONE)
        got = []
        # The last entry of a stream that joins lines waits 3 s for more of them.
        for _ in range(30):
            try:
                got = stored(url, label, value)
            except OSError as error:
                got = [("no answer", str(error))]
            if got == want:
                break
            time.sleep(2)
        if got == want:
            print(f"PASS  {value}: {len(want)} entries")
            continue
        wrong += 1
        print(f"FAIL  {value}")
        for entry in want:
            if entry not in got:
                print(f"      missing: {entry}")
        for entry in got:
            if entry not in want or got.count(entry) > want.count(entry):
                print(f"      not expected: {entry}")
    return wrong


if __name__ == "__main__":
    if sys.argv[1:] == ["names"]:
        print("\n".join(CONTAINERS))
    elif len(sys.argv) == 3 and sys.argv[1] == "write":
        write(sys.argv[2])
    elif sys.argv[1:2] == ["check"] and (len(sys.argv) == 3 or sys.argv[3:] == ["files"]):
        sys.exit(1 if check(sys.argv[2], len(sys.argv) == 4) else 0)
    else:
        sys.exit("usage: alloy-lines.py names | write FOLDER | check LOKI_URL [files]")
