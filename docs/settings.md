# Settings

Give a setting to `make env`, then run `make up`:

```sh
make env DOMAIN=chat.example.org IP=203.0.113.7 FEDERATION=off
make up  DOMAIN=chat.example.org
```

`make env` checks everything before it writes, so a refused one changes
nothing. It keeps every setting you do not name, all secrets and all keys. A
part is turned off with `0` (`MUX=0`); its data stays.

**Fixed** in the last column: the choice decides where data lies or who an
address is. Until the first `make up` you may change it. After that `make env`
refuses, and says what would be left behind. No release moves that data for
you yet. If you have moved it yourself, add `CONVERTED=1` once. If the
deployment holds nothing you keep, start over: [install.md](install.md),
"Throwing a trial away".

## The deployment

| setting | what it does | default | |
|---|---|---|---|
| `DOMAIN` | the XMPP domain, in small letters | required | fixed |
| `IP` | the server's public IPv4 address, also for calls and file transfers | required | free |
| `SERVER` | `ejabberd`, `prosody` or `openfire` | `ejabberd` | fixed |
| `CERTS` | `files`: your certificate; `acme`: Let's Encrypt | `files` | free |
| `ACME_URL` | the ACME directory, with `CERTS=acme` | Let's Encrypt's | free |
| `FEDERATION` | `on`, `off`, or the domains it is with ([federation-domains.md](federation-domains.md)) | `on` | free |
| `MORE_DOMAINS` | more domains on the one server; ejabberd alone | none | adding is free, taking out is fixed |
| `ROOMS` | `muc`: the server's rooms; `mux`: MUX in their place ([rooms.md](rooms.md)) | `muc` | fixed |
| `ROOMS_BY_JOIN` | with `ROOMS=mux`: 1 lets a client make a room by joining an unused address | 1 on a new deployment, else 0 | free |
| `ROOMS_DOMAINS` | with `ROOMS=mux` and `MORE_DOMAINS`: the domains that have rooms | all | taking out is fixed |
| `PROTOCOLS` | a short way to the parts: `xmpp`, `imap`, `matrix`. Nothing is released behind the last two ([not-yet.md](not-yet.md)) | `xmpp` | free |
| `NOFILE` | file descriptors of the server's container; with rootless Podman your user's hard limit at most | 524288 | free |
| `CONVERTED` | 1, once, beside a new value of a fixed choice | | not kept |

## Accounts and uploads

| setting | what it does | default | |
|---|---|---|---|
| `POW_DIFFICULTY` | the proof of work of a registration and of rooms behind a CAPTCHA, in hex digits. 6 is a few seconds; each digit more takes 16 times as long. On Prosody 1 to 16; 0 on Openfire: none, and such rooms let everybody in | 6 | free |
| `OPEN_REGISTRATION` | Prosody alone: 1 lets anybody register in an app, behind that proof of work; 0: with an invitation only | 0 | free |
| `REGISTRATION_TIMEOUT` | seconds between registrations from one address, or `infinity` for no limit in time | 600 | free |
| `USER_INVITES` | Prosody alone: 1 lets every account invite new accounts | 0 | free |
| `ANONYMOUS_POW` | the guests' proof of work: `auto` (as `POW_DIFFICULTY`), hex digits, or 0 for none | `auto` | free |
| `UPLOAD_URL` | where clients put and get files ([uploads.md](uploads.md)) | `https://upload.<domain>/files/`; Openfire `.../httpfileupload/` | free |
| `UPLOAD_PORT` | the uploads' port on the host's loopback, for your proxy | 5445 | free |
| `UPLOAD_QUOTA` | the files an account may keep: `500M`, `5G`, `unlimited`; `0`: nobody sends files ([accounts.md](accounts.md), "The quotas") | `1G` | free |
| `UPLOAD_DELETE` | `0`: people cannot delete files they uploaded ([uploads.md](uploads.md), "Limits") | `1` | free |
| `MESSAGE_QUOTA` | the messages and personal data an account may keep, 1M or more. **Lowering it deletes** the oldest messages of every account past it, within the hour | `128M` | free |
| `HEAP` | Openfire alone: the Java heap, such as `1g` | `512m` | free |

