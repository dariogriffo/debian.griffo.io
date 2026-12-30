#!/usr/bin/env python3
"""upstream_watch.py: notice upstream releases within minutes, and publish
our builds as soon as they exist.

Why this exists
  Every packaging repo has an hourly check-upstream.yml, but GitHub runs
  scheduled workflows when it can, not when they are due. Measured over 3,800
  intervals in December 2026 the median gap between two "hourly" checks was
  8.7 hours (worst 26.7), and detection, not building, was where nearly all of
  the upstream-to-apt time went (builds take 1-4 minutes for most tools). This
  script runs on the mirror itself, from a systemd timer every five minutes,
  and does two things:

  1. Detection. One batched GraphQL query (plus a few plain HTTP checks for
     upstreams that are not GitHub releases) reads every upstream in
     upstream-watch.tsv. When one changes it waits for the release to settle,
     then dispatches that repo's own check-upstream.yml. The repo's checker
     keeps its exact version logic and its "a build is already running" guard;
     this script only decides *when* it runs. zig has no checker (its upstream
     is ziglang.org), so for zig-debian this dispatches release.yml directly.

  2. Pickup. The same query reads our own packaging repos' latest releases.
     When one is newer than what auto_publish.sh last published, it runs
     auto_publish.sh at once instead of leaving it to the 30-minute timer.

The buffer ("settle")
  Some upstreams publish the release first and upload binaries afterwards
  (jj, starship, ble.sh, gitui, ... measured 10-40 minutes). A build started
  in that window fails on a missing download. So a new upstream version is
  only acted on once it has been published for settle_minutes AND none of its
  assets has changed for settle_minutes. A release whose assets keep changing
  is dispatched anyway after MAX_WAIT.

Safety
  * One instance at a time (flock). auto_publish.sh has its own lock, shared
    with free_refresh.sh, so the timer run and a run started here never
    overlap; whichever comes second waits or exits.
  * Each upstream version is dispatched at most MAX_DISPATCHES times,
    REDISPATCH_AFTER apart: one retry for a transient failure, never a loop
    re-running a build that is broken (duckdb in December 2026 failed thirty
    times in a row on its hourly schedule).
  * The first run (no state file) only records what it sees and dispatches
    nothing, so installing this does not set 72 builds off at once. Use
    --catch-up on that first run to dispatch the checkers anyway.
  * Pickup runs auto_publish.sh once per new tag; if that publish fails, the
    regular timer retries it as it always did.

Usage
  ./upstream_watch.py               # normal run (the timer)
  ./upstream_watch.py --dry-run     # report what it would do, change nothing
  ./upstream_watch.py --catch-up    # on a first run: dispatch instead of seeding
  ./upstream_watch.py --only uv-debian   # restrict to one repo (repeatable)
  ./upstream_watch.py --pickup-only      # pickup only, no detection or dispatch
                                         # (a build machine that publishes while
                                         # the web server keeps dispatching)

Needs: gh authenticated with the `workflow` scope (dispatching runs), curl,
git, python3. GH API cost: ~4 GraphQL points per run, well under the limit.
"""
import datetime as dt
import fcntl
import json
import os
import re
import subprocess
import sys
import urllib.request

OWNER = "dariogriffo"
HERE = os.path.dirname(os.path.abspath(__file__))
LIST = os.path.join(HERE, "upstream-watch.tsv")
STATE_DIR = os.path.join(HERE, ".upstream-watch")
STATE = os.path.join(STATE_DIR, "state.json")
VERSIONS_DIR = os.path.join(HERE, ".versions")
LOCK = "/tmp/upstream_watch.lock"

MAX_WAIT = dt.timedelta(hours=3)          # dispatch even if assets keep changing
MAX_DISPATCHES = 2                        # per upstream version
REDISPATCH_AFTER = dt.timedelta(hours=3)  # the one retry, if the first did not ship
CHUNK = 25                                # repositories per GraphQL query

# ziglang.org index keys for the architectures zig-debian builds
ZIG_TARGETS = ["x86_64-linux", "aarch64-linux", "arm-linux", "powerpc64le-linux",
               "s390x-linux", "riscv64-linux", "x86-linux", "loongarch64-linux"]

