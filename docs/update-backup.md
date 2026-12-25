# Updating and backing up

**Back up before every update.** A newer server may change the database at its
first start, and the older image then cannot read it. The way back is the
backup.

## Backup

| what | where |
|---|---|
| accounts, history, rooms | the database: `pg_dump`, below |
| uploads | the volume `uploads` (ejabberd), `prosody` or `openfire`; in a cluster `UPLOAD_DIR` |
| settings, secrets, keys | `state/<domain>/` |
| the parts that are on | the volumes `mux` (and each `mux-<domain>`), `tackygram`, `deltagram`, `matrigram` |

```sh
C="docker compose --env-file state/<domain>/compose.env"
$C exec -T postgres pg_dump -Fc -U ejabberd -d ejabberd > ejabberd-before-update.dump
make down DOMAIN=<domain>
docker run --rm -v <project>_uploads:/v:ro -v "$PWD:/b:z" \
    docker.io/library/python:3-slim tar -C /v -cf /b/uploads.tar .      # the same for each other volume
sudo tar --numeric-owner -cpf state.tar state/<domain>                  # rootless Podman: podman unshare tar ...
make up DOMAIN=<domain>
```

- The files hold every message and secret. Keep them where nobody else reads
  them.
- The database and its user are named after the server (`ejabberd`, `prosody`,
  `openfire`) unless you set `SQL_DATABASE` and `SQL_USER`. Back up a
  PostgreSQL of your own by your own means.
- `<project>` is `COMPOSE_PROJECT_NAME` in `compose.env`.
- Keep `state/<domain>/tackygram/key` apart from the volume `tackygram`. The
  volume opens nothing without the key, and without it every user links
  Telegram again.
- With `CERTS=acme` ejabberd keeps the certificate and the ACME account key in
  the volume `database`. Nothing else in that volume lasts.

## Restoring the database

**This throws away what is in the database now.** The deployment must run the
image the backup was made with (`IMAGE=` at `make env`). With the bundled
PostgreSQL:

```sh
C="docker compose --env-file state/<domain>/compose.env"
$C stop ejabberd
$C exec -T postgres sh -c 'dropdb -U ejabberd --force ejabberd && createdb -U ejabberd ejabberd'
$C exec -T postgres pg_restore -U ejabberd -d ejabberd --exit-on-error < ejabberd-before-update.dump
make up DOMAIN=<domain>
```

This was run on ejabberd. To put a volume back, stop the containers, empty it,
and unpack its tar with `tar -C /v -xpf` in the same kind of container.

Openfire can also go back to 20261225.2 on the database as it is. Tell it first
that nobody is a "member" of a personal node, a word the older image cannot
read: without this, bookmarks, keys and pictures of whoever shared something
with a named contact do not load there. The contact keeps his access:

```sh
$C stop openfire
$C exec -T postgres psql -U openfire -d openfire \
    -c "UPDATE ofPubsubAffiliation SET affiliation='none' WHERE affiliation='member'"
```

## Updating

```sh
make update DOMAIN=<domain>
```

This fetches every image the deployment names and runs `make up`. It brings
the fixes of the parts' release lines, whose tags move. `make up` alone fetches
only what is missing.

The server's own image is named by a release's tag, which never moves. A newer
server is a newer name:

```sh
git fetch --tags
git checkout <the newer tag>
make env DOMAIN=<domain> IP=<address> IMAGE=dev.another.im/another-im/anotherim-server:<the newer tag>
make up DOMAIN=<domain>
```

A deployment keeps every image it names until you give another. Run from a
newer tree, `make env` and `make show` say which images are behind and print
the commands. Follow them: a newer image may be a security release, as MUX
0.3.3 was.

An image built on the machine with `make image` is on no registry, and `make
update` stops at it. Build it anew, then `make up`.

## Images

| image | setting | default, under `dev.another.im/another-im/` |
|---|---|---|
| the server | `IMAGE` | `anotherim-server:<release>`, `anotherim-server-prosody:<release>`, `anotherim-server-openfire:<release>` |
| apushd | `APUSHD_IMAGE` | `apushd:0.5` (0.5.3 now) |
| tackygram | `TACKYGRAM_IMAGE` | `tackygram:0.6` (0.6.6 now) |
| MUX | `MUX_IMAGE` | `mux:0.3` (0.3.4 now); with `ROOMS=mux` `mux:0.4.0-rc1`, a pre-release |
| deltagram, matrigram | `DELTAGRAM_IMAGE`, `MATRIGRAM_IMAGE` | none yet ([not-yet.md](not-yet.md)) |
| PostgreSQL 17 | `POSTGRES_IMAGE` | Docker's own, 17.12 by digest |
| the TURN server of Prosody and Openfire | `TURN_IMAGE` | ProcessOne's eturnal 1.12.3 by digest |

`make image [SERVER=prosody|openfire]` builds the server's. `make publish`
pushes it, from a tree at a release tag alone, after `docker login
dev.another.im`. The parts' images are built in their own repositories.

## Releases and tags

- A release is a tag `YYYYMMDD.N`. Its image has that tag and no other.
- `:latest` is still the image of the 0.1 line. Never use it for a deployment
  of this line.
- 0.1.0 and 0.1.1 are another line. They keep accounts in mnesia and the
  archive in SQLite; this line keeps both in PostgreSQL. Neither image starts
  on the other's deployment.
- A 0.1.x deployment you leave alone goes on working. Let its `IMAGE` say
  `...:0.1`, the tag that line's fixes move; `:0.1.0` and `:0.1.1` never move.
  Use the tree at `v0.1.1` for its `make env` and `make update`. This tree's
  `make env` refuses its state directory.
- To bring it over, follow [move-from-0.1.md](move-from-0.1.md). No image and
  no `make update` does it.
