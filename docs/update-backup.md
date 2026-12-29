# Updating and backing up

**Back up before every update.** A newer server may change the database at its
first start, and the older image then cannot read it. The way back is the
backup.

The commands here are the same for ejabberd, Prosody and Openfire. They are for
bash (type `bash` first if your shell is another). Paste these lines first, with your domain, in the directory the deployment is run from:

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
links, the mailboxes, Nextcloud's files; also of a part that is turned off) and
`state/<domain>/`. The server is away while the volumes are copied, and comes back
also when something fails. What it has taken by then is not lost: what a phone
has not had yet waits for it.

```sh
B=backup/$(date +%Y%m%d-%H%M%S)
( set -e
  (umask 077; mkdir -p $B)
  dc exec -T postgres sh -c 'pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > $B/database.dump
  dc exec -T postgres pg_restore -f /dev/null < $B/database.dump
  V=$($E volume ls -q | sed -n "s/^${P}_//p" | grep -vE '^(postgres|logs|.*-tls|.*-run)$')
  trap "make up DOMAIN=$D" EXIT
  make down DOMAIN=$D
  for v in $V; do
      $E volume inspect ${P}_$v >/dev/null
      $E run --rm -v ${P}_$v:/v:ro $TAR tar -C /v -S -cf - . > $B/$v.tar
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
- With one sign-on: `state/<domain>/sso/key` in it **makes everybody's password**
  ([sso.md](sso.md)). Guard a backup as you would guard those. If one got into
  other hands: `components/sso/ctl.sh <domain> new-key`.
- Keep `state/<domain>/tackygram/key` apart from the volume `tackygram`. The
  volume opens nothing without the key, and without it every user links
  Telegram again.
- The mail side is three volumes that belong together: `deltagram` (the
  gateway's store, sealed), `mailqueue` (mail on its way) and `mailboxes`. Keep
  `state/<domain>/deltagram/` apart from them: without `key` the store opens
  nothing and every Delta Chat contact is lost, without `dkim.pem` the DNS record
  has to change.
- A PostgreSQL of your own you back up by your own means; leave out the two
  lines with `postgres`.
- In a cluster the uploads are in `UPLOAD_DIR`: copy it too. Run this on the
  host with the bundled PostgreSQL; MUX's and the gateways' volumes are on the
  host they run on.
- The volume `database` is ejabberd's own. With `TLS_CERTS=acme` it has the
  certificate and the ACME account key, and nothing else that lasts.

## Restoring the database

The backup goes into a new database first, while the server runs. Only when it
is there whole does it take the place of the present one, which is kept under
the name `<database>_old`. A dump that is empty or cut changes nothing.

What was written since the backup is not in it. To go back to an older image,
do this first: check out its tree, put `state/<domain>/` back from the same backup
(as under "On a new host"), and give the image to `make env` (`IMAGE=`). **An older
tree cannot read the directory as 2026.12-5 or later has written it**: there `make env`
stops with "nothing is written: this state directory is of 2026.12-5 or later",
and the other commands at compose files that are not there. In a cluster stop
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

## Restoring volumes

It replaces what is in them. `V` names their files in the backup, one or
several: `uploads` (Prosody `prosody`, Openfire `openfire`), `mux`, `tackygram`,
`matrigram`.
The mail side's belong together: `V="deltagram mailqueue mailboxes"`, and
`webmail` where you have it. Mail that came after the backup goes with the
present ones, and mail that was on its way then is sent once more.
Nextcloud's go back together: [nextcloud.md](nextcloud.md).

**Not `rustfs`**: that is the store of every part that keeps files
([store.md](store.md)). One part's files are put back as below.

```sh
V=uploads
( set -e
  for v in $V; do tar -tf $B/$v.tar >/dev/null; done
  make down DOMAIN=$D
  for v in $V; do
      $E run --rm -i -v ${P}_$v:/v $TAR sh -c 'find /v -mindepth 1 -delete && tar -C /v -xpf -' < $B/$v.tar
      echo "$v IS RESTORED"
  done
  make up DOMAIN=$D
)
```

If one of them is not said to be restored, nothing is started, so that no part runs
on half of its data. Mend what the error says and run the block again.

## Restoring one part's files in RustFS

Each part has a bucket there: `upload`, the files sent in chats with
`UPLOAD_STORE=s3`; `nextcloud`, for which [its own page](nextcloud.md) has all the
lines. This puts one back and leaves the others as they are:

```sh
b=upload
( set -e
  tar -tf $B/rustfs.tar >/dev/null                  # all of it can be read
  tar -tf $B/rustfs.tar | grep -x "./$b/"
  trap "make up DOMAIN=$D" EXIT
  make down DOMAIN=$D
  $E run --rm -i -v ${P}_rustfs:/v $TAR sh -c "rm -rf /v/$b && tar -C /v -xpf - --no-recursion ./ --recursion ./$b" < $B/rustfs.tar
  echo "THE FILES IN $b ARE RESTORED"
)
```

A part knows its files by names it keeps elsewhere: put that back from the same
backup too. For `upload` it is the volume with the uploads, above. When the whole
volume `rustfs` was lost, do this for each bucket. A store elsewhere
(`S3_ENDPOINT`) is not in the backup.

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

If the backup was made with a release before 2026.12-5, now `make env DOMAIN=$D IP=<its address>`: the
settings have new names since, or compose's files are elsewhere.

Then the lines at the head, "Restoring the database", and "Restoring volumes"
with all of them in `V`. If the address changed: `make env` with the new `IP` and
`make up`. Only then let the DNS records point here: mail that came in between
would go into mailboxes that are replaced.

Run by these very lines, with Podman: backup and restore on ejabberd, Prosody and
Openfire; on ejabberd also a volume, an empty and a cut dump, and "On a new host"
after everything was deleted, on the same machine. With the mail side,
on all three: everything deleted and restored, and a Delta Chat
contact went on as before. With Docker, without the mail side: the backup, the
database and a volume restored, on each of the three. Not run: a second machine,
a cluster.

## Updating

```sh
make update DOMAIN=<domain>
```

This fetches every image the deployment names and runs `make up`. When one of
them is gone from its registry it stops, and what runs goes on: take the newer
release, as below. It brings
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

`make env` belongs to it: it writes the deployment's files for the new tree.

**The way back needs the old image, and the registry may not have it any more.**
Before the update, make the backup of this page, keep the image and note the tree:

```sh
git rev-parse HEAD                              # the old tree: write it down
OLD=$(sed -n 's/^IMAGE=//p' state/<domain>/compose.env); echo $OLD
podman image save -o old-server.tar $OLD        # or docker
```

Back again: `podman image load -i old-server.tar` if the image is gone here,
`git checkout` of the old tree, your backup of `state/<domain>/`, `make env` with
`IMAGE=` that image, `make up`.
With the mail side "Restoring volumes" too, from that backup, before `make up`: an
older gateway may not be able to read what the newer one wrote.

The image is `anotherim-server-prosody` with Prosody and
`anotherim-server-openfire` with Openfire.

A deployment keeps every image it names until you give another. Run from a
newer tree, `make env` and `make show` say which images are behind and print
the commands. Follow them: a newer image may be a security release, as MUX
0.3.3 was.

An image built on the machine with `make image` is on no registry, and `make
update` stops at it. Build it anew, then `make up`.

## Coming from before 202612.1

0.1.0, 0.1.1, 20261225.0 and 20261225.1 go to 202612.1 first, the commit
`e51ab2411681`. It has the pages and the tools for it. Its image is not in the
registry any more: build it from that tree with `make image` (we have not tried
that):
[from the 20261225 releases](https://dev.another.im/another-im/anotherim-server/src/commit/e51ab2411681150aa3e9f09e25b588955921346a/docs/update-backup.md#coming-from-the-20261225-releases),
[from 0.1.x](https://dev.another.im/another-im/anotherim-server/src/commit/e51ab2411681150aa3e9f09e25b588955921346a/docs/move-from-0.1.md).
This tree's `make env` and `make up` refuse such a deployment and leave it as it is.
A 0.1.x deployment you leave alone goes on working, with the image it has and its tree
(the branch `rel/0.1.1`). Keep that image: it cannot be fetched again.

**v2026.10.26 and v2026.11.07 do not go to 202612.1.** They keep the accounts in Mnesia, as 0.1.x does, and 202612.1 does not see
it: it would start with no accounts. The page for 0.1.x was not tried with them. `make env` and `make up` of this tree stop
and change nothing. They go on working with their own tree and image. To move one,
[ask](https://dev.another.im/another-im/anotherim-server/issues), and make a copy of its volume `database` first.

## Images

| image | setting | default, under `dev.another.im/another-im/` |
|---|---|---|
| the server | `IMAGE` | `anotherim-server:<release>`, `anotherim-server-prosody:<release>`, `anotherim-server-openfire:<release>` |
| apushd | `APUSHD_IMAGE` | `apushd:0.6-rc4` |
| the uploads in S3 (`UPLOAD_STORE=s3`) | `S3UPLOADS_IMAGE` | `s3uploads:1.0`; `make s3uploads-image` builds it |
| fpush (`PUSH_SERVICE=fpush`) | `FPUSH_IMAGE` | `fpush:9c69814`, named by fpush's commit; `make fpush-image` builds it |
| tackygram | `TACKYGRAM_IMAGE` | `tackygram:0.7-rc5`, a pre-release |
| MUX | `MUX_IMAGE` | `mux:0.4-rc6`, a pre-release |
| the web client | `WEB_IMAGE` | `anotherim-js-web:1.5.0-beta4` |
| FreeSWITCH, the telephone | `SIP_IMAGE` | `anotherim-server-sip:0.2` |
| deltagram, its mail server, its web mail | `DELTAGRAM_IMAGE`, `MAILHOST_IMAGE`, `WEBMAIL_IMAGE` | `deltagram:0.1-rc5`, `deltagram-mail:0.1-rc5`, `deltagram-webmail:0.1-rc5`, a pre-release; the three go together |
| matrigram | `MATRIGRAM_IMAGE` | none yet ([not-yet.md](not-yet.md)) |
| LiveKit | `LIVEKIT_IMAGE` | its authors' own, 1.13.11 by digest |
| ntfy | `NTFY_IMAGE` | its author's own, 2.39.0 by digest |
| PostgreSQL 17 | `POSTGRES_IMAGE` | Docker's own, 17.12 by digest |
| RustFS, the store of files | `RUSTFS_IMAGE` | its own 1.1.0 by digest |
| one sign-on's connector | `SSO_IMAGE` | `sso:0.1`; `make image-sso` builds it |
| Nextcloud's sign-in program | `NEXTCLOUD_SIGNIN_IMAGE` | `nextcloud-signin:0.1` |
| Nextcloud | none: by digest in `components/nextcloud/compose.yaml` | `nextcloud:35.0.4-apache` |
| the TURN server of Prosody and Openfire | `TURN_IMAGE` | ProcessOne's eturnal 1.12.3 by digest |

`make image [SERVER=prosody|openfire]` builds the server's. `make publish`
pushes it, from a tree at a release tag alone, after `docker login
dev.another.im`. The parts' images are built in their own repositories.

## Releases and tags

- A release is a tag `YYYY.MM-N`, as 2026.12-5. Its image has that tag
  and `:latest` while it is the newest. Never use `:latest` for a deployment.
- The images of the releases before 2026.12-5 are gone from the registry. 2026.12-3 and
  2026.12-4 have their tags, for the source; those before them (202612.1 and 202612.2,
  20261225.0 and 20261225.1, 0.1.x) have only their commits. **An image you may want to go back to
  you keep yourself**: `$E image save -o server.tar <image>`.
