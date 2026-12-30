#!/bin/bash
#
# publish.sh — make the freshly indexed apt/ and apt-free/ trees live.
# Called by auto_publish.sh and free_refresh.sh after generate_index.sh, while
# they hold the publish lock.
#
# PUBLISH_MODE (environment, default "local"):
#   local   this machine serves the mirror: sudo sync_apt.sh (atomic A/B swap
#           into /var/www). What the web server has always done.
#   remote  this machine builds and signs; the web server only serves.
#           rsync apt/ and apt-free/ to PUBLISH_HOST:PUBLISH_ROOT, then run
#           sync_apt.sh there (same atomic A/B swap), then check that the live
#           InRelease files are the ones signed here.
#   none    shadow run: build and sign, publish nothing.
#
# remote mode also reads:
#   PUBLISH_HOST      ssh destination, e.g. dario@100.85.141.110 (required)
#   PUBLISH_ROOT      mirror checkout on the web server
#                     (default /home/dario/debian.griffo.io)
#   PUBLISH_SSH_KEY   private key for that login (optional)
#
# After a remote publish the .versions/ markers are copied too: the web
# server's site refresh reads them to learn what was published.
#
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="${PUBLISH_MODE:-local}"
# "./publish.sh markers": only copy .versions/ (remote mode; a no-op in the
# others). auto_publish.sh writes the markers after the publish succeeds, so
# it calls this once they are written.
ACTION="${1:-publish}"
case "$ACTION" in
  publish|markers) ;;
  *) echo "usage: publish.sh [markers]" >&2; exit 2 ;;
esac
if [[ "$ACTION" == markers && "$MODE" != remote ]]; then
  exit 0
fi

log() { printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*"; }

case "$MODE" in
  local)
    exec sudo "${SCRIPT_DIR}/sync_apt.sh"
    ;;
  none)
    log "PUBLISH_MODE=none: nothing published (shadow run)."
    exit 0
    ;;
  remote)
    ;;
  *)
    log "publish.sh: unknown PUBLISH_MODE '${MODE}' (local, remote or none)" >&2
    exit 2
    ;;
esac

HOST="${PUBLISH_HOST:?PUBLISH_MODE=remote needs PUBLISH_HOST}"
ROOT="${PUBLISH_ROOT:-/home/dario/debian.griffo.io}"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30)
[[ -n "${PUBLISH_SSH_KEY:-}" ]] && SSH+=(-o IdentitiesOnly=yes -i "$PUBLISH_SSH_KEY")

push_markers() {
  # The site refresh on the web server reads ${ROOT}/.versions to learn what
  # was published. No --delete: a stale marker there is harmless.
  if [[ -d "${SCRIPT_DIR}/.versions" ]]; then
    log "push .versions"
    rsync -a -e "${SSH[*]}" "${SCRIPT_DIR}/.versions/" "${HOST}:${ROOT}/.versions/"
  fi
}
if [[ "$ACTION" == markers ]]; then
  push_markers
  exit 0
fi

# The web server's copy is not served directly: sync_apt.sh copies it into
# the inactive slot and swaps the symlink, so users see either the old tree
# or the new one, never a mix. Pool files go before dists all the same, so
# even this staging copy never names a file it does not hold.
for lane in apt apt-free; do
  [[ -d "${SCRIPT_DIR}/${lane}" ]] || continue
  log "push ${lane}/pool"
  rsync -aH --delete -e "${SSH[*]}" "${SCRIPT_DIR}/${lane}/pool/" "${HOST}:${ROOT}/${lane}/pool/"
  log "push ${lane}/dists"
  rsync -aH --delete -e "${SSH[*]}" "${SCRIPT_DIR}/${lane}/dists/" "${HOST}:${ROOT}/${lane}/dists/"
  # anything else at the top of the lane (there is normally nothing)
  rsync -aH --delete --exclude=/pool --exclude=/dists -e "${SSH[*]}" \
    "${SCRIPT_DIR}/${lane}/" "${HOST}:${ROOT}/${lane}/"
done

log "swap on ${HOST}"
"${SSH[@]}" "$HOST" "sudo -n ${ROOT}/sync_apt.sh" > /dev/null

# What is live must be what was signed here.
local_sums=$(cd "$SCRIPT_DIR" && sha256sum apt/dists/*/InRelease apt-free/dists/*/InRelease 2>/dev/null | sort -k2)
live_sums=$("${SSH[@]}" "$HOST" \
  "cd /var/www/debian.griffo.io && sha256sum apt/dists/*/InRelease | sort -k2;
   cd /var/www/deb-free.griffo.io && sha256sum apt/dists/*/InRelease | sed 's| apt/| apt-free/|' | sort -k2" | sort -k2)
if [[ "$local_sums" != "$live_sums" ]]; then
  log "publish.sh: live InRelease files differ from the ones signed here" >&2
  diff <(echo "$local_sums") <(echo "$live_sums") >&2 || true
  exit 1
fi
log "live InRelease files match ($(echo "$local_sums" | wc -l) suites)"

# Markers as they stand (free_refresh.sh); auto_publish.sh pushes them again
# with "markers" once it has written the new ones.
push_markers
