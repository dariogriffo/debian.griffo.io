#!/bin/bash
set -e

current=$(pwd)
reprepro_dir="$current/reprepro"
GPG_KEY="EA0F721D231FDD3A0A17B9AC7808B4DD62C41256"

DISTS=("bookworm" "trixie" "forky" "sid" "jammy" "noble" "questing" "resolute" "stonking")
# Alias suites, filled by `reprepro pull` from a suite above (conf/pulls), not
# from staged files: a derivative's own codename (Kali's kali-rolling, Devuan's
# daedalus, excalibur, freia and ceres) mirrors the Debian suite it follows,
# sharing its pool files. Paid lane only.
ALIASES=("kali-rolling" "daedalus" "excalibur" "freia" "ceres")

# One rejected include must not stall the whole mirror.
#
# reprepro refuses a source package whose .orig.tar.gz differs byte-for-byte
# from the copy already in the pool (a pool holds one orig tarball per upstream
# version, shared by every suite and revision). Under a bare `set -e` that one
# refusal aborted this script, so auto_publish.sh never reached sync_apt.sh, no
# package went live, no marker advanced — and the next run failed identically
# 30 minutes later. Failures are collected and reported instead, so everything
# that CAN be published still is.
FAILURES_FILE="$current/.index-failures"
: > "$FAILURES_FILE"

# Includes never export: each one used to rewrite, compress and sign the whole
# suite's indices for every architecture, hundreds of times per run. Each suite
# is exported once after its includes instead (export_suite_in), from the
# database, so the published index is exactly what the database holds: every
# package at the one version reprepro keeps per suite, and nothing removed.
try_include_in() {
    # try_include_in <reprepro-dir> <lane> <what> <dist> <file...>
    local rdir=$1 lane=$2 what=$3 dist=$4; shift 4
    if aptsmith --dbdir "$rdir/db" --confdir "$rdir/conf" --export=never \
                -C main "$what" "$dist" "$@"; then
        return 0
    fi
    echo "  !! FAILED ${lane} ${what} ${dist}: $*" | tee -a "$FAILURES_FILE"
    return 0
}

try_include() { try_include_in "$reprepro_dir" main "$@"; }

