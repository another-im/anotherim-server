# anotherim-server

A chat server for your own domain: a standard XMPP server in containers, set up
with a few `make` commands.  
Any XMPP app can use it, among them Conversations, Dino, Gajim and [another.im](https://dev.another.im/another-im/anotherim-js).

**This page is for 2026.12-5, which is not released yet.** The newest release is 2026.12-4: take
[its own page](https://dev.another.im/another-im/anotherim-server/src/tag/2026.12-4/README.md), commands and settings have other names there.

The servers and parts are other people's work and keep their authors' licences: ejabberd GPL-2.0 or later, Prosody MIT, Openfire Apache-2.0, and so on.  
What we wrote ourselves is under the MPL 2.0, Copyright (c) 2026 Another Foundation MTÜ.  
[Licences](#licences)

## What you get

One of three servers, with the same commands and the same parts:

- **ejabberd** 26.12, the default: also several domains and a cluster
- **Prosody** 13, for a small server
- **Openfire**, built from its main branch

From the start there are a PostgreSQL database, STUN and TURN for calls,
[apushd](https://dev.another.im/another-im/apushd), which wakes sleeping phones, a
web client, and invitations. Everything else is off until you turn it on:
gateways to Telegram and to Delta Chat and mail, rooms with voice channels,
telephone calls, Nextcloud, one sign-on.

## Features

- One command from an empty host to a running server
- Invitations by a link; or registration behind a proof of work or a picture
- History on every device, files, avatars, bookmarks, blocking
- Rooms with history and moderation
- Audio and video calls through NAT
- Pushes for Apple, Google, Web Push and UnifiedPush, sealed for the device in our apps
- SCRAM with channel binding, SASL2, Bind 2, device tokens
- Everybody sees which devices have access and can end any of them
- Limits on files and messages, for all or for one
- Federation with everybody, with some, or with nobody
- Moving here from an ejabberd or a Prosody, with passwords, contacts, history,
  rooms and files

What works in Dino, Conversations and Psi: [docs/clients.md](docs/clients.md).

## Setting it up

You need a Linux host, a domain, `git`, `make`, `openssl`, and Docker or Podman
with Docker Compose.

```sh
git clone https://dev.another.im/another-im/anotherim-server.git
cd anotherim-server
git checkout 2026.12-5
make setup DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme
```

1. It prints the DNS records to enter. Once they resolve, give the same command
   again: it starts the server and shows the administrator's password, once.
2. Open the [ports](docs/certificates-dns-ports.md).
3. Put a TLS proxy such as nginx or Caddy in front of the [uploads](docs/uploads.md#the-proxy)
   and the [web client](docs/web.md). Without it nobody can send a file.
4. `scripts/invite.sh chat.example.org` prints a link for each person you invite.

`make check DOMAIN=chat.example.org` tells what is still missing. Step by step, in
a LAN or without a domain: [docs/install.md](docs/install.md). From a server you
have: [docs/migrate.md](docs/migrate.md).

**Know this first:**

- With Docker `ufw` does not close the published ports ([what to do](docs/install.md#with-docker)).
- Rootless Podman hides the clients' addresses, so limits per address hold back
  everybody at once ([more](docs/certificates-dns-ports.md#the-clients-addresses)).
- Nobody has a limit on files at first, and one person can fill the disk
  ([limits](docs/accounts.md#the-quotas)).

## Settings

Three kinds, told by their names. Give them to `make setup`, or later to
`make env`, and `make up` applies them. What you do not name stays as it is.

### `WITH_...`: components

`yes` or `no`. Each is a program of its own beside the server; its own settings
begin with its name.

| setting | what it adds | default |
|---|---|---|
| `WITH_WEB` | [the web client](docs/web.md) | `yes` |
| `WITH_PUSH` | [pushes](docs/push.md) to sleeping phones | `yes` |
| `WITH_MUX` | [MUX](docs/rooms.md) in place of the server's rooms: text and voice channels | `no` |
| `WITH_TELEGRAM` | [Telegram](docs/telegram.md): chats, groups, channels, calls | `no` |
| `WITH_MAIL` | [Delta Chat and mail](docs/deltagram.md), a mailbox for every account | `no` |
| `WITH_WEBMAIL` | web mail, with `WITH_MAIL` | `no` |
| `WITH_SIP` | [telephone calls](docs/sip.md) by your SIP operator or PBX | `no` |
| `WITH_NEXTCLOUD` | [Nextcloud](docs/nextcloud.md), experimental | `no` |
| `WITH_SSO` | [one sign-on](docs/sso.md) by Keycloak or your company's provider | `no` |
| `WITH_NTFY` | [ntfy](docs/ntfy.md), pushes for Android without Google | `no` |
| `WITH_MATRIX` | [Matrix](docs/matrix.md), not released yet | `no` |

MUX, apushd, the web client and the gateways are pre-releases.

### `ENABLE_...`: options

`yes` or `no`.

| setting | what it allows | default |
|---|---|---|
| `ENABLE_INVITES` | everybody invites new people, not the administrators alone | `yes` |
| `ENABLE_CAPTCHA` | strangers prove something before an account or a room | `yes` |
| `ENABLE_GUESTS` | people without an account enter rooms, with `WITH_MUX` | `no` |
| `ENABLE_FEDERATION` | contacts on other servers | `yes` |
| `ENABLE_CLUSTER` | several [ejabberd hosts](docs/cluster.md) for one domain | `no` |

### The rest: how it behaves

| setting | values | default |
|---|---|---|
| `DOMAIN` | the domain; `DOMAINS=a.example.org,b.example.org` for several on ejabberd | needed |
| `SERVER` | `ejabberd`, `prosody`, `openfire` | `ejabberd` |
| `TLS_CERTS` | `files`: your certificate; `acme`: Let's Encrypt | `files` |
| `REGISTRATION_VIA` | who may register: `invite`, `captcha`, `lan`, one or more | `invite` |
| `CAPTCHA_TYPE` | `pow`, a proof of work; `image`, a picture | `pow` |
| `FEDERATION_DOMAINS` | the only servers to talk to | all |
| `QUOTA_FILES`, `QUOTA_MESSAGES` | what one account may keep: `1G`, `128M` | `unlimited` |
| `UPLOAD_STORE` | where files lie: `local`, or `s3` | `local` |
| `PUSH_SERVICE` | `apushd`, or `fpush`, Monal's | `apushd` |

`DOMAIN`, `SERVER`, `WITH_MUX` and `ENABLE_CLUSTER` are fixed after the first
start. Every setting: [docs/settings.md](docs/settings.md).

## Daily work

```sh
make status DOMAIN=chat.example.org                   # is it up; also make logs, make show, make down
make env DOMAIN=chat.example.org IP=203.0.113.7 WITH_TELEGRAM=yes     # change a setting ...
make up DOMAIN=chat.example.org                       # ... and apply it
make update DOMAIN=chat.example.org                   # newer images of the parts
scripts/quota.sh chat.example.org set ann files 5G    # more room for one person
```

A newer release, after a [backup](docs/update-backup.md):

```sh
git fetch --tags && git checkout <the newer tag>
make env DOMAIN=chat.example.org IP=203.0.113.7 IMAGE=dev.another.im/another-im/anotherim-server:<the newer tag>
make up DOMAIN=chat.example.org
```

With Prosody the image is `anotherim-server-prosody`, with Openfire
`anotherim-server-openfire`. `state/<domain>/` holds every secret and key: keep it safe.

## Status and tests

Every release is run live on the three servers: deployments are made, used,
updated, killed and moved, and taken down again. The numbers, and what was never
tried, are in [docs/results.md](docs/results.md).

| language | what it is | code | tests |
|---|---|---:|---:|
| **Erlang** | modules for ejabberd | 6,110 | 7,660 |
| **Java** | plugins for Openfire | 13,030 | 9,230 |
| **Lua** | modules for Prosody | 5,090 | 5,190 |
| **Go, PHP** | the parts' own programs: sign-on, Nextcloud's sign-in, the S3 store, the CAPTCHA's picture | 7,340 | 4,530 |
| **shell, SQL** | moving from another server | 3,630 | live |
| **shell, YAML** | the commands, the containers | 8,330 | 30,200, live |
| **patches** | our changes to ejabberd, Prosody, Openfire and others | 13,200 | in them |

Lines of code without blanks and comments.

## Documentation

- [docs/README.md](docs/README.md): every page
- [docs/servers.md](docs/servers.md): the three servers compared
- [docs/accounts.md](docs/accounts.md): invitations, registration, limits
- [docs/upstream.md](docs/upstream.md): whose code is in the images, and every change we make to it
- [docs/out-of-standard.md](docs/out-of-standard.md): what we do outside the XMPP standards
- [CHANGELOG.md](CHANGELOG.md)

## Licences

- **Other projects' code** keeps the licence and the copyright of its authors, also inside
  our images: ejabberd GPL-2.0 or later, Prosody MIT, Openfire and its plugins Apache-2.0.
  Every piece, its source and its licence: [docs/upstream.md](docs/upstream.md).
- **Our patches** to it are under the licence of the project they change.
- **Our own code**, the modules, plugins, scripts and pages: [MPL 2.0](LICENSE), from 2026.12-3
  on; but `openfire/modules/privilege/` and `components/nextcloud/signin/` are GPL-3.0, after
  the code they come from.
- The ejabberd image as a whole is under the GPL.
