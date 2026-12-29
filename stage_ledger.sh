# stage_ledger.sh — sourced by download_bin.sh and download_src_file.sh.
#
# Keeps a per-package record of what an update_<pkg>.sh run staged, so that
# auto_publish.sh can prove afterwards that every staged file still exists and
# reached the index (verify_staging.py).
#
# Active only when auto_publish.sh exports STAGE_MANIFEST (and STAGE_ROOT,
# STAGE_CACHE). Run by hand, the download scripts behave exactly as before.
#
#   ledger_record <path>          note a staged file (path relative to $PWD);
#                                 only paid-lane paths ($STAGE_ROOT/deb, /src)
#   ledger_listed <repo> <tag> <asset>
#                                 true if the GitHub release <tag> of <repo>
#                                 has an asset with that exact name
#   ledger_error <message>        record a failure; auto_publish.sh treats the
#                                 package's run as failed and retries it

ledger_active() { [ -n "${STAGE_MANIFEST:-}" ] && [ -z "${RELEASE_BASE_URL:-}" ]; }

ledger_record() {
    ledger_active || return 0
    local path="$PWD/$1"
    case "$path" in
        # relative to the mirror root, so a copy of the mirror elsewhere
        # (another machine, another path) still reads its ledgers
        "$STAGE_ROOT"/deb/*|"$STAGE_ROOT"/src/*) printf '%s\n' "${path#"$STAGE_ROOT"/}" >> "$STAGE_MANIFEST" ;;
    esac
    return 0
}

ledger_error() {
    ledger_active || return 0
    echo "  [ERROR]  $*" >&2
    printf '%s\n' "$*" >> "${STAGE_MANIFEST}.errors"
}

# Asset names of one release, fetched once per run and cached. A failed lookup
# is itself an error: without the list a missing file cannot be told apart
# from one the release never had.
ledger_assets() {
    local repo=$1 tag=$2
    local cache="${STAGE_CACHE}/${repo}@${tag}"
    if [ ! -f "$cache" ]; then
        local id
        id=$(gh api "repos/dariogriffo/${repo}/releases/tags/${tag}" -q .id 2>/dev/null) \
            && gh api --paginate "repos/dariogriffo/${repo}/releases/${id}/assets?per_page=100" \
                   -q '.[].name' > "${cache}.part" 2>/dev/null \
            && mv "${cache}.part" "$cache" \
            || { rm -f "${cache}.part"; ledger_error "cannot list assets of ${repo} ${tag}"; return 1; }
    fi
    printf '%s\n' "$cache"
}

ledger_listed() {
    ledger_active || return 1
    local cache
    cache=$(ledger_assets "$1" "$2") || return 0   # unknown: treat as listed, so the miss is an error
    grep -qxF -- "$3" "$cache"
}