NOW = dt.datetime.now(dt.timezone.utc)
DRY = "--dry-run" in sys.argv
CATCH_UP = "--catch-up" in sys.argv
PICKUP_ONLY = "--pickup-only" in sys.argv
ONLY = [sys.argv[i + 1] for i, a in enumerate(sys.argv) if a == "--only"]


def log(*a):
    print(NOW.strftime("%Y-%m-%dT%H:%M:%SZ"), *a, flush=True)


def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00")) if s else None


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ") if t else None


def vkey(v):
    return tuple(int(x) for x in re.findall(r"\d+", v or ""))


def run(cmd, check=True):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if check and r.returncode != 0:
        raise RuntimeError(f"{' '.join(cmd[:4])}...: {r.stderr.strip()[:300]}")
    return r.stdout


def http_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "deb.griffo.io-upstream-watch"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def graphql(fields_by_alias):
    """{alias: "repository(...){...}"} -> {alias: data}, in chunks."""
    out = {}
    items = list(fields_by_alias.items())
    for i in range(0, len(items), CHUNK):
        q = "query{" + " ".join(f"{a}: {f}" for a, f in items[i:i + CHUNK]) + "}"
        # gh exits non-zero when any one alias fails (a renamed or moved repo),
        # but the response still carries every other alias's data. One bad
        # repository must not blind the watcher to the other seventy.
        r = subprocess.run(["gh", "api", "graphql", "-f", f"query={q}"],
                           capture_output=True, text=True)
        try:
            body = json.loads(r.stdout or "{}")
        except ValueError:
            raise RuntimeError(f"graphql: {r.stderr.strip()[:300]}")
        for err in body.get("errors") or []:
            log(f"WARN graphql: {err.get('message', err)}")
        if not body.get("data"):
            raise RuntimeError(f"graphql returned no data: {r.stderr.strip()[:300]}")
        out.update({k: v for k, v in body["data"].items() if v is not None})
    return out


def repo_field(full, body):
    owner, name = full.split("/", 1)
    return f'repository(owner:"{owner}",name:"{name}"){{{body}}}'


# --- upstream readers -----------------------------------------------------------
# Each returns {"fp": version-or-tag, "published": datetime|None,
#               "assets_changed": datetime|None}, or raises.

def read_github(rows):
    aliases = {}
    for i, (repo, kind, src, _settle) in enumerate(rows):
        if kind == "gh-release":
            aliases[f"u{i}"] = repo_field(src, "latestRelease{tagName publishedAt "
                                               "releaseAssets(first:100){nodes{updatedAt}}}")
        elif kind == "gh-tags":
            aliases[f"u{i}"] = repo_field(src, 'refs(refPrefix:"refs/tags/",first:30,'
                                               "orderBy:{field:TAG_COMMIT_DATE,direction:DESC})"
                                               "{nodes{name}}")
    data = graphql(aliases) if aliases else {}
    res = {}
    for i, (repo, kind, src, _settle) in enumerate(rows):
        d = data.get(f"u{i}")
        if kind == "gh-release":
            rel = (d or {}).get("latestRelease")
            if not rel:
                continue
            pub = ts(rel["publishedAt"])
            assets = [ts(n["updatedAt"]) for n in rel["releaseAssets"]["nodes"]]
            res[repo] = {"fp": rel["tagName"], "published": pub,
                         "assets_changed": max(assets + [pub])}
        elif kind == "gh-tags":
            names = [n["name"] for n in ((d or {}).get("refs") or {}).get("nodes", [])]
            stable = [n for n in names if re.fullmatch(r"v\d+(\.\d+)*", n)]
            if stable:
                res[repo] = {"fp": max(stable, key=vkey), "published": None, "assets_changed": None}
    return res


