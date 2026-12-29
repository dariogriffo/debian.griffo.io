#!/usr/bin/env python3
"""verify_staging.py — prove that what the update scripts staged is served.

auto_publish.sh keeps one ledger per package in .staged/<pkg>: the absolute
path of every file that package's last successful update_<pkg>.sh run staged
under deb/ and src/ (written by stage_ledger.sh), and its tag in
.staged/<pkg>.tag.

  verify_staging.py lint
      Every cleanup in update_*.sh must name its own package: a
      `find ... -name "*foo*" -delete` also deletes every other package whose
      name contains foo (update_ty.sh used to delete kitty and typst). Exit 1
      and list the offending lines if any pattern starts with a wildcard.

  verify_staging.py present [pkg...]
      Every file in the ledgers (default: all) still exists; a link must
      resolve. Prints one package name per line whose ledger has a missing
      file (details on stderr). Exit 1 if any.

  verify_staging.py indexed <reprepro-dir> [pkg...]
      Every staged .deb under deb/<suite>/ and every .dsc under src/<suite>/
      or src/*~<suite>.dsc is in that suite of the reprepro database at
      exactly the staged version (reprepro silently skips a file whose version
      sorts below the one it holds). Prints one package name per line that
      is not fully indexed (details on stderr). Exit 1 if any.
"""
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
LEDGERS = os.path.join(ROOT, ".staged")
SUITES = ["bookworm", "trixie", "forky", "sid", "jammy", "noble", "questing",
          "resolute", "stonking"]


def err(*a):
    print(*a, file=sys.stderr)


def here(p):
    """A ledger path as a path under this mirror root.

    Ledgers hold paths relative to the root (deb/<suite>/<file>, src/...);
    older ones hold absolute paths from the machine that wrote them, which
    are re-rooted here by their trailing deb/... or src/... part."""
    if not os.path.isabs(p):
        return os.path.join(ROOT, p)
    parts = p.split("/")
    for k in (3, 2):
        if len(parts) > k and parts[-k] in ("deb", "src"):
            return os.path.join(ROOT, *parts[-k:])
    return p


def ledgers(names):
    if not names:
        names = sorted(f for f in os.listdir(LEDGERS)
                       if not f.startswith(".") and not f.endswith((".new", ".tag", ".errors"))) if os.path.isdir(LEDGERS) else []
    for n in names:
        path = os.path.join(LEDGERS, n)
        if os.path.exists(path):
            with open(path) as f:
                yield n, sorted({here(l.strip()) for l in f if l.strip()})


def lint():
    bad = []
    for script in sorted(glob.glob(os.path.join(ROOT, "update_*.sh"))):
        with open(script) as f:
            for i, line in enumerate(f, 1):
                if line.lstrip().startswith("#"):
                    continue
                for pat in re.findall(r"""-name\s+["']([^"']+)["']""", line):
                    if pat.startswith("*"):
                        bad.append(f"{os.path.basename(script)}:{i}: {line.strip()}")
    for b in bad:
        print(b)
    return 1 if bad else 0


def present(names):
    missing = []
    for n, files in ledgers(names):
        gone = [p for p in files if not os.path.exists(p)]  # exists() follows links
        if gone:
            missing.append(n)
            for p in gone:
                err(f"  !! MISSING {n}: {os.path.relpath(p, ROOT)}")
    for n in missing:
        print(n)
    return 1 if missing else 0


_FIELDS = {}


def control(path, kind):
    """(name, version, arch) from the package's own control data, not its file name.

    File names and package names can differ (zls-zero_*.deb carries Package: zls-0).
    Epochs are dropped to match suite_contents()."""
    real = os.path.realpath(path)
    if real not in _FIELDS:
        if kind == "deb":
            out = subprocess.run(["dpkg-deb", "-f", real, "Package", "Version", "Architecture"],
                                 capture_output=True, text=True).stdout
        else:
            with open(real, encoding="utf-8", errors="replace") as f:
                out = f.read()
        fields = {}
        for line in out.splitlines():
            if ":" in line and not line[:1].isspace():
                k, v = line.split(":", 1)
                fields.setdefault(k.strip(), v.strip())
        name = fields.get("Package" if kind == "deb" else "Source")
        version = fields.get("Version")
        arch = fields.get("Architecture") if kind == "deb" else "source"
        if name and version and ":" in version:
            version = version.split(":", 1)[1]
        _FIELDS[real] = (name, version, arch) if name and version and arch else None
    return _FIELDS[real]


def where(path):
    """(kind, suite, name, version, arch) for a ledger path, or None."""
    rel = os.path.relpath(path, ROOT)
    parts = rel.split(os.sep)
    base = parts[-1]
    if base.endswith(".deb") and len(parts) == 3 and parts[0] == "deb" and parts[1] in SUITES:
        f = control(path, "deb")
        return ("deb", parts[1]) + f if f else ("unreadable", parts[1], base, "", "")
    if base.endswith(".dsc") and parts[0] == "src":
        suite = None
        if len(parts) == 3 and parts[1] in SUITES:
            suite = parts[1]
        elif len(parts) == 2:
            m = re.search(r"~([a-z]+)\.dsc$", base)
            if m and m.group(1) in SUITES:
                suite = m.group(1)
        if suite:
            f = control(path, "dsc")
            return ("dsc", suite) + f if f else ("unreadable", suite, base, "", "")
    return None


def suite_contents(rdir, suite):
    out = subprocess.run(
        ["reprepro", "--dbdir", os.path.join(rdir, "db"), "--confdir", os.path.join(rdir, "conf"),
         "--list-format", "${$architecture} ${package} ${version}\n", "list", suite],
        capture_output=True, text=True).stdout
    have = set()
    for line in out.splitlines():
        arch, name, version = line.split()
        version = version.split(":", 1)[1] if ":" in version else version  # file names carry no epoch
        have.add((name, version, arch))
        have.add((name, version, "*"))
    return have


def indexed(rdir, names):
    cache, bad = {}, []
    for n, files in ledgers(names):
        problems = []
        for p in files:
            w = where(p)
            if not w:
                continue
            kind, suite, name, version, arch = w
            if kind == "unreadable":
                problems.append(f"{suite} {name}: cannot read its control data")
                continue
            if suite not in cache:
                cache[suite] = suite_contents(rdir, suite)
            key = (name, version, "*" if arch == "all" else arch)
            if key not in cache[suite]:
                problems.append(f"{suite} {name} {version} {arch}")
        if problems:
            bad.append(n)
            for x in problems:
                err(f"  !! NOT INDEXED {n}: {x}")
    for n in bad:
        print(n)
    return 1 if bad else 0


def main():
    if len(sys.argv) < 2:
        err(__doc__)
        return 2
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "lint":
        return lint()
    if cmd == "present":
        return present(args)
    if cmd == "indexed" and args:
        return indexed(args[0], args[1:])
    err(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
