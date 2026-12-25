# anotherim-server

A chat server for your own domain. It is a standard XMPP server that you set up
with a few `make` commands and run with Docker or Podman. Any XMPP client can
use it: Dino, Gajim, Conversations, or another.im's own apps.
What works with Dino, Conversations and Psi, tried by hand on all three servers:
[docs/clients.md](docs/clients.md).

## What you get

By default: **ejabberd** with its own rooms, a **PostgreSQL** database,
history on all devices, file uploads, a relay for calls (TURN), and
[apushd](https://dev.another.im/another-im/apushd), which wakes sleeping phones.

Switched on by name:

- `SERVER=prosody` or `SERVER=openfire`: another XMPP server in ejabberd's place
- `ROOMS=mux`: MUX in place of the server's rooms, with channels, voice, invite links
  and guests; one or the other, chosen before the first start ([docs/rooms.md](docs/rooms.md))
- `TACKYGRAM=1`: a Telegram gateway ([tackygram](https://dev.another.im/another-im/tackygram))
- `WEB=1`: a web client at `https://web.<domain>` ([docs/web.md](docs/web.md))
- `NTFY=1`: [ntfy](https://ntfy.sh), a UnifiedPush server of your own for
  Android phones without Google ([docs/ntfy.md](docs/ntfy.md))
- `PUSH_SERVICE=fpush`: Monal's push service in place of ours, for an app of your own;
  empty: none ([docs/push.md](docs/push.md#which-push-service))
- `MODE=cluster`: several ejabberd hosts for one domain

**Not in it yet:**

- **SIP**: telephone calls to and from ordinary numbers, by FreeSWITCH
- **Matrix**: chats, rooms and calls with people on Matrix servers
- **Delta Chat**: chats with Delta Chat users, and a mail server for your domain
- also Nextcloud, one sign-in for all of it (SSO), S3 for uploads, and moving
  accounts from another server

More: [docs/not-yet.md](docs/not-yet.md). Leave their switches alone.

## The shortest way to a running server

You need a Linux host with a public IPv4 address, a domain, and `git`, `make`,
`openssl`, and Docker or Podman with Docker Compose. In the commands put your
own domain and address. With Podman write `podman compose` for `docker compose`.
With Docker first read [three things about it](docs/install.md#with-docker): its
ports pass by `ufw`, and one small file saves memory and shows IPv6 clients.

**1. Open the ports.** TCP 80, 443, 5222, 5223, 5269, 5443, 7777 and 3478; UDP
3478 and 49160-49199. With rootless Podman also run
`sysctl net.ipv4.ip_unprivileged_port_start=80`.

**2. Choose, and get the DNS records.**

```sh
git clone https://dev.another.im/another-im/anotherim-server.git
cd anotherim-server
git checkout 202612.2        # the newest release's tag
make env DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme
make dns DOMAIN=chat.example.org IP=203.0.113.7
```

Enter the records it prints at your DNS provider and wait until they resolve.
`CERTS=acme` gets a certificate from Let's Encrypt. For your own, leave it out
and put the PEM files into `state/chat.example.org/certs/`; for a trial let
`make certs-selfsigned DOMAIN=chat.example.org` make one. Dino does not connect
with such a certificate; Conversations and Psi ask first.

**3. Start it.**

```sh
make up DOMAIN=chat.example.org
```

**4. Make the administrator**, with a long password. The first line waits until
the server is up.

```sh
docker compose --env-file state/chat.example.org/compose.env exec ejabberd ejabberdctl started
docker compose --env-file state/chat.example.org/compose.env exec ejabberd \
    ejabberdctl register admin chat.example.org '<password>'
```

**5. Put a TLS proxy in front of the uploads.** Without it nobody can send a
file or a picture. It needs a certificate for `upload.chat.example.org`. With
`CERTS=acme` port 80 is the server's, so get that one by a DNS challenge, or take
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

With `WEB=1` the same proxy serves the web client. It then also needs
certificates for `web.chat.example.org` and `chat.example.org` itself, and a few
lines there: [docs/web.md](docs/web.md).

No proxy? Run `make env` again with
`UPLOAD_URL=https://chat.example.org:5443/files/`, then `make up`.

**6. Check it.**

```sh
make check DOMAIN=chat.example.org
```

It prints `ok`, `WRONG` or `--` (cannot be seen from here) for each thing. Then
register in an app: it computes for some seconds, or shows a web page that does.
For apps that cannot, such as Conversations, make an invitation and send the
link it prints: `./invite.sh chat.example.org`
([what the person sees](docs/accounts.md#an-invitation)).

Steps 4 and 5 differ with [Prosody](docs/prosody.md) and
[Openfire](docs/openfire.md). More: [docs/install.md](docs/install.md).

## What you choose

`make env` keeps every choice you do not name again. Those marked *fixed*
cannot be changed after the first `make up`: they decide where data lies.

| choice | values | default |
|---|---|---|
| `DOMAIN`, `IP` | the domain (*fixed*) and the public IPv4 address | required |
| `SERVER` | `ejabberd`, `prosody`, `openfire` (*fixed*) | `ejabberd` |
| `CERTS` | `files`: your certificate; `acme`: Let's Encrypt | `files` |
| `FEDERATION` | `on`, `off`, or the domains to talk to | `on` |
| `ROOMS` | `muc`: the server's rooms; `mux`: [MUX](https://dev.another.im/another-im/mux), a pre-release, in their place (*fixed*) | `muc` |
| `TACKYGRAM`, `WEB`, `NTFY` | 1 or 0, at any time | 0 |
| `PUSH_SERVICE` | `apushd`, `fpush` or empty, at any time | `apushd` |
| `SIP`, `MATRIGRAM`, `DELTAGRAM` | not available yet | - |
| `MORE_DOMAINS` | more domains on one ejabberd | none |
| `SQL_HOST` | a PostgreSQL of your own (*fixed*) | a bundled one |
| `MODE` | `single` or `cluster` (*fixed*) | `single` |

All settings: [docs/settings.md](docs/settings.md). `make show DOMAIN=...`: yours.

## The three servers

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| state | ready | ready | ready, built from its main branch |
| people join | openly after a proof of work, or invited | invited; openly after a proof of work with `OPEN_REGISTRATION=1` | openly after a proof of work, or invited |
| federation | on, off, a list | on, off | on |
| several domains, a cluster | yes | no | no |
| its own rooms ring a closed app | yes, in our apps | until the phone's session ends, or while another device is in the room | the bookmarked ones, in our apps |
| turning Telegram on or off | disconnects nobody | disconnects everybody for half a minute | the same as Prosody |

`SERVER` is fixed: this release moves no accounts from one server to another.
The whole comparison: [docs/servers.md](docs/servers.md).

## Features

- Login with SCRAM and channel binding, SASL2, Bind 2, device tokens (FAST)
- Registration behind a proof of work, invitation links, reserved names
- A deleted account's name is never given to somebody else
- The user sees which devices have access, and ends any of them
- History (MAM), offline messages, carbons, bookmarks, avatars, blocking
- Stream management: a phone's session is held for 24 hours
- Rooms with history and moderation; rooms behind a proof of work
- Pushes sealed for the device: who wrote, how many; mutes; calls ring and stop
- A mention in an encrypted room wakes the phone, if the app asks for it
- Standard push (XEP-0357) for every other client
- Uploads up to 100 MiB, which people can delete again if their app offers it
- Limits for an account (1 GiB of files, 128 MiB of messages, or its own) and for
  the size of a message
- STUN and TURN for calls; a proxy for direct transfers between clients
- Federation with everybody, with nobody, or with a list; WebSocket for web clients
- Guests: people without an account enter a room by its link (`ROOMS=mux`)

## Daily work

```sh
make status DOMAIN=chat.example.org                              # is it up; also: make logs, make down
make env    DOMAIN=chat.example.org IP=203.0.113.7 TACKYGRAM=1   # turn a part on (TACKYGRAM=0: off, its data stays) ...
make up     DOMAIN=chat.example.org                              # ... and apply it
make update DOMAIN=chat.example.org                              # newer images of the parts
./quota.sh chat.example.org get ann                              # what ann may keep, and what she uses
./quota.sh chat.example.org set ann uploads 5G                   # more room for her files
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
- Nothing removes uploads by itself. An account past its 1 GiB sends no more files
  until you give it room or delete old ones ([docs/accounts.md](docs/accounts.md),
  "The quotas"). A gateway's files have no limit: watch the disk. On Openfire give
  the files one of their own ([docs/uploads.md](docs/uploads.md)).
- **Coming from 0.1.x, 20261225.0 or .1?** Go to 202612.1 first, by that tag's pages:
  this release takes on nothing older ([docs/update-backup.md](docs/update-backup.md#coming-from-before-2026121)).
- MUX 0.4.0-rc2, tackygram 0.7.0-rc2, apushd 0.6.0-rc2 and the web client
  0.11-rc2 are pre-releases. A deployment keeps the ones it names; `make env`
  says how to take these.
- Nothing moves rooms between the server and MUX, and a deployment has one of the
  two: choose `ROOMS` before the first `make up`.
- **Prosody keeps messages received while signed out twice** for apps that read the
  archive first, as ours do. The copies count in the 128 MiB and are not cleaned up;
  after very many of them (some hundred thousand) the archive is trimmed for them.
- Guests' links to rooms do not work in the web client yet.
- `:latest` is still the image of 0.1.x, which does not start on this line's
  deployments, nor this line's on its.

## Tested

Checks passed / failed, with Podman. Bold: the whole suite of that part; plain: a
part of it. (1): ran on 202612.1 or before it, and not again on this release; what
changed since is in [CHANGELOG.md](CHANGELOG.md). (2): the same, on ejabberd 26.09,
Prosody 13.0 and an earlier build of our Openfire. (3): with a stand-in for the phone,
not the ntfy app.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **94/0** | **140/0** |
| registration, invitations and rooms behind the proof of work | **61/0** | **59/0** | **59/0** |
| pushes | **97/0** | in the first row | in the first row |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** | **68/0** | **65/0** |
| pushes by ntfy (`NTFY=1`) (3) | **46/0** | **40/0** | **38/0** |
| MUX as the rooms (`ROOMS=mux`) | **37/0**, pushes **43/0** | **35/0**, pushes **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** | in the first row | in the first row |
| guests | **62/0** | in the first row | in the first row |
| the limit on files, deleting them | **64/0** | **59/0** | **58/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0**, **75/0** | **67/0**, **73/0** | **66/0**, **72/0** |
| the web client 0.11-rc2 in Chromium (1) | **15/0** | **15/0** | **15/0** |
| each container killed, every part comes back | **50/0** | **54/0** | **54/0** |
| update from 202612.1, and back | **45/0** | **46/0** | **45/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| `CERTS=acme`, against a test authority | **9/0** | - | - |
| several domains | **55/0** | - | - |
| a cluster: three nodes, three hosts (1) | **108/0**, **52/0** | - | - |
| a rolling upgrade of a cluster (1) | **52/0** | - | - |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](docs/clients.md), by hand | work | work | work |
| MUX 0.4.0-rc2, its own suite (1) | **274/0** | **261/0** | 74/0 |
| tackygram 0.7.0-rc2, its own suite (2) | **2238/0** | **2342/0** | **2418/0** |
| tackygram 0.6.6, which older deployments keep (1) | **2200/0** | 0.6.5: 2162/0 | start and stop |

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine.
(4): with the server's images of 202612.1 and this release's tests, the other rows
with this release's images. Where a row has fewer checks than above, they are those of
Delta Chat, which has no public image yet, or of tests that have changed since.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **90/0** | **135/0** (5) |
| MUX, Telegram and the web client at once (4) | **43/0** | in the first row | in the first row |
| this page's commands with every port open, a restart of the host, backup and restore | **30/0** | **27/0** | **27/0** |
| each container killed, every part comes back (4) | **35/0** | **38/0** | **38/0** |
| parts turned on and off on a running server (4) | **52/0** | **53/0** | **52/0** |
| update from 20261225.1 to 202612.1, and back (4) | **34/0** | **35/0** | **34/0** |
| from ProcessOne's package to the image, and back, by [the page](docs/move-from-package.md) | **53/0** | - | - |

(5): on 202612.1 one run of two was 132/1: for eleven seconds a gateway had no answer
about one user. It has not come back; the cause is not known.

Never run: rootless Docker; a cluster, fpush or ntfy on Docker; a cluster on separate
machines, calls between different networks, pushes of other people's clients to a
real phone, the web client in Firefox, Safari or a phone's browser.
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
| modules for ejabberd, Erlang | 5,354 | 5,760 | 99.4 % |
| modules for Prosody, Lua | 3,487 | 3,172 | not measured |
| plugins for Openfire, Java | 10,890 | 7,561 | not measured |
| the commands, compose files and images' build | 5,100 | live tests of all: 18,300 | - |
| our changes in others' code, with their tests, lines of the patches | 9,900 | in them | - |

## Documentation

[docs/README.md](docs/README.md) lists every page; what of ours is not standard XMPP
is in [docs/out-of-standard.md](docs/out-of-standard.md); whose code we take and
what we change in it, in [docs/upstream.md](docs/upstream.md). The first to know:
[settings](docs/settings.md), [accounts](docs/accounts.md),
[certificates, DNS and ports](docs/certificates-dns-ports.md),
[update and backup](docs/update-backup.md), [push](docs/push.md),
[rooms](docs/rooms.md), [Telegram](docs/telegram.md), [changes](CHANGELOG.md).

## Licence

MIT ([LICENSE](LICENSE)), with these exceptions:

- `openfire/modules/privilege/`: GPL-3.0, after tackygram's plugin by og9jcr2gy
- the patches to ejabberd: GPL-2.0 or later, as ejabberd
- the patches to Openfire and Ignite Realtime's plugins: Apache-2.0

The images hold other people's software under its own licence; the ejabberd image
as a whole is under the GPL. Each piece, its source and its licence:
[docs/upstream.md](docs/upstream.md).
