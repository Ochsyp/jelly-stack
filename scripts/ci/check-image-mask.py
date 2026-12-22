# -------------------------------------------------------
# image-backup mask check
#
# Reads `docker compose --env-file .env.example --profile '*' config --format json` on stdin,
# the model Compose itself builds: every service whatever its profile, anchors merged, variables
# substituted, every volume in long form. Fails when a service binds image-backup's folder or
# anything in it, or binds /mnt/media, /mnt or / without an empty read-only tmpfs at the folder's
# place in the container, and when no service binds the media disk at all, so a model this check
# no longer reads cannot pass. cAdvisor and node-exporter mount / unmasked on purpose; see
# docs/host.md. scripts/check-consistency.sh checks that FOLDER matches .env.example and the cron job
# in host/cron.d/jelly-stack.
# -------------------------------------------------------

import json
import posixpath
import sys

FOLDER = "/mnt/media/.image-backup"
ROOT_UNMASKED = {"cadvisor", "node-exporter"}


# The targets of the service's empty read-only tmpfs mounts, in either Compose form.
def masks(svc):
    found = {posixpath.normpath(v["target"]) for v in svc.get("volumes") or []
             if v.get("type") == "tmpfs" and v.get("read_only") is True}
    entries = svc.get("tmpfs") or []
    if isinstance(entries, str):
        entries = [entries]
    for entry in entries:
        path, _, opts = entry.partition(":")
        if "ro" in opts.split(","):
            found.add(posixpath.normpath(path))
    return found


def main():
    model = json.load(sys.stdin)
    named = model.get("volumes") or {}
    failed = False
    reaching = 0
    for name, svc in (model.get("services") or {}).items():
        hidden = masks(svc)
        for v in svc.get("volumes") or []:
            src = v.get("source") or ""
            if v.get("type") == "volume":
                # A named volume can bind a host folder through its driver options, and
                # volume.subpath mounts a folder inside it in place of its root.
                opts = (named.get(src) or {}).get("driver_opts") or {}
                binds = {"bind", "rbind"} & set(opts.get("o", "").split(","))
                src = opts.get("device", "") if binds else ""
                sub = (v.get("volume") or {}).get("subpath") or ""
                if src and sub:
                    src = src + "/" + sub
            elif v.get("type") != "bind":
                continue
            if not src.startswith("/"):
                continue
            src = "/" + posixpath.normpath(src).lstrip("/")
            dst = posixpath.normpath(v["target"])
            if src == FOLDER or src.startswith(FOLDER + "/"):
                print(f"{name} mounts image-backup's folder itself: {src} at {dst}")
                failed = True
            elif src == "/" and name in ROOT_UNMASKED:
                continue
            elif src == "/" or FOLDER.startswith(src + "/"):
                reaching += 1
                need = posixpath.normpath(posixpath.join(dst, FOLDER[len(src):].lstrip("/")))
                if need not in hidden:
                    print(f"{name} mounts {src} at {dst} "
                          f"without an empty read-only tmpfs at {need}")
                    failed = True
    if not reaching:
        print(f"no service mounts {posixpath.dirname(FOLDER)} or a folder above it; "
              "the model or .env.example no longer matches this check")
        failed = True
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
