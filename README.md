# anotherim-server

A chat server for your own domain: a standard XMPP server in containers, set up
with a few `make` commands.  
Any XMPP app can use it, among them Conversations, Dino, Gajim and [another.im](https://dev.another.im/another-im/anotherim-js).

Release 2026.12-4; this branch is the next one, 2026.12-5, not released yet.

The servers and parts are other people's work and keep their authors' licences: ejabberd GPL-2.0 or later, Prosody MIT, Openfire Apache-2.0, and so on.  
What we wrote ourselves is under the MPL 2.0, Copyright (c) 2026 Another Foundation MTÜ.  
[Licences](#licences)

## What you get

One of three servers, with the same commands and the same parts:

- **ejabberd** 26.12, the default: also several domains and a cluster
- **Prosody** 13, for a small server
- **Openfire**, built from its main branch

With it, from the start:

- PostgreSQL for accounts, contacts and history
- STUN and TURN, so that calls get through
- [apushd](https://dev.another.im/another-im/apushd), which wakes sleeping phones
- a web client
- invitations: one link makes an account

Each of these is off until you turn it on:

| part | setting |
|---|---|
| [Telegram](docs/telegram.md): chats, groups, channels, calls | `WITH_TACKYGRAM=yes` |
| [Delta Chat and mail](docs/deltagram.md), a mailbox for every account | `WITH_DELTAGRAM=yes` |
| [MUX](docs/rooms.md): rooms with text and voice channels, and guests | `ROOMS=mux` |
| [Telephone calls](docs/sip.md) by your SIP operator or PBX | `WITH_SIP=yes` |
| [Nextcloud](docs/nextcloud.md), experimental | `WITH_NEXTCLOUD=yes` |
| [One sign-on](docs/sso.md) by Keycloak or your company's provider | `AUTHENTICATION=keycloak`, `oidc` |
| [Files in an S3 store](docs/uploads.md#in-an-s3-store) | `UPLOAD_STORE=s3` |
| [ntfy](docs/ntfy.md): pushes for Android without Google | `WITH_NTFY=yes` |
| [A cluster](docs/cluster.md) of ejabberd hosts | `CLUSTER_ENABLED=yes` |

[Matrix](docs/matrix.md) is not in it yet. MUX, apushd, the web client and the
gateways are pre-releases.

## Setting it up

You need a Linux host, a domain, `git`, `make`, `openssl`, and Docker or Podman
with Docker Compose.

```sh
git clone https://dev.another.im/another-im/anotherim-server.git
cd anotherim-server
git checkout 2026.12-4       # the newest release
make setup DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme
```

1. It prints the DNS records to enter. Once they resolve, give the same command
   again: it starts the server and shows the administrator's password, once.
2. Open the [ports](docs/certificates-dns-ports.md).
3. Put a TLS proxy such as nginx or Caddy in front of the [uploads](docs/uploads.md#the-proxy)
   and the [web client](docs/web.md). Without it nobody can send a file.
4. `./invite.sh chat.example.org` prints a link for each person you invite.

`make check DOMAIN=chat.example.org` tells what is still missing. Step by step, in
a LAN or for a trial without a domain: [docs/install.md](docs/install.md).

**Know this first:**

- With Docker `ufw` does not close the published ports ([what to do](docs/install.md#with-docker)).
- Rootless Podman hides the clients' addresses, so limits per address hold back
  everybody at once ([more](docs/certificates-dns-ports.md#the-clients-addresses)).
- Nobody has a limit on files at first, and one person can fill the disk.
  `QUOTA_FILES=1G QUOTA_MESSAGES=128M` sets one ([more](docs/accounts.md#the-quotas)).

## Settings

`make env` changes them, `make up` applies them. What you do not name stays as it is.

| setting | values | default |
|---|---|---|
| `SERVER` | `ejabberd`, `prosody`, `openfire`; fixed after the first start | `ejabberd` |
| `ROOMS` | `muc`, the server's rooms, or `mux`; fixed after the first start | `muc` |
| `TLS_CERTS` | `files`: your certificate; `acme`: Let's Encrypt | `files` |
| `REGISTRATION_VIA` | who may register: `invite`, `captcha`, `lan`, one or more | `invite` |
| `CAPTCHA_ENABLED` | `pow`, a proof of work; `image`, a picture; `no` | `pow` |
| `FEDERATION` | `yes`, `no`, or the domains to talk to | `yes` |
| `PUSH_SERVICE` | `apushd`, or `fpush`, Monal's | `apushd` |
| `WEB_ENABLED` | the web client | `yes` |
| `DOMAINS` | several on one ejabberd: `a.example.org,b.example.org` | |

All of them: [docs/settings.md](docs/settings.md).

## Daily work

```sh
make status DOMAIN=chat.example.org                   # is it up; also make logs, make show, make down
make env DOMAIN=chat.example.org IP=203.0.113.7 WITH_TACKYGRAM=yes    # turn a part on ...
make up DOMAIN=chat.example.org                       # ... and apply it
make update DOMAIN=chat.example.org                   # newer images of the parts
./quota.sh chat.example.org set ann files 5G          # more room for one person
```

A newer release, after a [backup](docs/update-backup.md):

```sh
git fetch --tags && git checkout <the newer tag>
make env DOMAIN=chat.example.org IP=203.0.113.7 IMAGE=dev.another.im/another-im/anotherim-server:<the newer tag>
make up DOMAIN=chat.example.org
```

With Prosody the image is `anotherim-server-prosody`, with Openfire
`anotherim-server-openfire`. `state/<domain>/` holds every secret and key: keep it safe.

Do you have a server already? People, passwords, contacts, history, rooms and
files move here from an ejabberd or a Prosody: [docs/migrate.md](docs/migrate.md).

## Status and tests

Every release is run live on the three servers: deployments are made, used,
updated, killed and moved, and taken down again. The numbers, and what was never
tried, are in [docs/results.md](docs/results.md). What works with Dino, Conversations and
Psi, by hand: [docs/clients.md](docs/clients.md).

| language | what it is | code | tests |
|---|---|---:|---:|
| **Erlang** | modules for ejabberd | 6,070 | 6,290 |
| **Java** | plugins for Openfire | 12,810 | 9,080 |
| **Lua** | modules for Prosody | 4,890 | 4,950 |
| **Go, PHP** | the parts' own programs: sign-on, Nextcloud's sign-in, the S3 store | 7,190 | 4,440 |
| **shell, SQL** | moving from another server | 3,430 | live |
| **shell, YAML** | the commands, the containers | 8,450 | 29,400, live |
| **patches** | our changes to ejabberd, Prosody, Openfire and others | 12,600 | in them |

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
