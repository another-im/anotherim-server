# Updating and backing up

**Back up before every update.** A newer server may change the database at its
first start, and the older image then cannot read it. The way back is the
backup.

The commands here are the same for ejabberd, Prosody and Openfire. Paste these
lines first, with your domain, in the directory the deployment is run from:

```sh
D=chat.example.org
E=$(command -v podman >/dev/null && echo podman || echo docker)      # the engine, chosen as make does
P=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' state/$D/compose.env)
S=$(sed -n 's/^SERVER=//p' state/$D/compose.env)
TAR=docker.io/library/python:3-slim                                  # an image with tar
dc() { $E compose --env-file state/$D/compose.env "$@"; }
```

## Backup

It takes the database, every volume with data (uploads, MUX's rooms, Telegram's
links) and `state/<domain>/`. The server is away while the volumes are copied,
and comes back also when something fails.

```sh
B=backup/$(date +%Y%m%d-%H%M%S)
( set -e
  (umask 077; mkdir -p $B)
  dc exec -T postgres sh -c 'pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > $B/database.dump
  dc exec -T postgres pg_restore -f /dev/null < $B/database.dump
  V=$(dc config --volumes | grep -vE '^(postgres|logs|.*-tls)$')
  trap "make up DOMAIN=$D" EXIT
  make down DOMAIN=$D
  for v in $V; do
      $E volume inspect ${P}_$v >/dev/null
      $E run --rm -v ${P}_$v:/v:ro $TAR tar -C /v -cf - . > $B/$v.tar
      echo "$v: $(tar -tf $B/$v.tar | grep -vc '/$' || true) files"
  done
  $E run --rm -v "$PWD/state/$D:/v:ro,z" $TAR tar -C /v -cf - . > $B/state.tar
  tar -tf $B/state.tar | grep -x ./secrets.env
  echo "THE BACKUP IS WHOLE: $B"
)
```

- **Without the line "THE BACKUP IS WHOLE" there is none.** Read the error
  above it. Look at the numbers of files too: 0 uploads is right only where
  nobody has sent a file.
- `backup/` holds every message and secret. Only you can enter it. Copy it to
  another machine.
- Keep `state/<domain>/tackygram/key` apart from the volume `tackygram`. The
  volume opens nothing without the key, and without it every user links
  Telegram again.
- A PostgreSQL of your own you back up by your own means; leave out the two
  lines with `postgres`.
- In a cluster the uploads are in `UPLOAD_DIR`: copy it too. Run this on the
  host with the bundled PostgreSQL; MUX's and the gateways' volumes are on the
  host they run on.
- The volume `database` is ejabberd's own. With `CERTS=acme` it has the
  certificate and the ACME account key, and nothing else that lasts.

## Restoring the database

The backup goes into a new database first, while the server runs. Only when it
is there whole does it take the place of the present one, which is kept under
the name `<database>_old`. A dump that is empty or cut changes nothing.

What was written since the backup is not in it. To go back to an older image,
check out its tag and give it to `make env` first (`IMAGE=`). In a cluster stop
the server on every other host first: `make down`.

```sh
B=backup/20261225-031500          # the one to restore
( set -e
  dc up -d --wait postgres
  dc exec -T postgres sh -c 'dropdb --if-exists --force -U "$POSTGRES_USER" "${POSTGRES_DB}_new"'
  dc exec -T postgres sh -c 'createdb -U "$POSTGRES_USER" "${POSTGRES_DB}_new"'
  dc exec -T postgres sh -c 'pg_restore -U "$POSTGRES_USER" -d "${POSTGRES_DB}_new" --single-transaction --exit-on-error' < $B/database.dump
  trap "make up DOMAIN=$D" EXIT
  dc stop $S
  dc exec -T postgres sh -c 'psql -v ON_ERROR_STOP=1 -1 -U "$POSTGRES_USER" -d postgres \
      -c "ALTER DATABASE \"$POSTGRES_DB\" RENAME TO \"${POSTGRES_DB}_old\"" \
      -c "ALTER DATABASE \"${POSTGRES_DB}_new\" RENAME TO \"$POSTGRES_DB\""'
  echo "THE DATABASE IS RESTORED from $B"
)
```

- **Without the line "THE DATABASE IS RESTORED" the server goes on with the data
  it had.**
- "database ... already exists": an older restore's `_old` is still there.
- Once all is well, days later, drop the old one:

  ```sh
  dc exec -T postgres sh -c 'dropdb -U "$POSTGRES_USER" "${POSTGRES_DB}_old"'
  ```

## Restoring a volume

It replaces what is in the volume. `v` is the name of its file in the backup:
`uploads` (Prosody `prosody`, Openfire `openfire`), `mux`, `tackygram`.

