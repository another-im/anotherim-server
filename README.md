# anotherim-server

A chat server for your own domain. It is a standard XMPP server that you set up
with a few `make` commands and run with Docker or Podman. Any XMPP client can
use it: Dino, Gajim, Conversations, or another.im's own apps.
What works with Dino, Conversations and Psi, tried by hand on all three servers:
[docs/clients.md](docs/clients.md).

## What you get

By default: **ejabberd** with its own rooms, a **PostgreSQL** database,
history on all devices, file uploads, a relay for calls (TURN), and
[apushd](https://dev.another.im/another-im/apushd), which wakes sleeping phones. And a
web client for `https://web.<domain>`, which is there once your TLS proxy leads to it
([docs/web.md](docs/web.md)).

Switched on by name:

- `SERVER=prosody` or `SERVER=openfire`: another XMPP server in ejabberd's place
- `ROOMS=mux`: MUX in place of the server's rooms, with channels, voice, invite links
  and guests; one or the other, chosen before the first start ([docs/rooms.md](docs/rooms.md))
- `WITH_TACKYGRAM=yes`: a Telegram gateway ([tackygram](https://dev.another.im/another-im/tackygram))
- `AUTHENTICATION=keycloak` or `AUTHENTICATION=oidc`: one sign-on, by a Keycloak of your own or your company's provider or LDAP ([docs/sso.md](docs/sso.md)).
  New: its page says what was not tried yet
- `WITH_DELTAGRAM=yes`: chats with Delta Chat, and mail with mailboxes; a pre-release ([docs/deltagram.md](docs/deltagram.md))
- `WITH_NTFY=yes`: [ntfy](https://ntfy.sh), a UnifiedPush server of your own for
  Android phones without Google ([docs/ntfy.md](docs/ntfy.md))
- `PUSH_SERVICE=fpush`: Monal's push service in place of ours, for an app of your own;
  empty: none ([docs/push.md](docs/push.md#which-push-service))
- `UPLOAD_STORE=s3`: the files people send in an S3 store, RustFS beside the server or one of
  yours; there is no way back to the disk ([docs/uploads.md](docs/uploads.md#in-an-s3-store))
- `WITH_SIP=yes`: [telephone calls](docs/sip.md) to and from ordinary numbers, by your own SIP operator or PBX.
  New: its page says what was not tried yet
- `WITH_NEXTCLOUD=yes`: files with Nextcloud and RustFS, **experimental** ([docs/nextcloud.md](docs/nextcloud.md))
- `CLUSTER_ENABLED=yes`: several ejabberd hosts for one domain

**Not in it yet:**

- **Matrix**: chats, rooms and calls with people on Matrix servers ([docs/matrix.md](docs/matrix.md))

More: [docs/not-yet.md](docs/not-yet.md). Leave its switch alone.

## The shortest way to a running server

You need a Linux host with a public IPv4 address, a domain, and `git`, `make`,
`openssl`, and Docker or Podman with Docker Compose. In the commands put your
own domain and address. With Podman write `podman compose` for `docker compose`.
With Docker first read [three things about it](docs/install.md#with-docker): its
ports pass by `ufw`, and one small file saves memory and shows IPv6 clients.

**1. Open the ports.** TCP 80, 443, 5222, 5223, 5269, 5443, 7777 and 3478; UDP
3478 and 49160-49199. With rootless Podman also run
`sysctl net.ipv4.ip_unprivileged_port_start=80`.

**2. One command**, with `ann` in place of your own name:

```sh
git clone https://dev.another.im/another-im/anotherim-server.git
cd anotherim-server
git checkout 2026.12-3       # the newest release's tag
make setup DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme
```

It stops and prints the DNS records you need. Enter them at your DNS provider, wait
until they resolve, and give **the same command again**. It then starts the server,
makes the administrator, checks everything and says what is left. The
administrator's password is shown once, at the end: write it down.

`TLS_CERTS=acme` gets a certificate from Let's Encrypt. For your own, leave it out
and put the PEM files into `state/chat.example.org/certs/`. Any choice from
[the list below](#what-you-choose) can stand in the command.

**3. Put a TLS proxy in front of the uploads.** Without it nobody can send a
file or a picture. It needs a certificate for `upload.chat.example.org`. With
`TLS_CERTS=acme` port 80 is the server's, so get that one by a DNS challenge, or take
a proxy that needs port 443 alone, such as Caddy. With nginx:

```nginx
server {
    listen 443 ssl;
    server_name upload.chat.example.org;
    ssl_certificate     /etc/letsencrypt/live/upload.chat.example.org/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/upload.chat.example.org/privkey.pem;
    client_max_body_size 101m;
    location /files/ {
        proxy_pass http://127.0.0.1:5445;
        proxy_set_header Host $host;
        proxy_request_buffering off;
    }
}
```

The same proxy serves the web client, if you want it: a record for
`web.chat.example.org`, certificates for that name and for `chat.example.org` itself,
and a few lines there: [docs/web.md](docs/web.md). It can wait.

No proxy? Run `make env DOMAIN=chat.example.org IP=203.0.113.7
UPLOAD_URL=https://chat.example.org:5443/files/`, then `make up DOMAIN=chat.example.org`.
`make check DOMAIN=chat.example.org` looks at everything again: `ok`, `WRONG` or
`--` (cannot be seen from here) for each thing.

**4. Invite people.**

```sh
./invite.sh chat.example.org
```

It prints a link for an app, and with the web client one for a browser. Whoever opens
it makes an account
([what the person sees](docs/accounts.md#an-invitation)). To let people in without
one: [who may register](docs/accounts.md#who-may-register).

With Openfire the proxy's path is another: [docs/openfire.md](docs/openfire.md).
The same by hand, step by step: [docs/install.md](docs/install.md#by-hand).

## What you choose

`make setup` takes them for a new server, `make env` and `make up` change them later.
`make env` keeps every choice you do not name again. Those marked *fixed*
cannot be changed after the first `make up`: they decide where data lies.

| choice | values | default |
|---|---|---|
| `DOMAIN`, `IP` | the domain (*fixed*) and the public IPv4 address | required |
| `SERVER` | `ejabberd`, `prosody`, `openfire` (*fixed*) | `ejabberd` |
| `TLS_CERTS` | `files`: your certificate; `acme`: Let's Encrypt | `files` |
| `FEDERATION` | `yes`, `no`, or the domains to talk to | `yes` |
| `ROOMS` | `muc`: the server's rooms; `mux`: [MUX](https://dev.another.im/another-im/mux), a pre-release, in their place (*fixed*) | `muc` |
| `WEB_ENABLED` | the web client, `yes` or `no`, at any time | `yes` on a new deployment |
| `WITH_TACKYGRAM`, `WITH_DELTAGRAM`, `WITH_NTFY`, `WITH_SIP`, `WITH_NEXTCLOUD` | `yes` or `no`, at any time | `no` |
| `PUSH_SERVICE` | `apushd` or `fpush`, at any time; `PUSH_ENABLED=no`: none | `apushd` |
| `AUTHENTICATION` | `local`, or one sign-on by `keycloak` or `oidc`, at any time | `local` |
| `WITH_MATRIGRAM` | not available yet | - |
| `DOMAINS` | `a.example.org,b.example.org` in place of `DOMAIN`: several on one ejabberd, the first is the main one | none |
| `SQL_HOST` | a PostgreSQL of your own (*fixed*) | a bundled one |
| `CLUSTER_ENABLED` | `yes`: one of several servers (*fixed*) | `no` |

All settings: [docs/settings.md](docs/settings.md). `make show DOMAIN=...`: yours.

## The three servers

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| state | ready | ready | ready, built from its main branch |
| people join | by invitation; if you want, openly after a proof of work, or from your own network | the same | the same |
| federation | on, off, a list | on, off | on |
| several domains, a cluster | yes | no | no |
| files in an S3 store | yes | yes | yes |
| its own rooms ring a closed app | yes, in our apps | yes, in our apps | yes, in our apps |
| turning Telegram on or off | disconnects nobody | disconnects everybody for half a minute | the same as Prosody |

`SERVER` is fixed. An ejabberd or a Prosody you have already, or several, can be brought into a new
deployment on ejabberd, with people, history, rooms and files: [docs/migrate.md](docs/migrate.md).
The whole comparison: [docs/servers.md](docs/servers.md).

## Features

- Login with SCRAM and channel binding, SASL2, Bind 2, device tokens (FAST)
- Registration by invitation links, behind a proof of work, from your own network, open or closed; reserved names
- A deleted account's name is never given to somebody else
- The user sees which devices have access, and ends any of them
- History (MAM), offline messages, carbons, bookmarks, avatars, blocking
- Stream management: a phone's session is held for 24 hours
- Rooms with history and moderation; rooms behind a proof of work
- Pushes sealed for the device: who wrote, how many; mutes; calls ring and stop
- A mention in an encrypted room wakes the phone, if the app asks for it
- Standard push (XEP-0357) for every other client
- Uploads up to 100 MiB, which people can delete again if their app offers it
- Limits for every account or for one, on its files and its messages, when you set
  them; a limit on the size of a message
- STUN and TURN for calls; a proxy for direct transfers between clients
- Federation with everybody, with nobody, or with a list; WebSocket for web clients
- Guests: people without an account enter a room by its link (`ROOMS=mux`)

## Daily work

```sh
make status DOMAIN=chat.example.org                              # is it up; also: make logs, make down
make env    DOMAIN=chat.example.org IP=203.0.113.7 WITH_TACKYGRAM=yes   # turn a part on (WITH_TACKYGRAM=no: off, its data stays) ...
make up     DOMAIN=chat.example.org                              # ... and apply it
make update DOMAIN=chat.example.org                              # newer images of the parts
./quota.sh chat.example.org get ann                              # what ann may keep, and what she uses
./quota.sh chat.example.org set ann files 5G                     # more room for her files
```

A newer server is a newer tag. **Back up first**: the database, the uploads, the
parts' volumes and `state/<domain>/`. [docs/update-backup.md](docs/update-backup.md)
has the commands, and how to restore. Then:

```sh
git fetch --tags && git checkout <the newer tag>
make env DOMAIN=chat.example.org IP=203.0.113.7 IMAGE=dev.another.im/another-im/anotherim-server:<the newer tag>
make up  DOMAIN=chat.example.org
```

The image is `anotherim-server-prosody` with Prosody, `anotherim-server-openfire`
with Openfire. Keep `state/<domain>/` safe: it holds every secret and key.

## What to know before

- **Rootless Podman hides the clients' addresses.** Limits per address then
  hold back everybody at once, and the one on failed logins does nothing
  ([more](docs/certificates-dns-ports.md)). Docker hides those of IPv6 clients
  alone, until you set it right.
- **With Docker `ufw` does not close the published ports**, and the many ports for
  calls cost memory ([what to do](docs/install.md#with-docker)).
- **No account has a limit at first, and nothing removes uploads by itself: one person
  can fill the disk.** `QUOTA_FILES=1G QUOTA_MESSAGES=128M` at `make env` sets limits
  for everybody, `./quota.sh` one for a single account ([docs/accounts.md](docs/accounts.md),
  "The quotas"). A gateway's files never have one: watch the disk. On Openfire give
  the files one of their own ([docs/uploads.md](docs/uploads.md)).
- **Coming from 0.1.x, 20261225.0 or .1?** Go to 202612.1 first, by that tag's pages:
  this release takes on nothing older ([docs/update-backup.md](docs/update-backup.md#coming-from-before-2026121)).
- MUX 0.4-rc3, tackygram 0.7-rc3, apushd 0.6-rc3 and the web client
  1.5.0-beta1 are pre-releases. A deployment keeps the ones it names; `make env`
  says how to take these.
- Nothing moves rooms between the server and MUX, and a deployment has one of the
  two: choose `ROOMS` before the first `make up`.
- Guests' links to rooms do not work in the web client yet.
- `:latest` is the newest release's image, of ejabberd's, Prosody's and Openfire's each. A deployment
  names its release and never `:latest`. The images and tags of earlier releases are gone.

## Tested

Checks passed / failed, with Podman, on 25 and 26 December 2026. Bold: the whole suite of that part; plain: a
part of it. (1): ran on an earlier release, and not again on this one; what
changed since is in [CHANGELOG.md](CHANGELOG.md). (2): the same, on ejabberd 26.09,
Prosody 13.0 and an earlier build of our Openfire. (3): with a stand-in for the phone,
not the ntfy app. (4): on this release's images or the ones of the same day before them.
(7): twice 52/0 on the images of that morning; then 2 of 1,476 messages were lost as a node of 202612.2
was stopped, cause not known. (8): on earlier images of 26 December, not on this release's; the import itself was
mended after the first two of the three numbers. (9): one of twelve sign-ins on the three nodes was closed at once: a client
that signs in on two nodes within a second can lose the new connection and has to connect again; and the nodes' logs had error lines of a supervisor that is told of a node which joins or goes; those do no harm.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **125/0** | **168/0** |
| the proof of work before a registration, an invitation and a room | **64/0** | **62/0** | **62/0** |
| who may register, by each way | **37/0** | **38/0** | **35/0** |
| a deleted account's name given to somebody else | **34/0** | **42/0** | **37/0** |
| pushes | **101/0** | in the first row | **53/0** |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** | **68/0** | **65/0** |
| pushes by ntfy (`WITH_NTFY=yes`) (3) | **46/0** | **47/0** | **46/0** |
| MUX as the rooms (`ROOMS=mux`) | **37/0**, pushes **43/0** | **35/0**, pushes **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** (1) | in the first row | in the first row |
| guests | **65/0** | in the first row | in the first row |
| the limit on files, deleting them | **70/0** | **66/0** | **64/0** |
| files in an S3 store (`UPLOAD_STORE=s3`) | **67/0** | **65/0** | **65/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0**, **75/0** | **67/0**, **73/0** | **66/0**, **72/0** |
| the web client 1.5.0-beta1 in Chromium | **24/0** | **24/0** | **22/0** |
| each container killed, every part comes back (without mail) | **50/0** | **54/0** | **54/0** |
| update from 202612.2, and back | **33/0** | **34/0** | **38/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| messages to and from another server, an ejabberd | - | **15/0** | - |
| `TLS_CERTS=acme`, against a test authority | **9/0** | - | - |
| several domains | **66/0** | - | - |
| a cluster: three nodes, three hosts | **113/0**, **52/0** (1) | - | - |
| a cluster whose nodes lose each other | **30/0** | - | - |
| nodes of a cluster stopped, killed and replaced while people write | **22/0** | - | - |
| a rolling upgrade of a cluster from 202612.2 (7) | **50/2** | - | - |
| moving here: an ejabberd and a Prosody into one, ten times | **86/0** each | - | - |
| moving here: an ejabberd 26.09, a Prosody 13 on PostgreSQL and one on its files with two domains | **204/0** | - | - |
| the same, and then two nodes more beside it, a cluster of three with several domains (9) | **236/2** | - | - |
| moving here by [the page's](docs/migrate.md) own commands | **49/0**, with S3 **52/0** | - | - |
| moving here, and the database goes away at each step | **21/0** | - | - |
| moving here: three other sets of servers; dumps made to harm (8) | **139/0**, **129/0**, **134/0**; **81/0** | - | - |
| mail and Delta Chat (`WITH_DELTAGRAM=yes`) (4) | **91/0** | **91/0** | **90/0** |
| Nextcloud (4) | **287/0** | 65/0 | **284/0** |
| one sign-on, with our Keycloak (4) | **85/0** | **70/0** | **70/0** |
| telephone calls, with an Asterisk as the company (4) | **116/1**, then 10/0 | **113/2**, then 6/0 | **115/0** |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](docs/clients.md), by hand (1) | work | work | work |
| MUX 0.4-rc3, its own suite end to end | **276/0** | **266/0** | 74/0 (1) |
| tackygram 0.7-rc3, its own suite (2) | **2244/0** | **2186/1**, then 292/0 | **2237/0** |
| tackygram 0.6.6, which older deployments keep (1) | **2200/0** | 0.6.5: 2162/0 | start and stop |

The telephone's failed checks were the test's own and an image's health check; each was run again after its mend.
tackygram's was the test's own: its scripted Telegram gave two messages out of order. That part was run again on the
release's image after the mend; the full run was on a build of the same day, before its last small changes.

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine.
(5): on images of this release from 26 December, before its last changes. (6): with
202612.1 or 202612.2, and not again. The others: on this release's images.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** (6) | **90/0** (6) | **165/0** (5) |
| MUX, Telegram and the web client at once | **43/0** (6) | in the first row | in the first row |
| this page's commands with every port open, a restart of the host, backup and restore | **30/0** (6) | **27/0** (5) | **27/0** (5) |
| each container killed, every part comes back (6) | **35/0** | **38/0** | **38/0** |
| who may register, with the clients' real addresses | **71/0** | - | - |
| parts turned on and off on a running server | **52/0** (6) | **36/0** (5) | **35/0** (5) |
| update from 202612.2, and back | **33/0** | **34/0** (5) | **38/0** (5) |
| update from 20261225.1 to 202612.1, and back (6) | **34/0** | **35/0** | **34/0** |
| from ProcessOne's package to the image, and back, by [the page](docs/move-from-package.md) (6) | **53/0** | - | - |

On Openfire with Docker one check failed once after an update, a message between two people, and did not in ten more tries;
on 202612.1 a gateway had no answer about one user for eleven seconds, once. Neither cause is known.

Never run: rootless Docker; a cluster, fpush or ntfy on Docker; a cluster on separate
machines, calls between different networks, pushes of other people's clients to a
real phone, the web client in Firefox, Safari or a phone's browser; an import from Prosody
0.12 or an ejabberd before 23.01.
This deployment runs Openfire on PostgreSQL; its embedded
database is for a trial and no more.

## Layout

```
Makefile, *.sh          the commands: env, dns, check, show, up, quota, invite
compose*.yaml           the containers, one file for each server and part
components/             what each part is and needs
ejabberd/               its image, configuration, what we take (upstream.txt), patches/, our modules/
prosody/, openfire/     the same for the other two
tests/                  live tests of all of it
state/<domain>/         a deployment's settings, secrets and certificate (not in git)
```

How much of it is ours, in lines of code without comments (cloc). Covered: the
part of our lines that the unit tests in the image's build run.

| | code | its unit tests | covered |
|---|---|---|---|
| modules for ejabberd, Erlang | 6,070 | 6,290 | 99.4 % |
| modules for Prosody, Lua | 4,890 | 4,950 | not measured |
| plugins for Openfire, Java | 12,810 | 9,080 | not measured |
| the parts' own programs (sign-on, the telephone, Nextcloud's, S3), Go, C and PHP | 9,880 | 5,030 | not measured |
| the import from other servers, shell, Erlang, Lua and SQL | 3,360 | live tests | - |
| the commands, compose files and images' build | 8,450 | live tests of all: 29,400 | - |
| our changes in others' code, with their tests, lines of the patches | 12,600 | in them | - |

## Documentation

[docs/README.md](docs/README.md) lists every page; what of ours is not standard XMPP
is in [docs/out-of-standard.md](docs/out-of-standard.md); whose code we take and
what we change in it, in [docs/upstream.md](docs/upstream.md). The first to know:
[settings](docs/settings.md), [accounts](docs/accounts.md),
[certificates, DNS and ports](docs/certificates-dns-ports.md),
[update and backup](docs/update-backup.md), [push](docs/push.md),
[rooms](docs/rooms.md), [Telegram](docs/telegram.md), [changes](CHANGELOG.md).

## Licence

MPL 2.0 ([LICENSE](LICENSE)), from 2026.12-3 on; 202612.1 and 202612.2 stay under
the MIT License. The exceptions:

- `components/sip/mod_jingle/src/countries.h`: Apache-2.0, made from libphonenumber's metadata
- `openfire/modules/privilege/`: GPL-3.0, after tackygram's plugin by og9jcr2gy
- `components/nextcloud/signin/`: GPL-3.0, from deltagram
- each patch is under the licence of the project it changes, so that its authors can
  take it: ejabberd GPL-2.0 or later, Prosody and libstrophe MIT, Openfire and
  Ignite Realtime's plugins Apache-2.0

The images hold other people's software under its own licence; the ejabberd image
as a whole is under the GPL. Each piece, its source and its licence:
[docs/upstream.md](docs/upstream.md).