def read_other(repo, kind, src):
    if kind == "gitea-release":
        base, full = src.split()
        rel = http_json(f"{base}/api/v1/repos/{full}/releases/latest")
        pub = ts(rel.get("published_at"))
        assets = [ts(a.get("created_at")) for a in rel.get("assets") or [] if a.get("created_at")]
        return {"fp": rel["tag_name"], "published": pub, "assets_changed": max(assets + [pub])}
    if kind == "url-json":
        return {"fp": str(http_json(src)["version"]), "published": None, "assets_changed": None}
    if kind == "go-dl":
        # go.dev/dl/?mode=json: newest first; first stable entry, "go1.27.5" -> "1.27.5"
        rel = next(r for r in http_json(src) if r.get("stable"))
        return {"fp": rel["version"].removeprefix("go"), "published": None, "assets_changed": None}
    if kind == "git-tags":
        out = run(["git", "ls-remote", "--tags", "--refs", src])
        tags = [l.split("refs/tags/", 1)[1] for l in out.splitlines() if "refs/tags/" in l]
        plain = [t for t in tags if re.fullmatch(r"\d+(\.\d+)*", t)]
        return {"fp": max(plain, key=vkey), "published": None, "assets_changed": None}
    if kind == "zig-index":
        idx = http_json(src)
        complete = [k for k, v in idx.items()
                    if k != "master" and all(t in v for t in ZIG_TARGETS)]
        return {"fp": max(complete, key=vkey), "published": None, "assets_changed": None,
                "index": idx}
    raise ValueError(f"unknown kind {kind}")


# --- dispatching ------------------------------------------------------------------

def active_runs(repo, workflow):
    out = run(["gh", "run", "list", "-R", f"{OWNER}/{repo}", "--workflow", workflow,
               "--json", "status", "-q",
               '[.[] | select(.status=="in_progress" or .status=="queued" or .status=="waiting" '
               'or .status=="pending")] | length'], check=False)
    return int(out.strip() or 0)


def our_version(repo):
    tag = run(["gh", "api", f"repos/{OWNER}/{repo}/releases/latest", "-q", ".tag_name"],
              check=False).strip()
    return tag.split("+", 1)[0]


def dispatch(repo, kind, info):
    """Start the build path for one repo. Returns a short description."""
    if kind == "zig-index":
        stable = info["fp"]
        ours = our_version(repo)
        if ours and vkey(stable) <= vkey(ours):
            return f"skipped: ours {ours} >= {stable}"
        if active_runs(repo, "release.yml"):
            return "skipped: a release.yml run is already active"
        oldstable = ""
        if ours and vkey(stable)[:2] != vkey(ours)[:2]:
            # a new minor series: the series we were on becomes oldstable,
            # at its newest complete release (what the manual runs did)
            series = [k for k, v in info["index"].items()
                      if k != "master" and vkey(k)[:2] == vkey(ours)[:2]
                      and all(t in v for t in ZIG_TARGETS)]
            oldstable = max(series, key=vkey) if series else ""
        cmd = ["gh", "workflow", "run", "release.yml", "-R", f"{OWNER}/{repo}",
               "-f", f"zig_stable_version={stable}", "-f", f"zig_oldstable_version={oldstable}",
               "-f", "build_version=1", "-f", "architecture=all"]
        what = f"release.yml zig {stable}" + (f" + oldstable {oldstable}" if oldstable else "")
    else:
        cmd = ["gh", "workflow", "run", "check-upstream.yml", "-R", f"{OWNER}/{repo}"]
        what = "check-upstream.yml"
    if DRY:
        return f"would dispatch {what}"
    run(cmd)
    return f"dispatched {what}"


# --- pickup -----------------------------------------------------------------------

def update_scripts():
    """name -> packaging repo, for the update_*.sh auto_publish.sh drives."""
    out = {}
    for f in sorted(os.listdir(HERE)):
        m = re.fullmatch(r"update_(.+)\.sh", f)
        if not m or m.group(1).endswith(("_oldstable", "_tip")):
            continue
        with open(os.path.join(HERE, f), encoding="utf-8") as fh:
            r = re.search(r"^REPO=[\"']?([\w.-]+)", fh.read(), re.M)
        if r:
            out[m.group(1)] = r.group(1)
    return out