## The database

| setting | what it does | default | |
|---|---|---|---|
| `SQL_HOST`, `SQL_PORT` | your PostgreSQL; not given: a bundled one ([postgresql.md](postgresql.md)) | `postgres`, 5432 | fixed |
| `SQL_DATABASE` | its database | the server's name | fixed |
| `SQL_USER` | its user | the server's name | free |
| `SQL_PASSWORD` | letters, digits and `. _ ~ -`, a letter first | made once | free |
| `SQL_POOL` | connections of a node; 32 past tens of thousands of users. Not on Prosody | 10 | free |
| `SQL_SSL` | 1 for TLS (not tried) | 0 | free |

The bundled PostgreSQL takes its user and password at its very first start
alone. Later, change them inside it first (`ALTER USER`).

## A cluster (ejabberd alone, [cluster.md](cluster.md))

| setting | what it does | default | |
|---|---|---|---|
| `MODE` | `single` or `cluster` | `single` | fixed |
| `NODE` | this host's private IPv4 address | required | by the steps in cluster.md |
| `SEED` | the node this one joins; empty on the first | none | free |
| `UPLOAD_DIR` | the directory every node mounts | required | fixed |
| `ERL_DIST_PORT` | the port the nodes talk on | 4370 | free |
| `CLUSTER` | the private addresses of all nodes, for MUX and the gateways | those known here | free |
| `PARTS_HERE` | 1: MUX and the gateways run on this host | 1 without `SEED`, else 0 | free |

## Push ([push.md](push.md))