# Batched includes. Every run re-includes every staged file, and one reprepro
# process per file opens the whole database each time: with thousands of
# files that took the index step from minutes to most of an hour. reprepro
# takes many .debs in one includedeb, includes every good one even when
# another is rejected (exit status non-zero), and skips files it already has.
# A rejected file is recorded from reprepro's own "ERROR: '<file>' cannot be
# included" line, in the same "!! FAILED ... <file>" form auto_publish.sh
# reads; if a batch fails and no file can be named, that batch falls back to
# one include per file so the culprit is still recorded.
include_debs_in() {
    # include_debs_in <reprepro-dir> <lane> <dist> <deb...>
    local rdir=$1 lane=$2 dist=$3; shift 3
    local -a files=("$@") chunk
    local i out rc bad named f
    for ((i = 0; i < ${#files[@]}; i += 400)); do
        chunk=("${files[@]:i:400}")
        out=$(aptsmith --dbdir "$rdir/db" --confdir "$rdir/conf" --export=never \
                       -C main includedeb "$dist" "${chunk[@]}" 2>&1) && rc=0 || rc=$?
        printf '%s\n' "$out" | grep -v -e '^Skipping inclusion of ' \
            -e "was modified but no index file was exported" \
            -e "^Changes will only be visible after the next 'export'" || true
        [[ $rc -eq 0 ]] && continue
        named=0
        while IFS= read -r bad; do
            [[ -n "$bad" ]] || continue
            echo "  !! FAILED ${lane} includedeb ${dist}: ${bad}" | tee -a "$FAILURES_FILE"
            named=1
        done < <(printf '%s\n' "$out" | sed -n "s/^ERROR: '\([^']*\.deb\)' .*/\1/p" | sort -u)
        if [[ $named -eq 0 ]]; then
            echo "  batch include failed without naming a file; retrying one by one"
            for f in "${chunk[@]}"; do try_include_in "$rdir" "$lane" includedeb "$dist" "$f"; done
        fi
    done
}

# includedsc takes one .dsc per call, so sources the suite already holds at
# that version are skipped up front instead of costing a process each. The
# version in a .dsc file name has no epoch; the database's may (golang-defaults).
include_dscs_in() {
    # include_dscs_in <reprepro-dir> <lane> <dist> <dsc...>
    local rdir=$1 lane=$2 dist=$3; shift 3
    local -A have=()
    local name ver dsc base
    while read -r name ver; do
        [[ -n "$name" ]] && have["${name}_${ver#*:}"]=1
    done < <(aptsmith --dbdir "$rdir/db" --confdir "$rdir/conf" -T dsc \
                      --list-format '${package} ${version}\n' list "$dist" 2>/dev/null)
    for dsc in "$@"; do
        base=$(basename "$dsc" .dsc)
        [[ -n "${have[$base]:-}" ]] && continue
        try_include_in "$rdir" "$lane" includedsc "$dist" "$dsc"
    done
}

# Staged files for one suite, as real paths (dist-agnostic files are symlinks
# into deb/common and src/common; reprepro needs the real location).
staged() {
    # staged <glob...>: prints the real path of each existing match
    local f
    for f in "$@"; do [[ -e "$f" ]] && readlink -f "$f"; done
    return 0
}

# Versioned source series that keep only the newest series on the mirror.
# Go ships each minor under its own source name (golang-1.27, golang-1.28),
# so reprepro would keep every old minor alongside the new one. Once a
# series' source is staged for a suite, every other source with the same
# prefix is removed from that suite. Aliases are rebuilt from scratch below,
# so they follow automatically.
RETIRE_SERIES=("golang-1.")
retire_old_series() {
    # retire_old_series <dist>
    local dist=$1 prefix staged dsc name src
    for prefix in "${RETIRE_SERIES[@]}"; do
        staged=""
        for dsc in "$current/src/$dist/${prefix}"*.dsc; do
            [[ -e "$dsc" ]] || continue
            name=$(basename "$dsc"); staged="${name%%_*}"
        done
        [[ -n "$staged" ]] || continue
        for src in $(aptsmith --dbdir "$reprepro_dir/db" --confdir "$reprepro_dir/conf" \
                       --list-format '${$source}\n' listfilter "$dist" "\$Source (% ${prefix}*)" \
                       2>/dev/null | sort -u); do
            [[ "$src" == "$staged" ]] && continue
            echo "  Retiring $src from $dist (superseded by $staged)"
            aptsmith --dbdir "$reprepro_dir/db" --confdir "$reprepro_dir/conf" \
                     --export=never removesrc "$dist" "$src" \
                || echo "retire:$dist:$src" >> "$FAILURES_FILE"
        done
    done
}
try_include_free() { try_include_in "$reprepro_free_dir" free "$@"; }

export_suite_in() {
    # export_suite_in <reprepro-dir> <lane> <dist>
    local rdir=$1 lane=$2 dist=$3
    if aptsmith --dbdir "$rdir/db" --confdir "$rdir/conf" export "$dist"; then
        return 0
    fi
    echo "  !! FAILED ${lane} export ${dist}" | tee -a "$FAILURES_FILE"
    return 0
}

cd apt

for dist in "${DISTS[@]}"; do
    echo "Processing distribution: $dist"

    # A dist-agnostic .deb is one file in deb/common/ linked from every suite
    # that serves it (download_bin.sh). Including the real path into each suite
    # stores it once in the pool: reprepro keys the pool by filename+checksum.
    mapfile -t debs < <(staged "$current/deb/$dist/"*deb)
    if [[ ${#debs[@]} -gt 0 ]]; then
        include_debs_in "$reprepro_dir" main "$dist" "${debs[@]}"
    else
        echo "  No .deb files for $dist, skipping."
    fi

    # Per-suite sources (src/*~<dist>.dsc) and dist-agnostic ones: src/<dist>/
    # *.dsc link into src/common/, where the orig and debian tarballs live;
    # reprepro looks for them next to the .dsc path it is given, hence the
    # real path.
    mapfile -t dscs < <(staged "$current/src/"*~${dist}.dsc "$current/src/$dist/"*.dsc)
    if [[ ${#dscs[@]} -gt 0 ]]; then
        include_dscs_in "$reprepro_dir" main "$dist" "${dscs[@]}"
    else
        echo "  No .dsc files for $dist, skipping."
    fi

    retire_old_series "$dist"

    export_suite_in "$reprepro_dir" main "$dist"

    cd "dists/$dist"
    cat Release | gpg -s --default-key "$GPG_KEY" -abs > Release.gpg
    cd - > /dev/null
done

for alias in "${ALIASES[@]}"; do
    echo "Pulling alias distribution: $alias"
    # pull adds and upgrades but never drops what left the source suite, so
    # empty the alias first (unexported) to make it an exact copy. The pool
    # files stay, as the source suite still references them.
    aptsmith --dbdir "$reprepro_dir/db" --confdir "$reprepro_dir/conf" \
             --export=never removematched "$alias" '*' > /dev/null
    try_include pull "$alias"
    export_suite_in "$reprepro_dir" main "$alias"
    cd "dists/$alias"
    cat Release | gpg -s --default-key "$GPG_KEY" -abs > Release.gpg
    cd - > /dev/null
done

cd "$current"

# --- Free lane: staged under free/, indexed into apt-free (own reprepro db) ---
reprepro_free_dir="$current/reprepro-free"
if ls "$current/free/deb/"*/*deb >/dev/null 2>&1 || ls "$current/free/src/"*.dsc >/dev/null 2>&1; then
    mkdir -p "$reprepro_free_dir/db" "$current/apt-free"
    cd "$current/apt-free"

    for dist in "${DISTS[@]}"; do
        echo "Processing free-lane distribution: $dist"

        mapfile -t debs < <(staged "$current/free/deb/$dist/"*deb)
        if [[ ${#debs[@]} -gt 0 ]]; then
            include_debs_in "$reprepro_free_dir" free "$dist" "${debs[@]}"
        else
            echo "  No free-lane .deb files for $dist, skipping."
        fi

        mapfile -t dscs < <(staged "$current/free/src/"*~${dist}.dsc "$current/free/src/$dist/"*.dsc)
        if [[ ${#dscs[@]} -gt 0 ]]; then
            include_dscs_in "$reprepro_free_dir" free "$dist" "${dscs[@]}"
        else
            echo "  No free-lane .dsc files for $dist, skipping."
        fi

        export_suite_in "$reprepro_free_dir" free "$dist"

        if [ -f "dists/$dist/Release" ]; then
            cd "dists/$dist"
            cat Release | gpg -s --default-key "$GPG_KEY" -abs > Release.gpg
            cd - > /dev/null
        fi
    done

    cd "$current"
fi

if [ -s "$FAILURES_FILE" ]; then
    echo ""
    echo "=============================================================="
    echo "INDEXED WITH FAILURES — the following includes were rejected:"
    cat "$FAILURES_FILE"
    echo ""
    echo "Everything else was indexed and will be published. The usual"
    echo "cause is an .orig.tar.gz that differs from the copy already in"
    echo "the pool for that upstream version; see the repack note in the"
    echo "packaging repo's build_src.sh. To replace a stale source:"
    echo "  aptsmith --dbdir reprepro/db --confdir reprepro/conf \\"
    echo "           removesrc <suite> <source-name> <version>"
    echo "=============================================================="
    echo "Done (with failures)."
    # Non-zero so systemd marks the unit failed and OnFailure= notifies.
    # auto_publish.sh still publishes everything that indexed cleanly.
    exit 1
fi

echo "Done."