```sh
v=uploads
( set -e
  tar -tf $B/$v.tar >/dev/null
  trap "make up DOMAIN=$D" EXIT
  make down DOMAIN=$D
  $E run --rm -i -v ${P}_$v:/v $TAR sh -c 'find /v -mindepth 1 -delete && tar -C /v -xpf -' < $B/$v.tar
  echo "$v IS RESTORED"
)
```

## On a new host

Install as in the README up to `git checkout`, copy the backup there, and put
the state back **before** the lines at the head of this page:

```sh
D=chat.example.org
B=backup/20261225-031500
E=$(command -v podman >/dev/null && echo podman || echo docker)
(umask 077; mkdir -p state/$D)
$E run --rm -i -v "$PWD/state/$D:/v:z" docker.io/library/python:3-slim tar -C /v -xpf - < $B/state.tar
```

Then the lines at the head, "Restoring the database", and "Restoring a volume"
for each volume. If the address changed: `make env` with the new `IP`, `make
up`, and the DNS records.

Run by these very lines, with Podman: backup and restore on ejabberd, Prosody and
Openfire; on ejabberd also a volume, an empty and a cut dump, and "On a new host"
after everything was deleted, on the same machine. Not run: a second machine, a
cluster, Docker.

Openfire can also go back to 20261225.1 on the database as it is. Tell it first
that nobody is a "member" of a personal node, a word the older image cannot
read: without this, bookmarks, keys and pictures of whoever shared something
with a named contact do not load there. The contact keeps his access:

```sh
dc stop openfire
dc exec -T postgres psql -U openfire -d openfire \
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

`make env` belongs to it: it writes the deployment's files for the new tree. The
way back is the same three: the old tag's tree, `make env` with the old image,
`make up`.

The image is `anotherim-server-prosody` with Prosody and
`anotherim-server-openfire` with Openfire.

A deployment keeps every image it names until you give another. Run from a
newer tree, `make env` and `make show` say which images are behind and print
the commands. Follow them: a newer image may be a security release, as MUX
0.3.3 was.

An image built on the machine with `make image` is on no registry, and `make
update` stops at it. Build it anew, then `make up`.

## Coming from the 20261225 releases

1. **Back up**, as above.
2. **You have a compose file of your own that closes or narrows a part's
   ports?** Move those lines before you go on. The parts publish their ports
   themselves now: lines under `ejabberd:`, `prosody:` or `openfire:` do nothing
   any more, **and those ports are open on every address** until the lines stand
   under `mux:`, `tackygram:` or `turn:`. A `command:` of your own for
   `tackygram:` needs `-host <server>` ([telegram.md](telegram.md)).
3. The three commands of "Updating", with `make env` before `make up`. This
   first `make up` stops the whole deployment and starts it again, once. If you
   start with `docker compose ... up -d` by hand, run `make down` between.
4. **Who has sent more than 1 GiB of files sends no more** until you give room:
   [accounts.md](accounts.md), "The quotas".
5. The images of MUX, tackygram and apushd stay the ones you have. `make env`
   prints the commands for the newer ones.

Everything else that changed: [CHANGELOG.md](../CHANGELOG.md).

## Images

| image | setting | default, under `dev.another.im/another-im/` |
|---|---|---|
| the server | `IMAGE` | `anotherim-server:<release>`, `anotherim-server-prosody:<release>`, `anotherim-server-openfire:<release>` |
| apushd | `APUSHD_IMAGE` | `apushd:0.6.0-rc2` |
| tackygram | `TACKYGRAM_IMAGE` | `tackygram:0.7.0-rc2`, a pre-release; up to 20261225.1 `tackygram:0.6` |
| MUX | `MUX_IMAGE` | `mux:0.4.0-rc2`, a pre-release; up to 20261225.1 `mux:0.3` |
| the web client | `WEB_IMAGE` | `anotherim-js-web:0.11-rc2` |
| deltagram, matrigram | `DELTAGRAM_IMAGE`, `MATRIGRAM_IMAGE` | none yet ([not-yet.md](not-yet.md)) |
| PostgreSQL 17 | `POSTGRES_IMAGE` | Docker's own, 17.12 by digest |
| the TURN server of Prosody and Openfire | `TURN_IMAGE` | ProcessOne's eturnal 1.12.3 by digest |

`make image [SERVER=prosody|openfire]` builds the server's. `make publish`
pushes it, from a tree at a release tag alone, after `docker login
dev.another.im`. The parts' images are built in their own repositories.

## Releases and tags

- A release is a tag `YYYYMM.N`, 202612.1 the first. Its image has that tag
  and no other. 20261225.0 and 20261225.1 are older.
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
