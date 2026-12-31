# Build machine: how deb.griffo.io is built, signed and published

The mirror is split across two machines:

| Machine | Role |
|---|---|
| **Build machine** (a home server) | Downloads releases, builds the apt indexes with [aptsmith](https://github.com/dariogriffo/aptsmith), **signs them**, and pushes the result to the web server. It holds the signing key. |
| **Web server** | Serves `deb.griffo.io` and `deb-free.griffo.io`, swaps each pushed tree in atomically, watches upstreams and triggers the GitHub builds, and regenerates the website. It does **not** hold the signing key. |

The signing key never needs to be on a machine that is reachable from the
internet. A compromise of the web server cannot sign packages.

## The units in this folder

All are **user** units (`systemctl --user`) running as an ordinary user on the
build machine, with `loginctl enable-linger` so they run without a login.

| Unit | When | What it runs |
|---|---|---|
| `auto_publish.timer` / `.service` | every 30 min | `auto_publish.sh`: checks every packaging repo for a new release, stages it, rebuilds and signs the indexes, publishes. |
| `upstream_pickup.timer` / `.service` | every 5 min | `upstream_watch.py --pickup-only`: when one of our packaging repos has a release newer than what was published, it starts `auto_publish.sh` at once instead of waiting for the 30-minute timer. |
| `free_refresh.timer` / `.service` | daily | `free_refresh.sh`: advances the free lane (`deb-free.griffo.io`) and publishes it. |

Each service runs `git pull --ff-only` on `main` first, so the build machine
always runs the scripts in this repository.

## How a release reaches users

1. **Upstream releases.** The web server's `upstream_watch.py` (every 5 min)
   notices it, waits for it to settle, and dispatches the packaging repo's
   GitHub workflow, which builds the `.deb`s and publishes a GitHub release.
2. **Pickup.** The build machine's `upstream_pickup` sees the new release and
   runs `auto_publish.sh`.
3. **Stage and index.** `auto_publish.sh` runs the tool's `update_<name>.sh`
   (download into `deb/` and `src/`), records what it staged in `.staged/`,
   then `generate_index.sh` rebuilds the indexes with aptsmith and signs them.
4. **Publish.** `publish.sh` (with `PUBLISH_MODE=remote`) copies `apt/` and
   `apt-free/` to the web server over SSH, pool before dists, then asks the
   web server to swap the new tree in (`sync_apt.sh`, an atomic A/B symlink
   swap). Finally it checks that the live `InRelease` files are exactly the ones
   signed on the build machine.
5. **Markers.** Once the publish succeeds, `auto_publish.sh` advances
   `.versions/<name>` and `publish.sh markers` copies `.versions/` to the web
   server, whose site refresh reads it to update the website.

## `PUBLISH_MODE`

`publish.sh` is the only place that decides where a result goes:

| Mode | Use |
|---|---|
| `local` | the machine that builds also serves (the old single-server setup) |
| `remote` | the build machine pushes to the web server (current setup) |
| `none` | build and sign, publish nothing (used to verify a new build machine against the live mirror) |

`remote` reads `PUBLISH_HOST`, `PUBLISH_ROOT` (default
`/home/dario/debian.griffo.io`) and `PUBLISH_SSH_KEY` from the unit.

## On the web server

- Its own `auto_publish.timer` and `free_refresh.timer` are disabled.
- A `.publish-elsewhere` file in the mirror checkout makes `upstream_watch.py`
  skip pickup there; it keeps detecting upstreams and dispatching builds.
- The build machine logs in as the mirror's ordinary (non-root) user, with an
  SSH key accepted only from the build machine's address and with forwarding
  disabled. The swap itself runs as root through a passwordless sudo rule for
  `sync_apt.sh`.

## Indexer: aptsmith

`generate_index.sh` and `verify_staging.py` run
[aptsmith](https://github.com/dariogriffo/aptsmith), installed from this
archive (`apt install aptsmith`). It writes the same repository reprepro wrote
(same `pool/`, same index files, same signatures; checked against reprepro on
real releases before the switch), in a few minutes instead of half an hour.
Its database lives in `reprepro/db` and `reprepro-free/db`; the directory
names are kept from reprepro, as is `conf/`.

A new machine builds the database from the published trees:

```
cd apt      && aptsmith --dbdir ../reprepro/db      --confdir ../reprepro/conf      import
cd apt-free && aptsmith --dbdir ../reprepro-free/db --confdir ../reprepro-free/conf import
```

## Setting up a build machine

1. Install `aptsmith` (see above), `gnupg`, `rsync`, `gh` (authenticated, read access is
   enough), `dpkg-dev`, `python3`.
2. Import the signing key into the user's GnuPG keyring.
3. Clone this repository and bring in the two private scripts that are not
   tracked here (`auto_publish.sh`, `sync_apt.sh`; see `.gitignore`).
4. Copy the current mirror tree from the web server, so the indexer's
   database matches what is live.
5. Create an SSH key for publishing and authorize it on the web server.
6. Copy the units: `cp systemd-builder/*.{service,timer} ~/.config/systemd/user/`,
   adjust the paths and `PUBLISH_HOST`, then
   `systemctl --user daemon-reload` and enable the three timers.
7. Run with `PUBLISH_MODE=none` first and compare the signed indexes with the
   live ones before switching to `remote`.

## Rollback to the web server publishing

Only possible while the web server still has the signing key:

1. On the build machine: `systemctl --user disable --now auto_publish.timer free_refresh.timer upstream_pickup.timer`.
2. On the web server: remove `.publish-elsewhere` and re-enable its
   `auto_publish.timer` and `free_refresh.timer`.

## What is deliberately not in this repository

The signing key, SSH keys, addresses, and the two server-local scripts
(`sync_apt.sh`, `auto_publish.sh`) that run on the servers. Everything else
that builds, signs and publishes the mirror is here.
