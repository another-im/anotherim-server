# Openfire

```sh
make setup SERVER=openfire DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme
```

What it does: [install.md](install.md#what-make-setup-does). `ADMIN_USERNAME` is the
administrator of the console too ([accounts.md](accounts.md#the-administrator)).
`ENV_VARS=HEAP=1g` bounds the Java heap (512m unless given).

It is built from Openfire's main branch (5.2.0 to be),
with patches and our plugin, and has the gaps listed in
[servers.md](servers.md). Before you start, give the uploads a disk of their
own; mind that its uploads' path is `/httpfileupload/`: [uploads.md](uploads.md).
Keep `openfire.env` and `secrets.env`: the key of what is encrypted in the
database is in them, and is lost with them.

One of 202612.2 goes to a newer release as [update-backup.md](update-backup.md) says. What people
send can go to an S3 store: `UPLOAD_STORE=s3`
([uploads.md](uploads.md#in-an-s3-store)). A client in a browser signs in by its
device's token over the WebSocket, `wss://<domain>:5443/ws/`.

Commands in the container (`docker compose --env-file
state/<domain>/compose.env exec openfire openfirectl ...`):

| command | what it does |
|---|---|
| `status`, `users` | is it up; the accounts |
| `register NAME`, `password NAME`, `unregister NAME` | make, give a new password, remove. The password is read from the standard input |
| `invite` | a link with which one person makes an account, good for five days; `scripts/invite.sh` does it |
| `tombstones`, `free NAME` | deleted names; let one be registered again |
| `quota NAME`, `quota-cleanup [NAME]` | what an account keeps; trim now |
| `quota-get`, `quota-set`, `quota-reset`, `quota-list`, `quota-files` | an account's limits: [accounts.md](accounts.md), "The quotas" |
| `api METHOD PATH [JSON]` | any call of the admin API |

When PostgreSQL is stopped, whoever signs in is told to come back later. When it is there
and does not answer, a sign-in can wait for minutes. An app that gives up and tries again
ten times within a quarter of an hour is then refused for another quarter, though its
password is right.

## Its own rooms with other clients

A new room is open to others at once, as on the other two servers. A client
that wants it private sends its settings right after making it. A room keeps
its history unless its owner turns archiving off.

A room can be put behind a CAPTCHA, as on ejabberd:
[rooms.md](rooms.md#a-room-behind-a-captcha).

An account can follow a room, and its phone is rung for it with the app closed;
another.im's apps follow every room they enter
([rooms.md](rooms.md#following-a-room)). Any other client is pushed for a room as
before: while its session, or another device of the person's, is in it.

Messages for somebody who is away wait up to 1 MiB a person; what goes over
that is kept in the archive alone, and an app that does not read the archive
does not show it.

## Our plugins on an Openfire of your own

`make modules SERVER=openfire OUT=<folder>` lays them out, with a README: which
Openfire they are made for and where they go. You are on your own there: we run
them in our image alone.

`make image SERVER=openfire PATCHES=0 PLUGIN=0` builds Openfire without our
patches and plugin, to compare. The patches and what each mends:
[openfire/patches](../openfire/patches/openfire/README.md); of all three servers:
[upstream.md](upstream.md).
