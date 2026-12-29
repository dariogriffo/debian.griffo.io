#!/bin/bash
#
# download_bin.sh — fetch one binary package from a packaging repo's GitHub
# release and stage it under deb/ for the given suites. The six
# download_*_file.sh scripts are thin wrappers that only pick the suite list.
#
#   download_bin.sh <repo> <package_version> <build_version> <package_name> \
#                   <architectures> <debian|ubuntu> <suite>...
#
# Env:
#   RELEASE_VERSION  version in the release tag when it differs from the
#                    package version (zig-oldstable); default <package_version>
#   RELEASE_BUILD    build in the release tag when it differs from the
#                    package's revision (tree-sitter grammars: one release,
#                    each package its own revision); default <build_version>
#   DIST_TAG         tag after the ~ in dist-agnostic names; default griffo
#   EXCLUDE          "suite:arch" pairs to skip, e.g. "bookworm:riscv64 jammy:riscv64"
#                    for a build whose glibc floor only some suites meet
#   RELEASE_BASE_URL override the release download URL (tests only)
#
# Two release layouts are understood, newest first:
#
#  1. Dist-agnostic: <pkg>_<ver>-<build>~griffo_<arch>.deb — one file for every
#     suite. The ~ keeps it below the distro's own <ver>-<build> so an official
#     package of the same version wins; the fixed tag replaces ~<suite>. GitHub
#     mangles ~ to . here too, so the .griffo spelling is tried next and saved
#     back under the ~ name. Downloaded once into deb/common/ and symlinked into
#     deb/<suite>/ for each suite given. reprepro's pool is keyed by
#     filename+checksum, so including the same file into eight suites stores it
#     once; the links are the per-suite view generate_index.sh walks.
#  2. Per-suite (legacy): <pkg>_<ver>-<build>~<suite>_<arch>[_ubu].deb saved
#     into deb/<suite>/. GitHub mangles ~ to . in asset names, so the . spelling
#     is tried next (and saved back under the ~ name); the oldest repos still
#     use +<suite>.
#
# A packaging repo switches layouts simply by releasing agnostic assets;
# nothing here keeps a list of who has migrated.
#
# Before downloading, every other version of <package_name> staged under deb/
# is removed (files and links; the "<name>_" anchor keeps ghostty_* from
# matching ghostty-tip_*), then dangling links are pruned. The update_*.sh
# scripts' own `find -type f -delete` lines don't see symlinks, so this is
# where a previous version's links go away.

REPO=$1
PACKAGE_VERSION=$2
BUILD_VERSION=$3
PACKAGE_NAME=$4
IFS=',' read -r -a ARCHS <<< "${5:-amd64}"
FLAVOUR=$6
shift 6
SUITES=("$@")

if [ -z "$REPO" ] || [ -z "$PACKAGE_VERSION" ] || [ -z "$BUILD_VERSION" ] \
   || [ -z "$PACKAGE_NAME" ] || [ ${#SUITES[@]} -eq 0 ]; then
    echo "usage: $0 <repo> <version> <build> <package> <archs> <debian|ubuntu> <suite>..." >&2
    exit 2
fi

case "$FLAVOUR" in
    debian) SUFFIX="" ;;
    ubuntu) SUFFIX="_ubu" ;;
    *) echo "$0: flavour must be debian or ubuntu, got '$FLAVOUR'" >&2; exit 2 ;;
esac

RELEASE_VERSION=${RELEASE_VERSION:-$PACKAGE_VERSION}
RELEASE_BUILD=${RELEASE_BUILD:-$BUILD_VERSION}
BASE_URL=${RELEASE_BASE_URL:-https://github.com/dariogriffo/${REPO}/releases/download/${RELEASE_VERSION}%2B${RELEASE_BUILD}}
CURRENT="${PACKAGE_NAME}_${PACKAGE_VERSION}-${BUILD_VERSION}"
DIST_TAG=${DIST_TAG:-griffo}
TAG="${RELEASE_VERSION}+${RELEASE_BUILD}"
. "$(dirname "$0")/stage_ledger.sh"

excluded() {
    case " ${EXCLUDE:-} " in
        *" $1:$2 "*) return 0 ;;
    esac
    return 1
}