| setting | what it does | default | |
|---|---|---|---|
| `FCM_KEY` | path of the Firebase service account's key; copied once | none | free |
| `APNS_KEY_ID`, `APNS_TEAM_ID`, `IOS_BUNDLE` | needed at **every** `make env` once `apushd/apns.p8` is there | none | not kept |
| `PUSH_SERVICE` | the push service: `apushd`, `fpush` (Monal's, for an app of your own) or empty for none ([push](push.md#which-push-service)) | `apushd` | free |
| `FPUSH_KEYS` | with `PUSH_SERVICE=fpush`: a directory with `modules.json` and your app's keys | copied once, then kept | free |

## The parts

| setting | what it does | default | |
|---|---|---|---|
| `WEB` | 1: the web client at `https://web.<domain>` ([web.md](web.md)) | 0 | free |
| `WEB_PORT` | its port on the host's loopback, for your proxy | 5446 | free |
| `MUX` | 1: the group rooms ([rooms.md](rooms.md)) | 0 | free |
| `MUX_WEB` | the web app that takes the rooms' guests; empty for none | `https://web.<domain>/` | free |
| `TACKYGRAM` | 1: the Telegram gateway ([telegram.md](telegram.md)) | 0 | free |
| `TG_API_ID`, `TG_API_HASH` | your application's, from https://my.telegram.org | none | free |
| `TACKYGRAM_HTTPS_PORT` | the port of its media links | 5444 | free |
| `TACKYGRAM_CALL_PORTS` | UDP ports of its calls | `50300-50399` | free |
| `TACKYGRAM_CALL_IP` | the address its calls announce; give it at **every** `make env` | `IP` | not kept |
| `TACKYGRAM_CALL_STUN` | the STUN server it asks; empty for none | `stun:<domain>:3478` | free |
| `TACKYGRAM_TEST_DC` | 1: Telegram's test servers, for test accounts | 0 | free |
| `NTFY` | 1: a UnifiedPush server ([ntfy.md](ntfy.md)) | 0 | free |
| `NTFY_PORT` | its port on the host's loopback, for your proxy | 5451 | free |
| `NTFY_ACCOUNTS` | 1: only people with an account of it receive; 0: strangers can use it too | 1 | free |
| `DELTAGRAM`, `MATRIGRAM` | no released image ([not-yet.md](not-yet.md)) | 0 | free |
| `IMAGE`, `APUSHD_IMAGE`, `..._IMAGE` | another image ([update-backup.md](update-backup.md)) | the release's | free |

## The size of a message

These are not `make env`'s: they are in each server's own configuration. A
message past one of them is refused to its sender (`policy-violation`, "The
message is too large"), and nobody else gets it. 0 is no limit.

| | bytes | elements, and attributes | levels | in |
|---|---|---|---|---|
| default | 262144 | 4096 | 64 | |
| ejabberd | `max_size` | `max_elements` | `max_depth` | `mod_message_bounds` in `ejabberd/ejabberd.yml` |
| Prosody | `message_max_size` | `message_max_elements` | `message_max_depth` | `prosody/prosody.cfg.lua` |
| Openfire | `bounds.size` | `bounds.elements` | `bounds.depth` | properties, with `plugin.anotherim.` before the name |

- Another server and a component (MUX, a gateway) may send a little more: 4096
  bytes, 64 elements, 8 levels.
- A presence is held to the same and dropped, a stranger's request for a
  subscription too. What is published to a node (an avatar, bookmarks, a
  sticker pack) is held to the levels and to twice the elements, not to the
  bytes.
- Any other request or answer (iq), and what an archive sends to who asked it,
  is held to the levels alone.
- Not held to it: files, and what is in an archive already.
- The connection stays, unless its own limit is reached first. On ejabberd and
  Prosody that is the same 262144 bytes for a client, for all it sends:
  `max_stanza_size` of the listeners on 5222 and 5223, `c2s_stanza_size_limit`.
  Openfire's is 1 MiB (`xmpp.parser.buffer.size`).

An encrypted message in a room carries a key for each device of its members, by
calculation about 160 bytes each and about 290 where it is the first to that
device, so 256 KiB are reached at about 1600 devices (900 if all are first);
for more, raise the bytes and the elements here together with the client's
stream limit, and past 512 KiB the one for other servers too
(`max_stanza_size` on 5269, `s2s_stanza_size_limit`).

## What a server refuses

`make env` says why, names the server that can, and writes nothing.

| server | refused |
|---|---|
| ejabberd | `USER_INVITES` (every account may invite there), `OPEN_REGISTRATION` (it is open) |
| Prosody | `MODE=cluster` and its settings, `MORE_DOMAINS`, `FEDERATION` as a list, `SQL_POOL` |
| Openfire | `MODE=cluster` and its settings, `MORE_DOMAINS`, `FEDERATION` other than `on`, `USER_INVITES`, `OPEN_REGISTRATION` |
| all | two parts on one port |

## The files in `state/<domain>/`

`make env` writes them, and no other user of the host may enter the directory.
Keep it: it holds every secret.

| file | what it holds |
|---|---|
| `compose.env` | the project's name, compose files, images, choices |
| `settings.env` | the server's settings, without secrets |
| `secrets.env` | passwords and secrets, made once: the database's (`SQL_PASSWORD`), the TURN secret, `ERLANG_COOKIE`, each part's own |
| `postgres.env` | the bundled PostgreSQL's user, database and password |
| `prosody.env`, `openfire.env`, `turn.env` | the same secrets as those servers read them; `openfire.env` has `ADMIN_PASSWORD` |
| `certs/` | your certificate |
| `dns.zone` | what `make dns` printed last |
| `apushd/`, `fpush/` | push: settings and keys |
| `mux/`, `tackygram/`, `deltagram/`, `matrigram/` | each part's settings and keys |
| `unstarted` | there until the first `make up` |

You may add two more, then `make env` and `make up`:

- `compose.local.yaml`: your own additions to the compose files, on every
  server. It is read last, so it has the last word, and `make env` never writes
  to it. Paths in it start at the repository's directory. **What it changes is
  your own business**: no test of ours has run it, `make check` does not know of
  it, and a later release may name a service or a port otherwise. Read it again
  before every update. For instance the push service's port for a program on
  this host:

  ```yaml
  services:
    ejabberd:
      ports:
        - "127.0.0.1:5347:5347"
  ```
- `reserved-names`: your own list of names no client registers
  ([accounts.md](accounts.md)).

The server's own configuration is in the image, the same everywhere:
`ejabberd/ejabberd.yml`, `prosody/prosody.cfg.lua`,
`openfire/openfire.properties`. To change it, edit the file, build an image
(`make image`) and give its name to `make env`.
