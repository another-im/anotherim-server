# Settings

`make setup` takes them all for a new deployment ([install.md](install.md#what-make-setup-does)).
Later give a setting to `make env`, then run `make up`:

```sh
make env DOMAIN=chat.example.org IP=203.0.113.7 WITH_TELEGRAM=yes ENABLE_FEDERATION=no
make up  DOMAIN=chat.example.org
```

There are three kinds, told by their names:

- **`WITH_...`** is `yes` or `no` and turns a component on, a program of its own beside
  the server. The component's own settings begin with its name: `WITH_SIP`, `SIP_TRUNK`.
- **`ENABLE_...`** is `yes` or `no` and turns an option on.
- **The rest** say how something behaves, and are never a bare yes or no.

`make env` checks everything before it writes, so a refused one changes
nothing. It keeps every setting you do not name, all secrets and all keys. What
a component kept stays when you turn it off.

**Fixed** in the last column: the choice decides where data lies or who an
address is. Until the first `make up` you may change it. After that `make env`
refuses, and says what would be left behind. No release moves that data for
you yet. If you have moved it yourself, add `CONVERTED=yes` once. If the
deployment holds nothing you keep, start over: [install.md](install.md),
"Throwing a trial away".

For `yes` and `no` also `1`, `on` and `+`, `0`, `off`, `-` and nothing at all
(`WITH_NTFY=`) are taken, and 1 and 0 stand in the files of `state/`.
A list has commas or spaces (`ENV_VARS` spaces alone). Up to 2026.12-4 many settings had
[other names](#old-names).

## Components

| setting | what it does | default | |
|---|---|---|---|
| `WITH_WEB` | `yes`: the web client at `https://web.<domain>`, once your TLS proxy leads there ([web.md](web.md)) | `yes` on a new deployment; one that is there keeps what it has | free |
| `WEB_PORT` | its port on the host's loopback, for your proxy | 5446 | free |
| `WITH_PUSH` | `no`: no push service here ([push](push.md#which-push-service)) | `yes` | free |
| `PUSH_SERVICE` | which one: `apushd`, or `fpush` (Monal's, for an app of your own). Naming one turns push on | `apushd` | free |
| `PUSH_FCM_KEY` | path of the Firebase service account's key; copied once | none | free |
| `PUSH_APNS_KEY` | path of Apple's key (`AuthKey_....p8`); copied once | none | free |
| `PUSH_APNS_KEY_ID`, `PUSH_APNS_TEAM_ID`, `PUSH_APNS_BUNDLE` | the key's id, your team's, and your app's bundle id: needed with that key | none | free |
| `PUSH_FPUSH_KEYS` | with `PUSH_SERVICE=fpush`: a directory with `modules.json` and your app's keys | copied once, then kept | free |
| `WITH_MUX` | `yes`: MUX serves the rooms in place of the server, never beside it ([rooms.md](rooms.md)) | `no` | fixed |
| `ENABLE_ROOMS_BY_JOIN` | with it: `yes` lets a client make a room by joining an unused address | `yes` on a new deployment, else `no` | free |
| `ROOMS_DOMAINS` | with it and several `DOMAINS`: the domains that have rooms | all | taking out is fixed |
| `GUESTS_WEB` | with it: the web app that takes the rooms' guests, with `ENABLE_GUESTS=yes`; empty for none | `https://web.<domain>/` | free |
| `WITH_TELEGRAM` | `yes`: the Telegram gateway ([telegram.md](telegram.md)) | `no` | free |
| `TELEGRAM_API_ID`, `TELEGRAM_API_HASH` | your own application's, from https://my.telegram.org, both together ([telegram.md](telegram.md#the-api-id)) | ours | free |
| `TELEGRAM_HTTPS_PORT` | the port of its media links | 5444 | free |
| `TELEGRAM_CALL_PORTS` | UDP ports of its calls | `50300-50399` | free |
| `TELEGRAM_CALL_IP` | the address its calls announce; give it at **every** `make env` | `IP` | not kept |
| `TELEGRAM_CALL_STUN` | the STUN server it asks; empty for none | `stun:<domain>:3478` | free |
| `ENABLE_TELEGRAM_TEST` | `yes`: Telegram's test servers, for test accounts | `no` | free |
| `WITH_MAIL` | `yes`: Delta Chat, and the domain's mail server ([deltagram.md](deltagram.md)). Port 25 must be open | `no` | free |
| `MAIL_ADMIN` | the account that gets the mail for `postmaster@` and `abuse@` | needed with it | free |
| `ENABLE_MAIL_FOR_STRANGERS` | `yes`: strangers who make an account may send mail; without it `WITH_MAIL=yes` is refused where they can (`REGISTRATION=open`, or by the way `captcha`) | needed there | free |
| `MAIL_SIZE` | the largest mail, at most `128M`. A mailbox has the size of `QUOTA_MESSAGES` | 100 MiB | free |
| `MAIL_OUT_OPEN`, `MAIL_OUT_SEALED` | recipients elsewhere an account may write to in an hour and a day: mail anybody can read, sealed Delta Chat mail | `100/500`, `5000/20000` | free |
| `MAIL_OUT_TLS` | `may`: do not look at DANE when sending | `dane` | free |
| `MAIL_SMARTHOST`, `MAIL_SMARTHOST_USER`, `MAIL_SMARTHOST_SECRET_FILE` | mail out by another server, `NAME:PORT`; the user there; a file with the password, copied once ([deltagram.md](deltagram.md#through-another-server)) | none | free |
| `MAIL_BLOCKLISTS` | DNS block lists for mail that comes in, such as `zen.spamhaus.org`; `none` turns them off ([deltagram.md](deltagram.md#block-lists)) | none | free |
| `WITH_WEBMAIL`, `WEBMAIL_PORT`, `WEBMAIL_NET` | `yes`: web mail, with `WITH_MAIL=yes`; its port on the loopback; its own network | `no`, 5450, `10.254.25` | free |
| `WITH_SIP` | `yes`: the telephone, with `SIP_TRUNK` and the other settings of [sip.md](sip.md) | `no` | free |
| `WITH_NEXTCLOUD`, `NEXTCLOUD_...` | `yes`: files with Nextcloud, experimental ([nextcloud.md](nextcloud.md)) | `no` | free |
| `WITH_SSO` | `yes`: one sign-on, and `REGISTRATION` is `closed`; its settings are in [sso.md](sso.md) | `no` | free |
| `SSO_PROVIDER` | with it: `keycloak`, a Keycloak of the deployment's own, or `oidc`, your company's provider | `keycloak` | free; another provider makes strangers of everybody |
| `WITH_LIVEKIT` | `yes`, with `WITH_MUX=yes`: the voice channels' media server in a container of its own ([livekit.md](livekit.md)) | `no` | free |
| `LIVEKIT_CALL_SIZE` | with it: the most people in one call, 2 to 250 | 10 | free |
| `WITH_NTFY` | `yes`: a UnifiedPush server ([ntfy.md](ntfy.md)) | `no` | free |
| `NTFY_PORT` | its port on the host's loopback, for your proxy | 5451 | free |
| `ENABLE_NTFY_ACCOUNTS` | `yes`: only people with an account of it receive; `no`: strangers can use it too | `yes` | free |
| `WITH_MATRIX` | `yes`: the Matrix gateway; no released image yet ([matrix.md](matrix.md)) | `no` | free |
| `ENABLE_MATRIX_FEDERATION` | `yes`: the gateway may talk to every Matrix server although `ENABLE_FEDERATION=no` or `FEDERATION_DOMAINS` holds for XMPP | `no` | free |
| `MATRIX_ACCOUNTS` | `all`: every account can be found from Matrix; `known`: only one that has used the gateway | `all` | free |
| `S3_ENDPOINT`, `S3_REGION` | an S3 store elsewhere for the parts that keep files; empty: RustFS beside the server ([store.md](store.md)) | none, `us-east-1` | refused once files lie in the other |
| `<BUCKET>_S3_BUCKET`, `<BUCKET>_S3_KEY_FILE` | with it, for each such part: its bucket and the file with its key | none | the bucket as above, the key free |
| `IMAGE`, `APUSHD_IMAGE`, `..._IMAGE` | another image ([update-backup.md](update-backup.md)) | the release's | free |

## Options

| setting | what it does | default | |
|---|---|---|---|
| `ENABLE_INVITES` | `yes`: every account invites new ones; `no`: the administrators alone | `yes` | free |
| `ENABLE_CAPTCHA` | `yes`: a stranger is asked something before an account (by the way `captcha`) or a room whose owner wants it; `no`: nothing, and such rooms let everybody in ([accounts.md](accounts.md#the-captcha)) | `yes` | free |
| `ENABLE_GUESTS` | with `WITH_MUX=yes`, `yes`: people without an account may enter the rooms that let them ([guests.md](guests.md)) | `no` | free |
| `ENABLE_FEDERATION` | `no`: with no other server ([federation-domains.md](federation-domains.md)) | `yes` | free |
| `ENABLE_UPLOAD_DELETE` | `no`: people cannot delete files they uploaded ([uploads.md](uploads.md), "Limits") | `yes` | free |
| `ENABLE_CLUSTER` | `yes`: this server is one of several, ejabberd alone ([cluster.md](cluster.md)) | `no` | fixed |
| `ENABLE_SQL_TLS` | `yes`: TLS to your PostgreSQL (not tried) | `no` | free |

An option of one component stands beside it above.

## The deployment

| setting | what it does | default | |
|---|---|---|---|
| `DOMAIN` | the XMPP domain, in small letters | required | fixed |
| `DOMAINS` | in place of `DOMAIN`, several on the one server, ejabberd alone: `a.example.org,b.example.org`. The first is the main one, `DOMAIN` in every other command ([federation-domains.md](federation-domains.md#more-domains-on-one-server-ejabberd-alone)). Always the whole list | `DOMAIN` alone | adding is free, taking out is fixed |
| `IP` | the server's public IPv4 address, also for calls and file transfers | required | free |
| `SERVER` | `ejabberd`, `prosody` or `openfire` | `ejabberd` | fixed |
| `SERVER_MODE` | what that one main server speaks: `xmpp`. `matrix` and `mail` are not there yet | `xmpp` | not kept: `SERVER` says it |
| `TLS_CERTS` | `files`: your certificate; `acme`: Let's Encrypt | `files` | free |
| `TLS_ACME_URL` | the ACME directory, with `TLS_CERTS=acme` | Let's Encrypt's | free |
| `TLS_CA_BUNDLE` | a file with the certificates of authorities of your own. Beside the public ones they are trusted for the S3 store (`UPLOAD_STORE=s3`, Nextcloud), for the telephone company (`WITH_SIP=yes`), by Nextcloud for the chat server's certificate, and for the provider and the directory of one sign-on (`WITH_SSO=yes`), and for nothing else yet. A key in the file is not taken over. Kept; empty: the public ones alone | none | free |
| `FEDERATION_DOMAINS` | the only domains to talk to, `friend.example.org,other.example.net` ([federation-domains.md](federation-domains.md)). Naming some turns federation on; empty: everybody | everybody | free |
| `IMPORT`, `IMPORT_DRY_RUN`, `IMPORT_LIST`, `IMPORT_ACCEPT` | of `make setup` alone: what is brought from other servers ([migrate.md](migrate.md)) | none | once |
| `ROOMS_AT`, `ROOMS_ALSO` | where the rooms are, for an import: the main address in place of `conference.<domain>`, and further ones whose rooms stay ([migrate.md](migrate.md#where-the-rooms-are)); ejabberd alone | none | fixed |
| `SERVER_NOFILE` | file descriptors of the server's container; with rootless Podman your user's hard limit at most | 524288 | free |
| `ENV_VARS` | `"NAME=value ..."` for the server's own process, for what no setting has. Openfire's Java heap is one: `ENV_VARS=HEAP=1g` (`512m` without). A name of ours is refused. A new list replaces the old one | none | free |
| `CONVERTED` | `yes`, once, beside a new value of a fixed choice | | not kept |

## Accounts

| setting | what it does | default | |
|---|---|---|---|
| `REGISTRATION` | who makes an account in an app: `closed`, `restricted`, `open` ([accounts.md](accounts.md#who-may-register)) | `restricted` | free |
| `REGISTRATION_VIA` | with `restricted`, by which ways: one or more of `invite`, `captcha`, `lan` | `invite` | free |
| `REGISTRATION_LAN` | with `lan`: your networks, such as `192.168.0.0/16 fd00::/8` | | free |
| `REGISTRATION_INTERVAL` | seconds between two accounts of one address, or `infinity` for no limit in time. Who uses an administrator's invitation up does not wait | 600 | free |
| `CAPTCHA_TYPE` | what is asked: `pow`, a proof of work, or `image`, the text of a picture. Naming one turns the CAPTCHA on | `pow` | free |
| `CAPTCHA_DIFFICULTY` | with `pow`: the proof of work in hex digits, 1 to 16. 6 is a few seconds; each digit more takes 16 times as long | 6 | free |
| `GUESTS_DIFFICULTY` | the guests' proof of work: `auto` (as `CAPTCHA_DIFFICULTY`), hex digits, or 0 for none | `auto` | free |
| `QUOTA_MESSAGES` | the messages and personal data an account may keep, 1M or more, or `unlimited`. **Lowering it deletes** the oldest messages of every account past it, within the hour. With `WITH_MAIL=yes` also a mailbox's size, counted apart: past it new mail is refused, and none is deleted; not given, a mailbox holds 1 GiB | `unlimited`; a deployment from before 2026.12-3 keeps `128M` | free |

## Files

| setting | what it does | default | |
|---|---|---|---|
| `QUOTA_FILES` | the files an account may keep: `500M`, `5G`, `unlimited`; `0`: nobody sends files ([accounts.md](accounts.md), "The quotas") | `unlimited`; a deployment from before 2026.12-3 keeps `1G` | free |
| `UPLOAD_STORE` | where the files people send lie: `local`, the server's disk, or `s3`, a store ([uploads.md](uploads.md#in-an-s3-store)) | `local` | free until a file has gone to the store, then `s3` for good |
| `UPLOAD_S3_BUCKET`, `UPLOAD_S3_KEY_FILE` | with a store of yours: the bucket, the file with its key | none | the bucket is fixed |
| `UPLOAD_URL` | where clients put and get files ([uploads.md](uploads.md)) | `https://upload.<domain>/files/`; Openfire `.../httpfileupload/` | free |
| `UPLOAD_PORT` | the uploads' port on the host's loopback, for your proxy | 5445 | free |

## The database

| setting | what it does | default | |
|---|---|---|---|
| `SQL_HOST`, `SQL_PORT` | your PostgreSQL; not given: a bundled one ([postgresql.md](postgresql.md)) | `postgres`, 5432 | fixed |
| `SQL_DATABASE` | its database | the server's name | fixed |
| `SQL_USER` | its user | the server's name | free |
| `SQL_PASSWORD` | letters, digits and `. _ ~ -`, a letter first | made once | free |
| `SQL_POOL` | connections of a node; 32 past tens of thousands of users. Not on Prosody | 10 | free |

The bundled PostgreSQL takes its user and password at its very first start
alone. Later, change them inside it first (`ALTER USER`).

## A cluster (ejabberd alone, [cluster.md](cluster.md))

With `ENABLE_CLUSTER=yes`:

| setting | what it does | default | |
|---|---|---|---|
| `CLUSTER_NODE` | this host's private IPv4 address | required | by the steps in cluster.md |
| `CLUSTER_SEED` | the node this one joins; empty on the first | none | free |
| `UPLOAD_DIR` | the directory every node mounts | required | fixed |
| `CLUSTER_PORT` | the port the nodes talk on | 4370 | free |
| `CLUSTER_NODES` | the private addresses of all nodes, for MUX and the gateways | those known here | free |
| `ENABLE_CLUSTER_PARTS` | `yes`: MUX and the gateways run on this host | `yes` without `CLUSTER_SEED`, else `no` | free |
| `ENABLE_CLUSTER_REUNITE` | `yes`: nodes that had lost each other join again by themselves, by a restart ([cluster.md](cluster.md#when-a-node-goes)); `no`: they only say so. The same on every host | `yes` | free |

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

## Old names

`make env` still takes these, until 2027.02, and says the new one. An old and a new name that
contradict each other are refused. `scripts/old-names` has them all.

| up to 2026.12-4 | from 2026.12-5 on |
|---|---|
| `WEB_ENABLED`, `PUSH_ENABLED`, `WEBMAIL_ENABLED` | `WITH_WEB`, `WITH_PUSH`, `WITH_WEBMAIL` |
| `ROOMS=mux`, `ROOMS=muc` | `WITH_MUX=yes`, `WITH_MUX=no` |
| `WITH_TACKYGRAM`, `WITH_DELTAGRAM`, `WITH_MATRIGRAM` | `WITH_TELEGRAM`, `WITH_MAIL`, `WITH_MATRIX` |
| `AUTHENTICATION=keycloak`, `oidc`, `local` | `WITH_SSO=yes` with `SSO_PROVIDER=keycloak` or `oidc`, `WITH_SSO=no` |
| `INVITES_ENABLED`, `GUESTS_ENABLED` | `ENABLE_INVITES`, `ENABLE_GUESTS` |
| `CAPTCHA_ENABLED=pow`, `image`, `no` | `CAPTCHA_TYPE=pow`, `CAPTCHA_TYPE=image`, `ENABLE_CAPTCHA=no` |
| `FEDERATION=yes`, `no`, a list | `ENABLE_FEDERATION=yes`, `ENABLE_FEDERATION=no`, `FEDERATION_DOMAINS=` the list |
| `CLUSTER_ENABLED`, `CLUSTER_PARTS`, `SQL_SSL` | `ENABLE_CLUSTER`, `ENABLE_CLUSTER_PARTS`, `ENABLE_SQL_TLS` |
| `UPLOAD_DELETE`, `ROOMS_BY_JOIN`, `NTFY_ACCOUNTS`, `NEXTCLOUD_LINKS`, `SIP_SRTP`, `SIP_FOLLOW` | the same after `ENABLE_` |
| `TELEGRAM_TEST_DC`, `MAIL_FOR_EVERYBODY`, `OIDC_QUOTA` | `ENABLE_TELEGRAM_TEST`, `ENABLE_MAIL_FOR_STRANGERS`, `ENABLE_SSO_QUOTA` |

`settings.env` and the components' own files in `state/<domain>/` keep the names their programs read.

## What a server refuses

`make env` says why, names the server that can, and writes nothing.

| server | refused |
|---|---|
| Prosody | `ENABLE_CLUSTER=yes` and its settings, several `DOMAINS`, `FEDERATION_DOMAINS`, `SQL_POOL` |
| Openfire | `ENABLE_CLUSTER=yes` and its settings, several `DOMAINS`, `ENABLE_FEDERATION=no`, `FEDERATION_DOMAINS` (so `REGISTRATION=open` too) |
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
| `tls-ca/` | the authorities of your own (`TLS_CA_BUNDLE`) |
| `dns.zone` | what `make dns` printed last |
| `apushd/`, `fpush/` | push: settings and keys |
| `s3/` | the keys of the store of files |
| `mux/`, `tackygram/`, `deltagram/`, `mailhost/`, `matrigram/`, `nextcloud/` | each part's settings and keys |
| `sip/` | the telephone's settings and the operator's password; `table/people`, who may use it: yours to write |
| `unstarted` | there until the first `make up` |
| `setup` | of `make setup`: `going` until it has come to its end, then `done` |
| `imported`, `old-files/` | of an import ([migrate.md](migrate.md)): what came, and whose the old links are, for your proxy. `importing` is there while it runs |

You may add two more, then `make env` and `make up`:

- `compose.local.yaml`: your own additions to the compose files, on every
  server. It is read last, so it has the last word, and `make env` never writes
  to it. Paths in it start at the repository's directory, and it cannot take one of our services by `extends`. **What it changes is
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