mkdir -p deb/common
for suite in "${SUITES[@]}"; do
    mkdir -p "deb/${suite}"
done

# Other versions of this package, whatever the layout, then dangling links.
find deb -mindepth 2 -maxdepth 2 \( -type f -o -type l \) -name "${PACKAGE_NAME}_*" \
     ! -name "${CURRENT}_*" ! -name "${CURRENT}[~.+]*" -delete
find deb -mindepth 2 -maxdepth 2 -xtype l -delete

for ARCH in "${ARCHS[@]}"; do
    AGNOSTIC="${CURRENT}~${DIST_TAG}_${ARCH}.deb"

    # The debian and ubuntu wrappers run back to back for the same release, so
    # the second one finds the file already in common/ and only adds links.
    if [ ! -f "deb/common/${AGNOSTIC}" ]; then
        for asset in "${AGNOSTIC}" "${CURRENT}.${DIST_TAG}_${ARCH}.deb"; do
            if wget -nv -O "deb/common/${AGNOSTIC}.part" "${BASE_URL}/${asset}" 2>/dev/null; then
                mv "deb/common/${AGNOSTIC}.part" "deb/common/${AGNOSTIC}"
                break
            fi
            rm -f "deb/common/${AGNOSTIC}.part"
        done
    fi

    if [ -f "deb/common/${AGNOSTIC}" ]; then
        for suite in "${SUITES[@]}"; do
            excluded "$suite" "$ARCH" && continue
            ln -sfn "../common/${AGNOSTIC}" "deb/${suite}/${AGNOSTIC}"
            echo "  [LINK]   deb/${suite}/${AGNOSTIC} -> common"
            ledger_record "deb/${suite}/${AGNOSTIC}"
        done
        continue
    fi
    if ledger_listed "$REPO" "$TAG" "${AGNOSTIC}" \
       || ledger_listed "$REPO" "$TAG" "${CURRENT}.${DIST_TAG}_${ARCH}.deb"; then
        ledger_error "${REPO} ${TAG}: ${AGNOSTIC} is in the release but did not download"
        continue
    fi

    # Legacy per-suite assets. Each is fetched to <name>.part and renamed only
    # when complete, under the name reprepro expects (~ for the GitHub . form).
    for suite in "${SUITES[@]}"; do
        excluded "$suite" "$ARCH" && continue
        TILDE_NAME="${CURRENT}~${suite}_${ARCH}${SUFFIX}.deb"
        DOT_NAME="${CURRENT}.${suite}_${ARCH}${SUFFIX}.deb"
        PLUS_NAME="${CURRENT}+${suite}_${ARCH}${SUFFIX}.deb"
        saved=""
        for pair in "${TILDE_NAME}:${TILDE_NAME}" "${DOT_NAME}:${TILDE_NAME}" "${PLUS_NAME}:${PLUS_NAME}"; do
            asset=${pair%%:*}; dest=${pair#*:}
            if wget -nv -O "deb/${suite}/${dest}.part" "${BASE_URL}/${asset}" 2>/dev/null; then
                mv "deb/${suite}/${dest}.part" "deb/${suite}/${dest}"
                echo "  [OK]     deb/${suite}/${dest}"
                saved=$dest
                break
            fi
            rm -f "deb/${suite}/${dest}.part"
        done
        if [ -n "$saved" ]; then
            ledger_record "deb/${suite}/${saved}"
        elif ledger_listed "$REPO" "$TAG" "$TILDE_NAME" || ledger_listed "$REPO" "$TAG" "$DOT_NAME" \
             || ledger_listed "$REPO" "$TAG" "$PLUS_NAME"; then
            ledger_error "${REPO} ${TAG}: ${TILDE_NAME} is in the release but did not download"
        fi
    done
done
