#!/bin/bash
set -euo pipefail

# Mirror of update_ghostty.sh for the weekly nightly channel. Release layout:
#   repo        : dariogriffo/ghostty-weekly-debian
#   tag name    : <UPSTREAM_VERSION>-<BUILD_VERSION>
#                 e.g. 1.3.2.dev.20260418-1
#   asset files : <pkg>_<UPSTREAM_VERSION>-<BUILD_VERSION>.<dist>_<arch>.deb
#                 e.g. ghostty-tip_1.3.2.dev.20260418-1.forky_amd64.deb
#
# UPSTREAM_VERSION is composed as `<APP_BASE>.<APP_PRE>.<BUILD_DATE>` — dots
# throughout, no tilde — matching what the upstream build pipeline uploads.
#
# Usage:
#   ./update_ghostty_weekly.sh <tag>                               e.g. 1.4.1.dev.20261204-1
#   ./update_ghostty_weekly.sh <build_date> <app_version> [build]  e.g. 20261204 1.4.1-dev 1
#
# auto_publish.sh runs this unattended with the first form: the release tag has
# no '+', so it calls `./update_ghostty_weekly.sh <tag> 1` and the trailing 1 is
# ignored. (It used to be update_ghostty_tip.sh, which auto_publish.sh skips by
# name as a hand-run *_tip channel; the new name puts it in the generic loop.)

REPO=ghostty-weekly-debian

if [[ "$1" =~ ^[0-9][0-9A-Za-z.]*\.[0-9]{8}-[0-9]+$ ]]; then
  TAG=$1
  UPSTREAM_VERSION=${TAG%-*}
  BUILD_VERSION=${TAG##*-}
else
  BUILD_DATE=$1                    # YYYYMMDD, e.g. 20260418
  APP_VERSION=$2                   # upstream build.zig.zon .version, e.g. 1.3.2-dev
  BUILD_VERSION=${3:-1}

  # Translate SemVer "X.Y.Z-dev" into the dotted form used in the release tag
  # and asset filenames: "X.Y.Z.dev.YYYYMMDD". If upstream ever ships without
  # a prerelease suffix, fall back to "X.Y.Z.tip.YYYYMMDD".
  if [[ "$APP_VERSION" == *-* ]]; then
    UPSTREAM_VERSION="${APP_VERSION%%-*}.${APP_VERSION#*-}.${BUILD_DATE}"
  else
    UPSTREAM_VERSION="${APP_VERSION}.tip.${BUILD_DATE}"
  fi
  TAG="${UPSTREAM_VERSION}-${BUILD_VERSION}"
fi

declare -a PKGS=(ghostty-tip libghostty-vt0-tip libghostty-vt-dev-tip)
declare -a DISTS=(trixie forky sid)
ARCH=amd64

# Download every asset into a staging directory first. Only when all of them
# arrived are the old tip files replaced, so a missing asset (a half-published
# or mistyped release) fails the run and leaves the mirror's current tip alone.
STAGE=$(mktemp -d .ghostty-tip-stage.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT

for DIST in "${DISTS[@]}"; do
  mkdir -p "${STAGE}/${DIST}"
  for PKG in "${PKGS[@]}"; do
    FILE="${PKG}_${UPSTREAM_VERSION}-${BUILD_VERSION}.${DIST}_${ARCH}.deb"
    URL="https://github.com/dariogriffo/${REPO}/releases/download/${TAG}/${FILE}"
    if ! wget -q "${URL}" -O "${STAGE}/${DIST}/${FILE}"; then
      echo "❌ ${TAG}: could not download ${FILE}" >&2
      exit 1
    fi
  done
done

# Delete only tip artifacts. Trailing underscore anchors each name so
# e.g. `ghostty-tip_*` does NOT match `ghostty_*` (stable).
find deb/ -mindepth 2 -type f \( \
    -name "ghostty-tip_*.deb" \
    -o -name "libghostty-vt0-tip_*.deb" \
    -o -name "libghostty-vt-dev-tip_*.deb" \
  \) -delete

for DIST in "${DISTS[@]}"; do
  mkdir -p "deb/${DIST}"
  mv "${STAGE}/${DIST}/"*.deb "deb/${DIST}/"
done
echo "✅ ghostty tip ${TAG} staged for trixie, forky and sid"