def pickup(state, seed=False):
    if not os.path.isdir(VERSIONS_DIR):
        # not the mirror (no auto_publish markers here): never start a publish
        log("pickup skipped: no .versions/ here")
        return
    if os.path.exists(os.path.join(HERE, ".publish-elsewhere")):
        # another machine builds, signs and publishes; this one only serves
        log("pickup skipped: .publish-elsewhere (another machine publishes)")
        return
    scripts = update_scripts()
    repos = sorted(set(scripts.values()))
    data = graphql({f"p{i}": repo_field(f"{OWNER}/{r}", "latestRelease{tagName}")
                    for i, r in enumerate(repos)})
    latest = {r: ((data.get(f"p{i}") or {}).get("latestRelease") or {}).get("tagName")
              for i, r in enumerate(repos)}
    seen = state.setdefault("pickup", {})
    new = []
    for name, repo in scripts.items():
        tag = latest.get(repo)
        if not tag:
            continue
        try:
            with open(os.path.join(VERSIONS_DIR, name), encoding="utf-8") as fh:
                marker = fh.read().strip()
        except FileNotFoundError:
            marker = ""
        if tag != marker and seen.get(name) != tag:
            new.append((name, marker, tag))
    if not new:
        return
    if seed:
        for name, _m, tag in new:
            seen[name] = tag
        log(f"first run: {len(new)} package(s) differ from .versions; left to the auto_publish timer")
        return
    for name, marker, tag in new:
        log(f"PICKUP {name}: published {marker or '<none>'} -> released {tag}")
    if DRY:
        log("PICKUP would run auto_publish.sh")
        return
    r = subprocess.run([os.path.join(HERE, "auto_publish.sh")], cwd=HERE)
    log(f"PICKUP auto_publish.sh exited {r.returncode}")
    # Remember the attempt either way: a failure is retried by the regular
    # auto_publish timer, not by re-running it here every five minutes.
    for name, _m, tag in new:
        seen[name] = tag


# --- main -------------------------------------------------------------------------

def load_rows():
    rows = []
    with open(LIST, encoding="utf-8") as f:
        for line in f:
            if not line.strip() or line.startswith("#"):
                continue
            repo, kind, src, settle = line.rstrip("\n").split("\t")
            if ONLY and repo not in ONLY:
                continue
            rows.append((repo, kind, src, int(settle)))
    return rows


def main():
    lockf = open(LOCK, "w")
    try:
        fcntl.flock(lockf, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("another upstream_watch.py is running; exiting")
        return 0
    os.makedirs(STATE_DIR, exist_ok=True)
    first_run = not os.path.exists(STATE)
    state = json.load(open(STATE)) if not first_run else {}
    watch = state.setdefault("watch", {})
    seed = first_run and not CATCH_UP and not DRY
    if seed:
        log("first run: recording current upstream versions, dispatching nothing")

    rows = [] if PICKUP_ONLY else load_rows()
    infos = {}
    try:
        if rows:
            infos.update(read_github(rows))
    except Exception as e:  # a GitHub hiccup must not stop the other sources
        log(f"WARN GitHub read failed: {e}")
    for repo, kind, src, _settle in rows:
        if kind in ("gh-release", "gh-tags"):
            continue
        try:
            infos[repo] = read_other(repo, kind, src)
        except Exception as e:
            log(f"WARN {repo}: could not read {kind} {src}: {e}")

    for repo, kind, src, settle in rows:
        info = infos.get(repo)
        if not info:
            continue
        st = watch.get(repo)
        if not st or st.get("fp") != info["fp"]:
            st = watch[repo] = {"fp": info["fp"], "first_seen": iso(NOW), "dispatches": [],
                                "seeded": seed}
            if not seed:
                log(f"NEW    {repo}: upstream {info['fp']}")
        if st.get("seeded"):
            continue
        sent = [ts(x) for x in st["dispatches"]]
        if len(sent) >= MAX_DISPATCHES or (sent and NOW - sent[-1] < REDISPATCH_AFTER):
            continue
        settle_d = dt.timedelta(minutes=settle)
        first_seen = ts(st["first_seen"])
        since = info.get("published") or first_seen
        quiet = info.get("assets_changed") or since
        ready = (NOW - since >= settle_d and NOW - quiet >= settle_d) \
            or NOW - first_seen >= MAX_WAIT
        if not ready:
            log(f"WAIT   {repo}: {info['fp']} settling ({settle} min buffer)")
            continue
        try:
            result = dispatch(repo, kind, info)
        except Exception as e:
            log(f"FAIL   {repo}: {e}")
            continue
        log(f"GO     {repo}: {info['fp']} -> {result}")
        if result.startswith("dispatched"):
            st["dispatches"].append(iso(NOW))
        elif result.startswith("skipped: ours"):
            st["dispatches"] = [iso(NOW)] * MAX_DISPATCHES  # nothing to do for this version

    try:
        pickup(state, seed=seed)
    except Exception as e:
        log(f"WARN pickup failed: {e}")

    if not DRY:
        tmp = STATE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(state, f, indent=1, sort_keys=True)
        os.replace(tmp, STATE)
    return 0


if __name__ == "__main__":
    sys.exit(main())
