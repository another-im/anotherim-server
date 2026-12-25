# Openfire

```sh
make env   SERVER=openfire DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme
make dns   DOMAIN=chat.example.org IP=203.0.113.7       # enter the records
make up    DOMAIN=chat.example.org
make check DOMAIN=chat.example.org
```

The account `admin` is there from the first start; its password is
`ADMIN_PASSWORD` in `state/<domain>/openfire.env`. `HEAP=1g` at `make env`
bounds the Java heap (512m unless given).

It is built from Openfire's main branch (5.2.0 to be),
with patches and our plugin, and has the gaps listed in
[servers.md](servers.md). Before you start, give the uploads a disk of their
own; mind that its uploads' path is `/httpfileupload/`: [uploads.md](uploads.md).
Keep `openfire.env` and `secrets.env`: the key of what is encrypted in the
database is in them, and is lost with them.

Commands in the container (`docker compose --env-file
state/<domain>/compose.env exec openfire openfirectl ...`):

| command | what it does |
|---|---|
| `status`, `users` | is it up; the accounts |
| `register NAME`, `password NAME`, `unregister NAME` | make, give a new password, remove. The password is read from the standard input |
| `tombstones`, `free NAME` | deleted names; let one be registered again |
| `quota NAME`, `quota-cleanup [NAME]` | what an account keeps; trim now |
| `quota-get`, `quota-set`, `quota-reset`, `quota-list`, `quota-files` | an account's limits: [accounts.md](accounts.md), "The quotas" |
| `api METHOD PATH [JSON]` | any call of the admin API |

## Its own rooms with other clients

A new room is open to others at once, as on the other two servers. A client
that wants it private sends its settings right after making it. A room keeps
its history unless its owner turns archiving off.

A room can be put behind a CAPTCHA, as on ejabberd:
[rooms.md](rooms.md#a-room-behind-a-proof-of-work).

A room rings a phone whose app is closed while the person has it bookmarked to
be entered by itself. This is for another.im's apps. Any other client is pushed
for a room as before: while its session, or another device of the person's, is
in it.

What a person shared with one named contact on 20261225.1 or older, that
contact cannot read: Openfire kept the one named as shut out. Naming the
contact again mends it.

Going back to 20261225.1 takes one command first:
[update-backup.md](update-backup.md#restoring-the-database).

Two things a client may ask for are missing: in a moderated room the request
to speak (the owner or a moderator gives the voice), and the list of a personal
node's items by service discovery (they are read by pubsub).

Messages for somebody who is away wait up to 1 MiB a person; what goes over
that is kept in the archive alone, and an app that does not read the archive
does not show it.

A message for a gateway in the moment it is killed can be lost with no error to
its sender: Openfire takes some milliseconds to see that the line is gone.

## Our plugins on an Openfire of your own

Both can be added to a released Openfire 5.1.2 too. What to set, and what is
off there, is in their READMEs:
[openfire/plugin](../openfire/plugin/README.md) (push, registration,
rooms behind a CAPTCHA, moderation, quota, guests) and
[openfire/privilege-plugin](../openfire/privilege-plugin/README.md) (XEP-0356
for gateways). On 5.1.2 there is no moderation. A chat message to a bare
address reaches one of a person's devices, not all, unless the property
`route.all-resources` is `true`.

`make image SERVER=openfire PATCHES=0 PLUGIN=0` builds Openfire without our
patches and plugin, to compare. The patches and what each mends:
[openfire/patches](../openfire/patches/README.md); of all three servers:
[upstream.md](upstream.md).
