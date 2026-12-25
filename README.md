# anotherim-server

A chat server to run on your own domain: XMPP for the
AnotherIM apps and for every other XMPP client, with
the push daemon [apushd](https://dev.another.im/another-im/apushd) beside it,
run by compose (Docker or Podman). It is for an operator who wants the
whole of it from one `make env`: the server, its database, certificates,
DNS records and the parts they choose.

The server is one of three, chosen with `SERVER`: **ejabberd** (the
default), **Prosody** or **Openfire**. Each is the upstream server with
our additions, as modules or plugins wherever that can be and as a few
patches where it cannot yet, and all three are run by the same `make`
targets, with the same state directory, clients, apushd and parts. They do
not have the same features: "What each server has" below is the table.
ejabberd and Prosody are what this release stands on; **Openfire is
experimental in it** ("Three servers"). Where the text below does not name
a server, it is about ejabberd.

Optional parts, each off until `make env` turns it on: the Telegram gateway
[tackygram](https://dev.another.im/another-im/tackygram), the group rooms
of [MUX](https://dev.another.im/another-im/mux) and the Delta Chat (mail)
gateway [deltagram](https://dev.another.im/another-im/deltagram). The Makefile builds the images, writes a deployment's
environment and DNS zone, and checks them against what is there.

## What you choose

A deployment is one `make env`. Everything in this table is a choice with a
default; `make env` checks the choices together before it writes anything,
keeps them in `state/<domain>/`, and keeps every one you do not give again.

| choice | values | default | once started |
|---|---|---|---|
| `DOMAIN`, `IP` | the domain and the server's public IPv4 address | required | `DOMAIN` fixed; `IP` free |
| `SERVER` | `ejabberd`, `prosody` or `openfire`: the server itself | `ejabberd` | fixed |
| `PROTOCOLS` | words of `xmpp`, `imap` (and `matrix`, which nothing serves now): what the deployment speaks | `xmpp` | free |
| `FEDERATION` | `on`, `off`, or the domains it is with | `on` | free |
| `MORE_DOMAINS` | more domains beside `DOMAIN` on the one server ("More domains") | none | adding one is free; taking one out is fixed |
| `ROOMS` | `muc`: the server's own rooms; `mux`: the group rooms (MUX) in their place ("Rooms") | `muc` | fixed |
| the parts | `TACKYGRAM=1` Telegram gateway, `DELTAGRAM=1` Delta Chat gateway, `MUX=1` group rooms, `PUBLIC_PUSH=1` push for other servers' accounts | off | free: a part's data is its own and stays |
| database | `SQL_HOST=...`: your PostgreSQL | a bundled one | its place fixed (`SQL_HOST`, `SQL_PORT`, `SQL_DATABASE`); user, password and pool free |
| `CERTS` | `files` (your certificate) or `acme` (Let's Encrypt) | `files` | free |
| `MODE` | `single` or `cluster` | `single` | fixed, and a cluster's `UPLOAD_DIR` with it |

**Fixed once started.** A choice is fixed when it decides where data lies
or who an address is: changing it would leave data behind. Until the first
`make up` everything may be changed. After it, `make env` refuses such a
change before it writes anything, says what would be left behind and names
the procedure that moves it, or says plainly that there is none yet:

| fixed | what a change would leave behind | the procedure |
|---|---|---|
| `DOMAIN` | it is in every address | none: another domain is another deployment, or one more beside this one |
| `SERVER` | accounts, rosters, history and rooms, in that server's own tables | the import from another server is written, not released yet |
| `ROOMS`, and with MUX as the rooms the domains that have them (`ROOMS_DOMAINS`) | the rooms, their members and history | the rooms' conversion is written, not released yet |
| the database's place | everything in the database that is there now | none yet: `pg_dump` there and restore here is yours |
| a domain of `MORE_DOMAINS` | its accounts and rooms, in the database and unreachable | none yet |
| `MODE`, `UPLOAD_DIR` | the uploads | none yet: copying them is yours |

If the deployment was started only to try and holds nothing you keep, it
needs no `CONVERTED=1` but a new start, and that loses everything: the
accounts, history, rooms and uploads, the parts' stores, and every secret
and key of the deployment.

```sh
docker compose --env-file state/<domain>/compose.env down -v   # the containers and every volume of the deployment
rm -rf state/<domain>                                          # its settings, secrets and keys
```

Then `make env` again with the new choices. No target of ours does this:
`make down` stops the containers and keeps the volumes and the state
directory, and nothing removes them unless you type the two lines.

If you have moved the data yourself, say so once with `CONVERTED=1` beside
the new value (`ROOMS_CONVERTED=1`, the older word, still does it for the
rooms). `make show DOMAIN=...` lists what is fixed, with its values, and
what is free. A deployment made before this rule counts as started. What
is fixed is data, not code: the file `choices`, and a `fixed=` line in a
server's or a part's description.

[docs/cores.md](docs/cores.md) is the plan behind these choices: which
core servers there are, which component needs which, and what is only
planned (mail alone, Matrix alone).

```sh
make show                           # what there is to choose, and which server can carry what
make show DOMAIN=chat.example.org   # what this deployment is
```

`PROTOCOLS` is the short way to the parts. `imap` means the Delta
Chat gateway (`DELTAGRAM=1`): chat with Delta Chat users over mail; it is
not mail hosting and there are no IMAP mailboxes, and `make env` says so in
a line when you choose it. Its image is not released yet: until then the
word and the switch are
answered "not available yet" unless you give an image of your own
(`DELTAGRAM_IMAGE=`). `matrix` is the same: ejabberd's own Matrix gateway
is switched off ("Matrix" below), and matrigram, which replaces it, has no
released image yet, so `make env` refuses the word and says why unless you
give an image (`MATRIGRAM_IMAGE=`). The parts' own
switches work as before, alone or beside `PROTOCOLS`.

A choice the server cannot meet is refused, with the reason and what can be
had instead, and nothing is written:

```
make env: SERVER=prosody has no MODE=cluster: Prosody is one process on one host (README.md "Three servers"); SERVER=ejabberd does
make env: SERVER=openfire cannot turn federation off; it has on alone. SERVER=ejabberd or prosody can.
```

"Federation" and "Checking DNS, ports and the certificate" below say more;
[docs/components.md](docs/components.md) is for developers who add a part
or a server.

## The shortest way to a running server

You need a host with Docker or Podman and compose, a domain, and ports
open as "Ports" lists them.

```sh
make env   DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme   # state/chat.example.org/
make dns   DOMAIN=chat.example.org IP=203.0.113.7              # the records to put into the domain's zone
make up    DOMAIN=chat.example.org                             # starts it; asks Let's Encrypt for the certificate
make check DOMAIN=chat.example.org                             # DNS, ports and certificate: ok or WRONG, a line each
```

The first account registers from the app. With your own certificate
instead of `CERTS=acme`, put it into `state/<domain>/certs/` before `make
up` ("Certificate"); to try things out, `make certs-selfsigned` makes one.
"Running a server" below has every setting.

```
anotherim-server/
  Makefile                 image, publish, tests, env, show, dns, check, certs-selfsigned, up/down/logs/status
  up.sh                    make up's look at the image before it starts it
  compose.yaml             ejabberd and apushd
  compose.acme.yaml        port 80 for ejabberd's own Let's Encrypt, when CERTS=acme
  compose.tackygram.yaml   the Telegram gateway beside them, when TACKYGRAM=1
  compose.deltagram.yaml   the Delta Chat gateway beside them and port 25, when DELTAGRAM=1
  compose.mux.yaml        the group rooms (MUX) beside them, when MUX=1
  compose.prosody*.yaml    the same with SERVER=prosody: Prosody, apushd, a TURN server; PostgreSQL, ACME, the parts
  env.sh                   make env: the choices read, checked together, written
  choices                  which choices are fixed once a deployment has started, and which stay free
  reserved-names           the names no client registers, the default list of all three servers
  show.sh, dns.sh, check.sh   make show; make dns; make check
  cluster.sh               make status's and make check's look at a cluster: does this node see every node it knows
  frame.sh                 what those share: reading the descriptions below
  components/<part>/       a part: its description (component) and its hooks (docs/components.md)
  ejabberd/
    Dockerfile             the image: ejabberd's release 26.12 from source with patches/, and the
                           modules compiled with its erl, their tests run in the build
    deb.Dockerfile         the .debs' build (make module-deb): the same patches and modules for
                           ProcessOne's 26.12 .deb
    ejabberd.yml           the configuration, carried by the image
    server, env.sh         its description; its part of make env: settings.env's macros
    build-modules.sh       compiles the modules and runs their tests
    test_runner.erl        runs the tests under cover; starts the ejabberd they test on
    modules/
      mod_apush/           what a device is woken for, sealed to its key (a mod_push plugin)
      mod_account_quota/   one storage quota per account: the oldest archived messages trimmed past it, a PEP publish refused
      mod_client_access/   XEP-0494: a user's sessions, FAST tokens and push registrations, listed and revoked
      mod_guests/          anonymous sessions (the rooms' guests): the fence, proof of work, rate, cap, sweep
      mod_tombstones/      a deleted account's username never registered again
    patches/               changes to ejabberd's own source that 26.12 lacks (see "Patched ejabberd")
  prosody/
    Dockerfile             the other image: Prosody 13's package on Debian trixie, mod_apush, the
                           community modules modules.sha256 pins
    prosody.cfg.lua        its configuration, carried by the image
    entrypoint.sh          waits for the certificate and PostgreSQL, reloads a changed certificate
    acme.sh                CERTS=acme with it: lego, in a container of its own
    server, env.sh         its description; its part of make env: what is refused, its files
    mod_apush/             mod_apush for Prosody (any Prosody 13: its README)
    mod_tombstones_stored/ a deleted name refused at once (until Prosody's next release)
  tests/                   live tests of the image and their client
  LICENSE                  the MIT License ("Licence" below says what keeps another)
  state/<domain>/          a deployment's settings, secrets, zone and certificate (not in git)
```

## What each server has

`SERVER` at `make env` chooses ("Three servers" below). *stock*: the server's
own release does it. *module*: a public module of its community, pinned
here. A name like `mod_apush` is ours, added. *no*: missing, with what the
user has instead. In brackets the `make` target of the live test that ran it;
a cell without one is configured and not tested here. Openfire's column is
what `make test-openfire` ran; "our plugin" there is openfire/plugin/, and
the patches are openfire/patches/ and the three patched plugins of Ignite
Realtime.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| **Accounts** | | | |
| sign-in over TLS: SASL2, Bind 2, FAST; SCRAM-SHA-256, and what a client that does not know it takes | stock; SCRAM-SHA-1 and -512 too [`test-login`] | stock; PLAIN too, inside TLS alone; modules `mod_sasl2`, `_bind2`, `_sm`, `_fast` [`test-prosody`] | stock, of Openfire's main branch (5.2.0 to be; 5.1.2 has none of SASL2, Bind 2, FAST, SCRAM-SHA-256); SCRAM-SHA-1 and -512 too [`test-openfire`] |
| password change from a session on a device's token | refused, stock [`test-login`] | refused, `mod_token_session` [`test-prosody`] | refused, our plugin [`test-openfire`] |
| open registration behind a proof of work | stock [`test-tombstones`] | no: by invitation only [`test-prosody`] | our plugin [`test-openfire`] |
| invitations | stock, any account, ten each; an `xmpp:` link, no web page | stock, the admins, or any account with `USER_INVITES=1`; an `xmpp:` link, no web page [`test-prosody`] | our plugin [`test-openfire`] |
| a deleted name never registered again | `mod_tombstones` [`test-tombstones`] | stock, and `mod_tombstones_stored` until its next release [`test-prosody`] | our plugin: kept, and freed by hand [`test-openfire`] |
| who has access to the account, revoking it (XEP-0494) | `mod_client_access` [`test-client-access`] | module `mod_client_management` with a fix, under its older namespace [`test-prosody`] | our plugin [`test-openfire`] |
| storage quota per account: 128 MiB, the oldest history goes first | `mod_account_quota` [`test-account-quota`] | `mod_account_quota` for Prosody [`test-prosody`] | our plugin, 128 MiB, without uploads; a message between two accounts of this server stays until both have let it go [`test-openfire`] |
| reserved names, which no client registers ("Reserved names") | the ACL `role_names`: 119 names, or the deployment's own list | module `mod_block_registrations`, the same list, look-alikes too | our plugin, the same list |
| **Messages** | | | |
| archive, offline | stock [`test-offline`] | stock [`test-prosody`] | the Monitoring plugin, patched, and stock [`test-openfire`] |
| carbons, bookmarks, blocking, client state | stock | stock | stock; carbons [`test-openfire`]; bookmarks: our app keeps, changes and reads them on a second client (run by hand), a client that knows only XEP-0402's own options cannot keep a second one |
| resumption (XEP-0198); a session with push held | stock; 24 hours [`test-push-dead`] | stock; 24 hours | stock; a session with push is held a day by our plugin (run by hand) |
| rooms with archive | stock | stock [`test-prosody`] | stock, with occupant ids [`test-openfire`] |
| moderation in rooms (XEP-0425) | stock | module `mod_muc_moderation` | our plugin [`test-openfire`] |
| CAPTCHA-protected rooms | stock, and patches | no: members-only rooms | no |
| Megolm key claim | `mod_megolm` [`test-megolm`] | no: a claimer uses the device's fallback key | no: a claimer uses the device's fallback key |
| **Push** | | | |
| any client (XEP-0357) | stock [`test-push`] | stock [`test-prosody-apush`] | our plugin, unit tests only; Openfire's own rooms only while the client's session lives ("Three servers") |
| our apps: who wrote, sealed; mutes; calls ring and stop | `mod_apush` [`test-push`] | `mod_apush` for Prosody [`test-prosody`, `test-prosody-apush`] | our plugin: a push sealed for the device and opened with its key [`test-openfire`]; what differs from `mod_apush`: openfire/plugin/README.md |
| accounts of other servers (`PUBLIC_PUSH=1`): says only that a message came, a call does not ring as a call | apushd [`test-push-public`] | apushd | apushd; not tested here |
| **Gateways and groups** | | | |
| Telegram (`TACKYGRAM=1`) | stock (26.12 has what was our `mod_privilege` patch) | stock, and module `mod_privilege` for the gateway's name alone; its contacts are in the roster at once as mutual [`test-prosody`: it connects and is granted that; the gateway's own tests ran against Prosody by hand] | our XEP-0356 plugin, for the gateway's name alone [`test-openfire`: it connects and is granted that]; groups come as invitations, each to be accepted, until tackygram 0.7 is the stable one |
| its media links (`/tg/`) and upload slots | the gateway's own port; stock | the gateway's own port; stock | the gateway's own port; the HTTP File Upload plugin, patched |
| Delta Chat (`DELTAGRAM=1`), no released image yet | stock | stock, and module `mod_privilege` for the gateway's name alone; mail to an address nobody has is dropped at each message, not for an hour at a time [`test-prosody`: it connects and is granted that; the gateway's own tests ran against Prosody by hand] | our XEP-0356 plugin, for the gateway's name alone; configured, not run on Openfire yet; it needs a deltagram later than 0.0.6 (with 0.0.6 the groups' bookmarks are lost) |
| MUX (`MUX=1`): text channels | a component [`test-mux`: it connects] | a component: a room made, written to, its archive read [`test-prosody`] | a component: a room is made there [`test-openfire`] |
| MUX: voice | in MUX's own container | the same | the same |
| MUX: guests from a link | `mod_guests` [`test-guests`] | `mod_guests` for Prosody [`test-prosody`] | our plugin: the login, its proof, fence and number [`test-openfire`]; a guest inside a MUX room is not tested |
| Matrix (`MATRIX_GW=1`): switched off, refused by `make env` ("Matrix") | `mod_matrix_gw`, still run by its own rig [`test-matrix`] | no | no |
| Matrix (`MATRIGRAM=1`), no image yet | the component's place, configured | the same | the same |
| sticker packs on `pubsub.<domain>` | stock | stock, nodes made by the admins | not tested here |
| **Files and calls** | | | |
| uploads (XEP-0363) | stock [`test-login`] | stock, 1 GiB an account a day [`test-prosody`] | the HTTP File Upload plugin, patched [`test-openfire`]; no limit per account, and not in the quota ("Uploads") |
| SOCKS5 proxy for transfers between clients | stock [`test-login`] | stock, and `mod_proxy65_flush` (its last block waited for the sender to hang up) [`test-prosody`] | no: uploads (Openfire's own proxy relays only the older XEP-0096 transfers unless told to relay anyone's, with no access rule and no limits) |
| STUN and TURN with credentials (XEP-0215) | stock | stock, with eturnal beside it [`test-prosody`] | the External Service Discovery plugin, patched, with eturnal beside it [`test-openfire`] |
| **Running it** | | | |
| certificates: files, Let's Encrypt | stock [`test-acme`] | stock, with lego beside it for Let's Encrypt [`test-prosody`] | files: a new one is served without dropping the clients, a patch [`test-openfire`]; Let's Encrypt with lego beside it, configured |
| backup | `pg_dump`, the `uploads` volume, `state/<domain>/`; with matrigram its volume `matrigram` (the signing key) | `pg_dump`, the `prosody` volume, `state/<domain>/`; with matrigram its volume | `pg_dump`, the `openfire` volume, `state/<domain>/`; with matrigram its volume |
| a cluster (`MODE=cluster`) | stock, and patches [`test-cluster`] | no: one process | no: one Openfire |

### Tested: servers and components

How far each server has been run together with each part, on 2026-12-24,
19:59. Numbers are checks passed / failed. **whole**: the full run of that
version, clean, or with each failure shown to be the test's. **part**: some
of it, or an earlier version, as named. **none**: never run together. The
work goes on; this table is renewed with it. No push to a phone was tried
with a real foreign client yet, on any server.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| the server with our parts | **whole**, 26.12: one person's day on `make env`'s default 30/0, the upgrade 77/0, push 70/0, two kinds of registration at once 70/0, guests 61/0, reserved names 31/0, two domains with a MUX each 54/0, MUX beside its rooms 35/0. part: a cluster of three nodes 95/0 and of three hosts 56/0; a node stopped, one killed and replaced while three people wrote: 3788 messages, none lost, none doubled; a rolling upgrade from 26.09 to 26.12 with people writing: 49/0, 4967 messages, none lost, one doubled; a host that vanishes without a word loses some of its people's messages of that minute (15 of 844) | **whole**, with MUX 0.3.3 and tackygram 0.6.5: 81/0; 93/0 with ten restarts; federation 14/0 | **whole** for what it offers, on our image from its main branch: 111/0, one failure expected, Openfire's own (bookmarks with their publish options); the archive in the order sent, guests behind their fence. No Delta Chat, no real Telegram account, no Apple or Google push in it |
| the server with nothing of ours | part, 26.12: one person's day on ProcessOne's package 18/0, who has an account 16/0 | **whole**, 13.0.1 and 13.0.9 on files, SQLite and PostgreSQL: all clean, every failure the test's own and repeated; a message, a room and a mention are pushed, a call as an ordinary message, rooms no more once the session has ended | part, the released 5.1.2: 13/2, the tests' own faults; a message is pushed, a call is not; a room's message and a mention are, while the phone's session is held |
| that server with our modules added by its owner | part, 26.12, ProcessOne's package: with the push module alone one person's day 20/0, pushes 60/0, and 56 of 56 with a push server elsewhere; a room's only when its owner allows MUC/Sub; with the client-access module alone 20/0 | **whole**, 13.0.1 and 13.0.9: all six modules 96/0, the package put on, upgraded and taken off 38/0, each alone clean | part: on main 16/0, a message, a call, a room's message and a mention pushed, also after a restart, a room's only while the phone's session is held; on the released 5.1.2 one person's day too, a frozen phone, privileges for gateways 30/0, moderation stays off there. |
| [MUX](https://dev.another.im/another-im/mux) 0.3.2 | **whole**: 171/0; as the only rooms 25/0 | **whole**: 163/0; beside its own rooms 10/0 | part: the plugin's start and stop |
| MUX 0.3.3 | **whole**: 171/0 | **whole**: 163/0 | none |
| MUX 0.4.0-rc1, a pre-release | **whole**: 268/0, the same before and after its review's mends; as the only rooms 33/0; its unit suite 677/0 | **whole**: 258/0, likewise; as the only rooms 10/0, a phone rings for them | **whole** on our image: 242/12, all twelve about guests; with the proof of work and MUX told how Openfire names guests, as our release does, the guests' suites 27/0; on the released 5.1.2 only the plugin's start and stop |
| the same, a new and an older client in one encrypted group | clean | clean | none |
| [tackygram](https://dev.another.im/another-im/tackygram) 0.6.5 | **whole**: 2200/0 with privileges; part: 2163/1 without, the test's own timing | **whole** without privileges: 2162/0; part with them: 1496/4, six parts of ten, none of the four the gateway's | part, 0.6.4: 2161/0 |
| tackygram 0.6.6 | **whole**: 2200/0 with privileges, 2164/0 without | none; 0.6.5 above | the plugin's start and stop |
| tackygram 0.7.0-rc1, a pre-release | whole suite: 2203/0 with privileges, 2165/0 without | whole suite: 2184/0 with privileges, 2163/0 without | whole suite without privileges, on the plain server: main 2157/0, 9 skipped; the released 5.1.2 2163/0 |
| [deltagram](https://dev.another.im/another-im/deltagram) 0.0.6 | part: 353/1 | part: 343/11 | none |
| deltagram 0.1.0, a tag only | part: 80/0 | none | part: 169/1, a wrong test, without rooms |
| deltagram 0.2.0-rc1, in work | part, 26.09: all its cases 665/0 with privileges, 658/0 without, the mail side a stand-in; against Delta Chat's own core so far with the older gateway | none | none |
| matrigram 0.1.0-rc1, in work | part, with a real Synapse and Element Web, on 26.09: one-to-one messages, rooms, calls with sound both ways, against a test peer and not yet a real XMPP app; files and 26.12 not yet | part, with a real Synapse and Element Web: the same, all clean | none |
| all parts at once | MUX 0.3.3 and tackygram 0.6.5: 41/0 | MUX 0.3.3 and tackygram 0.6.5: in the whole run above | MUX 0.3.3 and tackygram 0.6.5: in the whole run above |
| a person's day with our real client engine (libtacky 1.4.5 and 1.5.0-rc1) | its move from 0.1 with 1.4.5 and 1.5.0-beta1 seen | **whole**: 51/0 | none |
| real clients of others, one run each, night of 2026-12-25 | part. Dino 0.5.1: log in, a password change in the app, messages, rooms and pictures each way, all encrypted, a correction, messages while offline, a second device with the archive, an audio call to another Dino heard both ways. Conversations 2.21.5: log in, an account by an invitation link (not openly), encrypted messages and rooms, pictures, messages while it was closed. Gajim 2.1.1: log in, an account (the proof solved on a web page), encrypted messages with Conversations, rooms, pictures. Profanity 0.15.0: log in, messages, a public room; it cannot register. No call through a NAT | part. Dino 0.5.1: log in with PLAIN inside TLS, encrypted messages each way | part. Dino 0.5.1: log in, encrypted messages each way |
| the move of a 0.1.x deployment | **whole**: 32/0 with 300,000 messages; by the README's own commands in one shell 37/0, an empty or a cut file stops it; our client engine sees nothing but an ordinary restart | | |
| parts turned on, off and on again on a running server | **whole**: 43/0; an update of a running one 18/0, 35 seconds | **whole**: 43/0; every switch restarts the server | not yet |

## What the server does

With ejabberd; what of it Prosody and Openfire have is in the table above.

| | |
|---|---|
| **registration** | In band (XEP-0077) behind a proof of work: an XEP-0158 SHA-256 hashcash, `captcha_pow` with `mod_register`. Invitations (XEP-0401, XEP-0445) register without one. One registration per IP per `REGISTRATION_TIMEOUT`. A client that pings while its user solves the proof on the web page (Gajim) keeps its stream (`mod_tombstones`), up to `negotiation_timeout`, 120 s from the connection. The username of a deleted account is never registered again (`mod_tombstones`, see "Deleted accounts" below), and no client registers a reserved name ("Reserved names"). |
| **room joins** | A room its owner made CAPTCHA-protected challenges a newcomer with the same XEP-0158 proof of work (`captcha_pow`), which the client solves by itself, or, for a client that cannot, a web browser on the challenge's page (`/captcha` on 5443, linked from the challenge); the release needs patches of ours for it (see "Patched ejabberd"). |
| **login** | Any standard client's. On ejabberd and Openfire: SCRAM-SHA-1 (RFC 6120's mandatory mechanism), -256 and -512, each with channel binding, over TLS alone, and no PLAIN; passwords are stored only as those three hashes. SASL2 (XEP-0388) with Bind 2 and FAST tokens (XEP-0484) for clients that know them. A client takes the strongest it knows, and XEP-0474 lets it see that nobody shortened the list on the way. **An account made with 20261225.0, or moved from 0.1.x, needs its password set once more** before Dino 0.5 can log in to it, on ejabberd. On Prosody: SCRAM-SHA-256 with channel binding, and PLAIN inside TLS. See "Login" below. |
| **push** | XEP-0357 by `mod_push`, with `mod_apush` deciding each push to another.im's apps (other clients' registrations, such as Conversations' or Monal's, are `mod_push`'s alone): an incoming message or call only, the summary sealed to the device's key and naming the contact or room as the user's roster and bookmarks do; muted chats, mentions-only rooms and a grace period while the user is active elsewhere are held. A room's message that mentions the user (the nick, a XEP-0372 reference, or a XEP-0513 mention by occupant id, JID or `#channel`) is flagged `mention` in the summary and is never held by the window; a message sent quietly (`https://ns.another.im/hints/0`'s `<silent/>`) is flagged `silent`, pushed all the same. A burst in one chat is one push at once and, after a 20-second window, one with the latest count. A chat read or answered on one device sends the others whose app is frozen or killed, and that asked for it (the Android app), a silent read push, so that the chat's notice goes (`read_push`). A call answered or declined on one device, or given up by the caller, sends the other devices it rang a `callend` push, so that they stop ringing. The App Server is [apushd](https://dev.another.im/another-im/apushd). Details: `ejabberd/modules/mod_apush/README.md`. |
| **sessions** | `mod_client_access`, XEP-0494 Client Access Management (`urn:xmpp:cam:0`, 0.1.0) for the user's own account: the live sessions (device and software as the SASL2 user agent named them, address, resource, since when), sessions waiting for XEP-0198 resumption, clients holding a FAST token and push registrations, each a client with first and last seen; revoking one deletes its tokens and push registrations and ends its sessions (a hibernated one not resumable), so only the password lets it back. A client not connected is remembered 30 days, its address not kept. Details: `ejabberd/modules/mod_client_access/README.md`. |
| **uploads** | XEP-0363 on `upload.<domain>` by the release's own `mod_http_upload`, the files in the `uploads` volume, behind the operator's TLS proxy. See "Uploads" below. |
| **account quota** | 128 MiB per account over what the server keeps for it (`mod_account_quota`): PEP (XEP-0163: the avatar, OMEMO, bookmarks, the sync store, sticker packs, saved items…), the vCard, private storage, the offline spool and the message archive; not uploads. Soft: hourly, an account past it loses its oldest archived messages until it is within it, and nothing else is ever deleted; a PEP publish that would take PEP + vCard + private storage past it is refused with `<resource-constraint/>`. `ejabberdctl account_quota_usage USER HOST`, `account_quota_cleanup`, `account_quota_cleanup_account USER HOST`. Details: `ejabberd/modules/mod_account_quota/README.md`. |
| **Telegram** | Optional: the gateway [tackygram](https://dev.another.im/another-im/tackygram) as the component `telegram.<domain>`, with the XEP-0356 privileges `mod_privilege` grants that name alone. See "Telegram" below. |
| **Delta Chat** | Optional: the gateway [deltagram](https://dev.another.im/another-im/deltagram) as `delta.<domain>` and the domain's mail server on port 25, so every user is reachable at their JID from Delta Chat. It has no released image yet. See "Delta Chat" below. |
| **sticker packs** | A catalogue of public XEP-0449 packs on `pubsub.<domain>`, published by the admin (libtacky's `tackyd stickers publish`) and by the Telegram gateway (sets its users import). See "Sticker packs" below. |
| **user directory** | None by default. An organisation that wants one turns on stock `mod_vcard` search (XEP-0055, `vjud.<domain>`), commented out in `ejabberd.yml`; it lists everyone, no opt-in. See "User directory" below. |
| **group rooms (MUX)** | Optional: the component [MUX](https://dev.another.im/another-im/mux) as `mux.<domain>`: rooms of text, voice and feed channels with members, roles and invite links, open to the users of every server over federation; any MUC client joins a text channel as an XEP-0045 room. See "Group rooms (MUX)" below. |
| **guests** | With the group rooms: anonymous logins (SASL ANONYMOUS, RFC 4505) on the domain itself, for whoever opens a room's link without an account, after a proof of work, at most 20 an address a minute and 1000 at once. A guest is a random user for one session that writes only to itself, the domain and the rooms (`mod_guests`), and everything ejabberd kept for it goes when it leaves, or at the next start after a crash. See "Guests" below. |
| **file transfer** | A SOCKS5 bytestreams proxy (XEP-0065, `mod_proxy65`) as `proxy.<domain>` on port 7777, for the local users: the relay a Jingle file transfer's SOCKS5 transport (XEP-0260) falls back on when the two peers cannot connect to each other. It names the server's public `IP` as its streamhost; each transfer is held to 2 MiB/s (the admin's not), a user to ten at once. |
| **calls** | STUN and TURN on 3478 (udp and tcp, relay ports 49160-49199 udp); `mod_stun_disco` (XEP-0215) gives every client temporary TURN credentials. |
| **the rest** | Message archive (MAM), MUC on `conference.<domain>`, PEP and bookmarks, carbons, avatars, blocking, stream management, client state, server pings (XEP-0199: a client silent for two minutes is pinged and, unanswered in 32 seconds, disconnected; one with stream management is asked for an acknowledgement instead, given 60 seconds, and its session then held for resumption, five minutes, or `mod_push_keepalive`'s 24 hours with push enabled), vCard, the WebSocket and host-meta on 5443, the admin API on the loopback's 5280. |

Everything that lasts is in PostgreSQL ("PostgreSQL" below); mnesia holds
only what lives in RAM (sessions, routes, the online rooms).

### Namespaces

another.im's own XMPP namespaces are `https://ns.another.im/<name>/<n>`
(libtacky 1.3 on), and only these: every module, the Matrix gateway
and apushd read, advertise, answer and send them alone.

## Three servers

`SERVER` at `make env` chooses the XMPP server of a deployment: `ejabberd`
(the default, and what a `state/<domain>/` without `SERVER` is), `prosody`
or `openfire`. All three are run the same way: the same `make` targets,
state directory, clients, apushd and parts, a live test suite each (`make
test-prosody`, `make test-openfire`, and ejabberd's many). They are not the
same size ("What each server has" above): a cluster is ejabberd's alone; a
proof of work in front of open registration ejabberd and Openfire have,
while Prosody registers by invitation; and Openfire is the youngest here,
built from its main branch.

```sh
make image SERVER=prosody              # until it is on the registry
make env  SERVER=prosody DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme
make dns  DOMAIN=chat.example.org IP=203.0.113.7
make up   DOMAIN=chat.example.org      # and make logs, status, down: SERVER is remembered
docker compose --env-file state/chat.example.org/compose.env exec prosody \
    prosodyctl shell invite create_account --admin ann@chat.example.org
```

The last line prints the link the first account, an admin, registers with:
under the name the line gives, any name of a person's. Not `admin`: no
name is an admin's by itself there, and `admin` is a reserved name that no
invitation registers ("Reserved names"), so that link could not be used.
With Openfire the same four `make` lines with `SERVER=openfire`; its first
account is `admin`, whose password `make env` made
(`ADMIN_PASSWORD` in `state/<domain>/openfire.env`), and `HEAP=1g` bounds
the Java heap (512m unless given). **`SERVER=openfire` is experimental in
this release**: it is built from Openfire's main branch, not from a released
version. With `TACKYGRAM=1` a user gets her Telegram groups there as
invitations, each to be accepted, until tackygram 0.7 is the stable one.
Rooms and push there: with `MUX=1` the rooms of MUX are pushed. Openfire's own
rooms are pushed only while the phone's session lives: while a session that
ended cleanly is held (measured: a room's message and a mention are pushed
then), or for some four to six minutes after the phone falls silent (by the
code, not measured yet).

`SERVER` is fixed once the deployment has started ("What you choose"):
`make env` refuses another for the same `state/<domain>/` from the first
`make up` on. **Nothing in this release moves a deployment from one server
to another**: accounts, rosters and archives stay with the server that
made them. The import from another server is written and not released
yet.

### How they differ, beyond the table

- Prosody's registration has no proof of work or CAPTCHA to put in front of
  an open one, so it is closed; the rate per IP is the same. There an
  attempt counts against the address's turn whether it holds an
  invitation or not (by reading, not run): where every client comes from
  one address ("Ports": rootless Podman), a stranger who tries once in
  ten minutes keeps every invited person out.
- A client silent for four minutes is asked for an acknowledgement
  (XEP-0198) and gone after eight; ejabberd asks after two, gone in three.
  Prosody does not notice a silent client without stream management.
- Federation wants a valid certificate of the other server
  (`s2s_secure_auth`); ejabberd here also takes dialback.
- A certificate replaced in `certs/` is noticed within a minute; ejabberd
  wants `ejabberdctl reload_config`.
- No admin interface is published: no web admin, no API; `prosodyctl`
  talks to a socket inside the container.
- Rooms and push. Prosody's own rooms write to those who sit in them: a
  phone whose session has ended (five minutes after its first notice, or
  at a restart) is not rung for a room until the app is opened again; that
  is Prosody's, with or without `mod_apush`. The group rooms deliver to a
  member without a session (MUC/Sub's wrapper to the account), which
  Prosody stores and pushes and `mod_apush` opens: on Prosody take
  `ROOMS=mux` (or `MUX=1` beside) for rooms that ring.
- Pushes while apushd is away, or not up yet after a start of the whole
  deployment. All three hold them: the latest message of each chat for two
  minutes, a call for one, sent when apushd is back unless it was read or
  ended meanwhile (ejabberd: `make test-push-dead`; Prosody: `make
  test-prosody`; Openfire by its unit tests, not seen live). Prosody holds
  a thousand at most and sends them some ten a second.

### An Openfire without our plugins

`make image SERVER=openfire PATCHES=0 PLUGIN=0` builds stock Openfire with
Ignite Realtime's own plugins, and `make test-openfire` on that image says
what the rest adds: the cases a patch or our plugin makes pass are marked
as expected to fail there. A stock Openfire of the same line has the
faults ours has patched (a new certificate not served until a restart, the
component's sender not checked, a removed account's personal nodes kept),
and a device's first contact with an offline one uses the fallback key (no
Megolm key claim). An Openfire with its own defaults delivers a chat
message for a bare address to one of the person's sessions, not to all,
unless `route.all-resources` is `true` (our image sets it, with or without
our plugin); RFC 6121 8.5.2.1.1 allows either. The two plugins
(`openfire/plugin/`, `openfire/privilege-plugin/`) can be added to a released
Openfire 5.1.2 too, for push and XEP-0356: what to set, and what is off there,
is in their READMEs. In the container, `openfirectl` has `status`, and with
our plugin `quota`, `quota-cleanup`, `tombstones` and `free` (a deleted
name given free). What our plugin does and how it differs from `mod_apush`:
[openfire/plugin/README.md](openfire/plugin/README.md).

### What `make env` refuses

With `SERVER=prosody`, saying why and writing nothing: `MODE=cluster` (and
`NODE`, `SEED`, `ERL_DIST_PORT`, `UPLOAD_DIR`), `MORE_DOMAINS`,
`FEDERATION` as a list of domains, `POW_DIFFICULTY`, `SQL_POOL` (Prosody
has one connection to PostgreSQL). With `SERVER=openfire`: `MODE=cluster`
and its settings, `USER_INVITES`, `MORE_DOMAINS`, `FEDERATION` other than
`on`. With `SERVER=ejabberd`: `USER_INVITES`. `MATRIX_GW=1` is refused
with every server ("Matrix"). Every other setting is the same on all
three; `make show` lists which part goes with which server.

### How the Prosody one is made

- **The image** (`prosody/Dockerfile`, `anotherim-server-prosody`) is
  stock Prosody plus modules: Prosody 13.0.9's own package on Debian trixie
  with Lua 5.4, nothing of it changed. It runs as uid 9000 with no
  capabilities. The modules added:

  | module | from | for |
  |---|---|---|
  | `mod_sasl2`, `mod_sasl2_bind2`, `mod_sasl2_sm`, `mod_sasl2_fast` | prosody-modules, pinned | SASL2, Bind 2, resumption inline, FAST |
  | `mod_client_management` | prosody-modules, pinned, with a fix (`prosody/patches/`: revoking a connected client left its token valid) | XEP-0494: who has access to the account |
  | `mod_privilege` | prosody-modules, pinned; loaded with a gateway | XEP-0356 for `telegram.<domain>` and `delta.<domain>` alone: roster, messages, iqs on pubsub and, for the first, the blocklist |
  | `mod_muc_moderation` | prosody-modules, pinned | XEP-0425: moderation in rooms |
  | `mod_block_registrations` | prosody-modules, pinned | the reserved names, which no invitation registers ("Reserved names") |
  | `mod_guests` | here; loaded with `MUX=1` | the rooms' guests, as "Guests" below says for ejabberd: proof of work, fence, rate, cap, nothing kept |
  | `mod_account_quota` | here | 128 MiB an account for PEP, private storage, offline and archived messages: `prosodyctl shell quota usage ann@<domain>`, `quota trim <domain>` |
  | `mod_token_session` | here | no password change from a session signed in with a token |
  | `mod_proxy65_flush` | here | the bytestreams proxy sends a file's last block at once (a fault of 13.0's `server_epoll`; goes when it is fixed) |
  | `mod_apush` | here | what is pushed to another.im's apps, sealed; and dropping a dead registration, which 13.0's `mod_cloud_notify` fails to |
  | `mod_tombstones_stored` | here | a deleted name refused at once; 13.0's `mod_tombstones` forgets one until a restart (fixed in Prosody's trunk; the module goes with that release) |

- **The configuration** (`prosody/prosody.cfg.lua`) is the same
  everywhere; a deployment is `settings.env`, `prosody.env` (0600, the
  secrets) and `turn.env` (0600) in `state/<domain>/`.
- **PostgreSQL** as with ejabberd, bundled or yours (`SQL_HOST`; the
  database and user are `prosody` by default, the database in UTF-8):
  accounts, rosters, archives, rooms, PEP, registrations. Prosody makes
  its tables itself, so there is no `make pg-schema`. Its queries block the
  one process while they run: right for a community of some hundreds, not
  for ejabberd's sizes. The uploaded files are in the volume `prosody`.
- **Certificates.** PEM files in `state/<domain>/certs/` as for ejabberd,
  or with `CERTS=acme` those the service `acme` gets over HTTP-01 on port
  80 for the same names and renews 30 days before their end. Prosody waits
  for the first one, looks for a change every minute and takes a new one
  without a restart or a dropped connection. Two valid certificates for
  one name: Prosody takes either, so replace the old one.
- **Components** are all on the loopback's 5347, 5348 and 5350 to 5352,
  each with its own secret; Prosody lets a component speak as its own name
  alone.

### A Prosody without our modules

Nobody has to install anything of ours. What a user of a stock Prosody 13
has, with its own modules (`smacks`, `mam`, `carbons`, `pep`, `csi_simple`,
`cloud_notify`, `http_file_share`, `invites`, `turn_external`) and the
usual community ones (`sasl2` and its three, `client_management`,
`muc_moderation`):

- **The app**: everything but extras. Sign-in with tokens, chats, OMEMO,
  history, rooms and their moderation, files, calls, the sessions list. The
  phone is woken by Prosody's own `mod_cloud_notify` through
  `push.another.im`: messages, room messages, mentions and calls arrive as
  a notice that says "New message" and no more. A call comes as such a
  notice, not as ringing, and twice (Prosody publishes it at once and again
  with the session's queue). A phone whose app is frozen with its connection
  open gets the first message after about 30 seconds and a later one only
  when the connection is given up, minutes after.
- **Rooms, on any Prosody**: a room writes to those who sit in it. A
  sleeping phone is rung for its rooms until its session ends, which is
  Prosody's `smacks_hibernation_time` after the phone's FIRST notice (10
  minutes by Prosody's default, 5 in this image), and after a restart of
  the server not at all, until the app is opened again. One-to-one chats
  are not touched by this, and nothing is lost: the room's archive has it.
  `mod_apush` does not change it. The group rooms do (`ROOMS=mux`, or
  `MUX=1` beside): they send a member who is not in the room its messages
  to the account, which Prosody stores and pushes.
- **What `mod_apush` adds**: the notification says who wrote and how many
  (sealed to the device) instead of a plain "New message"; no wake-ups for receipts, typing and
  signals; muted chats and mentions-only rooms decided on the server, not
  on the woken phone; a notice withdrawn when the chat is read elsewhere;
  a call as a call, once, and its ringing stopped when another device
  answers or the caller gives up; each message within 5 seconds to an app
  the phone has frozen.
- **MUX**: a component (XEP-0114), nothing of Prosody's to install. Guests
  from a link need anonymous logins on the domain, which are an extra of
  ours (`mod_guests`, on either server).
- **The Telegram gateway**: a component as well. Without the community
  `mod_privilege` everything is bridged but your own messages from other
  Telegram devices; contacts come into the roster as you write to them, not
  at once, groups come as invitations, and the two blocked lists are apart.

### Our modules on a Prosody of your own

`make modules SERVER=prosody` makes one Debian package of our six modules,
`dist/prosody-modules-anotherim_<version>_all.deb` and its checksum, for a
Prosody 13 you keep yourself (Debian 13's own, or packages.prosody.im's).
It enables none; [prosody/MODULES.md](prosody/MODULES.md), which is in the
package too, says for each what it gives, what it needs, what to paste, how
to see that it works and how to remove it.

### Accounts and invitations

`prosodyctl shell` in the container (`docker compose --env-file
state/<domain>/compose.env exec prosody prosodyctl shell ...`):

```sh
invite create_account <domain>               # a link for one new account, any name, a week
invite create_account --admin ann@<domain>   # an admin's, under that name; not a reserved one such as admin
invite create_reset ann@<domain>             # a new password for ann, by link
user list <domain>
user delete ann@<domain>                     # her name is not registered again
user clients ann@<domain>                    # who has access to the account
```

An admin's client makes the first two itself (ad-hoc commands), and every
account makes contact invitations, which register an account too with
`USER_INVITES=1`. That is off by default because Prosody does not limit
them: one invited stranger could make accounts without end.

## Running a server

```sh
make env  DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme
make dns  DOMAIN=chat.example.org IP=203.0.113.7 IP6=2001:db8::7
make up   DOMAIN=chat.example.org
make status DOMAIN=chat.example.org     # also: make logs, make down
make update DOMAIN=chat.example.org     # later: fetch the images anew, then up ("Images")
```

`make env` writes everything a deployment is into `state/<domain>/`. `make
up` runs compose on it:

```sh
docker compose --env-file state/chat.example.org/compose.env up -d    # or podman compose
```

`make up` does more than that line:

- it asks the image whether it knows the settings the deployment relies
  on, and does not start one that would ignore them;
- it marks the deployment as started (from then on some choices are
  fixed, "What you choose");
- it takes away the containers of a part that was turned off, and says
  which; their volumes stay;
- when the server's own container has to be made anew (a new image, a
  part turned on or off that changes its ports or settings), it says so,
  and on Podman stops all of the deployment's containers and starts them
  again: apushd and the parts run in the server's network, and Podman
  does not replace a container others depend on. With Docker, compose
  replaces the server's container itself, the shorter way (not run by us
  on Docker). Either way everybody is disconnected while the server
  starts anew, and reconnects by themselves; no volume is touched.
  Measured on Podman, on a loaded machine: 35 seconds from `make up` to
  the server answering again. On ejabberd, turning the group rooms on or
  off does that (MUX adds ports to the server's service) and turning the
  Telegram gateway on or off does not. On Prosody every switch of a part
  does, the Telegram gateway's as well; and with Prosody's own rooms a
  phone then gets no pushes for them until its app is opened again
  ("How they differ, beyond the table"). A `make up` with nothing changed
  touches no container;
- with `CERTS=acme` it asks for the certificate once (below).

Compose can be used the same way by hand; it does none of these.

An `IMAGE` (or a part's `..._IMAGE`) exported in your shell goes before
the one `make env` wrote: compose reads the environment first, and the
deployment would run another image than `compose.env` names. Give images
to `make env`, not to the shell that runs `make up`.
`IP` is the server's public IPv4 address: the TURN relay's, and the zone's.

### PostgreSQL

ejabberd keeps everything that lasts in PostgreSQL: accounts, rosters,
vCards, the archive, offline messages, PEP, rooms, push registrations,
FAST tokens, invitations, tombstones (every module's stock SQL backend,
`default_db: sql`); its tables it makes itself at start
(`update_sql_schema`). mnesia keeps only what is rebuilt: sessions, routes,
the online rooms, caches.

- By default `make env` adds a PostgreSQL of its own (`compose.postgres.yaml`,
  PostgreSQL 17 pinned in the Makefile's `POSTGRES_IMAGE`): the service
  `postgres`, its data in the volume `postgres`, nothing published, its
  password generated once into `secrets.env`. Nothing to prepare; ejabberd
  starts once it answers.
- `make env ... SQL_HOST=db.example SQL_PASSWORD=...` uses yours instead (a
  managed PostgreSQL, or your own): `SQL_PORT` (5432), `SQL_DATABASE` and
  `SQL_USER` (`ejabberd`), `SQL_SSL=1` for TLS. The database and the user
  exist and the user owns the database; then `make pg-schema DOMAIN=...`
  applies `ejabberd/sql/` before ejabberd first starts on it. (`make
  pg-schema ... SERVER_TABLES=1` also has ejabberd make its own tables,
  by a first start that publishes no port and is ended: for an import
  that must come before anybody reaches the server, "Moving a 0.1.x
  deployment".) `SQL_HOST=postgres`
  goes back to the bundled one.
- `SQL_POOL` is the connections a node opens (10; 32 past tens of
  thousands of users); `max_connections` must hold every node's pool
  (the bundled one has 200).

Backups are PostgreSQL's (`pg_dump`); the `database` volume holds mnesia's
RAM tables' schema, the ACME certificate and nothing else that lasts. A
deployment of the 0.1 line (mnesia and SQLite) is moved by hand
("Moving a 0.1.x deployment").

### Modes and cluster

`make env MODE=single` (the default) is one node, `ejabberd@localhost`.
`MODE=cluster` makes this host one node of several on one PostgreSQL;
everything else (the image, `ejabberd.yml`, the parts) is the same. The
nodes hold nothing that lasts (mnesia has only RAM tables), so a broken
node is wiped and joins again. `MODE` is chosen before the first start: it
is fixed after it ("What you choose"), since the uploads lie elsewhere in
a cluster.

```sh
# the first host (10.0.0.1), its bundled PostgreSQL published on 10.0.0.1
# for the others; or SQL_HOST=... of your own on every node. With MUX=1 or
# TACKYGRAM=1 also CLUSTER="10.0.0.1 10.0.0.2 ..." ("Components", below).
# The certificate goes into state/<domain>/certs/ before make up
make env DOMAIN=chat.example IP=203.0.113.7 MODE=cluster NODE=10.0.0.1 UPLOAD_DIR=/srv/uploads
make up DOMAIN=chat.example
# each other host: the first's state/<domain>/ copied (the same secrets,
# cookie, keys and certificate; how, below), then
make env DOMAIN=chat.example IP=203.0.113.8 MODE=cluster NODE=10.0.0.2 SEED=10.0.0.1 \
    SQL_HOST=10.0.0.1 UPLOAD_DIR=/srv/uploads
make up DOMAIN=chat.example
make status DOMAIN=chat.example        # every node; it fails, with a line, when this node does not see one it knows (make check too)
make dns DOMAIN=chat.example IP=203.0.113.7 NODES="203.0.113.7 203.0.113.8"
```

The copy of the state directory: a plain `cp -a` or `scp` stops with
"Permission denied", since a part's key in it (the Telegram gateway's)
belongs to the container's user. From the repository's directory on the
first host:

```sh
# rootless Podman (tried between two directories of one machine, not over ssh)
podman unshare tar --numeric-owner -C state -cf - chat.example |
    ssh HOST2 'cd anotherim-server && mkdir -p state && podman unshare tar --numeric-owner -C state -xpf -'
# Docker, or as root (by reading, not tried): the operator needs the same numeric uid on both hosts
sudo tar --numeric-owner -C state -cf - chat.example |
    ssh HOST2 'cd anotherim-server && mkdir -p state && sudo tar --numeric-owner -C state -xpf -'
```

- `NODE` is the host's private IPv4 address; the node is `ejabberd@<NODE>`
  and listens for the others on `ERL_DIST_PORT` (4370) alone, published on
  `NODE` (`compose.cluster.yaml`; no epmd). Open it, and 5432 to the
  PostgreSQL, between the nodes only (a private network or WireGuard); the
  cookie is `ERLANG_COOKIE` in `secrets.env`. Erlang's distribution is not
  encrypted: TLS for it (`-proto_dist inet_tls` with the server's
  certificate, through `ERL_OPTIONS`) is the operator's, off by default.
- `SEED`: a node with no cluster yet joins the seed's at start
  (`ejabberdctl join_cluster`), once; the nodes may start at once (on an
  empty database they make the tables one at a time). After a restart a
  node finds itself listed. `make leave` takes this node out:
  it stops and another running node removes it from the cluster; `make up`
  brings it in again. **A host lost for good** cannot leave by itself:
  `make forget DOMAIN=... NODE=<its private address>` on a host that runs
  takes it out. A new one at the same address needs no `forget`: with an
  empty `database` volume (the node's own; NOT `postgres`, which holds the
  accounts and the messages) and `SEED=` a host that runs, it joins in the
  old one's place. **The first host too must then be given `SEED=`**: it was made
  without, and an empty node without `SEED` starts a cluster of its own on
  the same PostgreSQL, two servers that do not know each other's sessions
  (`make env DOMAIN=... IP=... SEED=10.0.0.2`, then `make up`). With the
  bundled PostgreSQL `make env` refuses `SEED=` on the first host: there
  take every host down, empty their `database` volumes and start the first
  one first (by reading, not run at the same address). To run it alone
  instead, empty its `database` volume, again NOT `postgres`, and `make
  env` without `SEED` first (its mnesia still names the cluster). A node that was single first starts with an empty `database`
  volume (its mnesia names the old node).
- **The first host's own private address changes.** With the bundled
  PostgreSQL (run live, 29 of 29): `make down` on every host and the
  `database` volumes emptied (the node's own; NOT `postgres`, which holds
  the accounts and the messages); on the first `make env ... NODE=<new> CLUSTER="<new> ..." CONVERTED=1`, without
  `SEED`, and `make up`; then on each other host `make env ...
  SQL_HOST=<new> SEED=<new> CLUSTER="<new> ..." CONVERTED=1` and `make up`.
  With a PostgreSQL of your own (its settings tried with `make env`, the
  rest by reading, not run) the others may run on: the first alone is
  taken down, its `database` volume emptied, and joins them with `make env ...
  NODE=<new> SEED=<a host that runs> CLUSTER="<new> ..." PARTS_HERE=1`
  (without the last, MUX and the gateways would run on no host).
- Clients: `make dns ... NODES=` gives every node an A record and an SRV
  target of equal weight, or put a TCP balancer in front of 5222, 5223 and
  5443. **Nothing limits password guessing in a cluster**: the limit on
  failed logins ("Ports") is off there, so the administrator's password has
  to be a long random one. A session lives on the node its connection reached; resumption and
  routing work across nodes. `CERTS=files` only (one certificate on every
  node: ejabberd's ACME answers on one); TURN and the bytestreams proxy are
  per node (`IP` is the node's public address).
- Uploads: `UPLOAD_DIR`, a directory every node mounts (NFS, CephFS),
  writable by uid 9000; `upload.<domain>` proxies to any node.
- Components: the component listeners take connections on `NODE` too
  (`COMPONENT_LISTEN` 0.0.0.0, published on the private address). apushd
  runs beside every node; MUX and the gateways run once, connected to any
  node, and every node's users reach them. They run on the host whose
  `PARTS_HERE` is 1: the one made without `SEED`, unless said otherwise;
  the others have their settings and secrets (the guests' logins with them)
  and no service of theirs. They are outside the node there and connect to
  `CLUSTER`, the private addresses of all the nodes: when the node they are
  on stops, they connect to another. Give it on that host:
  `make env DOMAIN=... IP=... CLUSTER="10.0.0.1 10.0.0.2 10.0.0.3"` (`NODES`, of
  `make dns`, are the public ones). To move them: `PARTS_HERE=0` and `make
  up` there first, their volumes (`mux`, `tackygram`) and
  `state/<domain>/tackygram/` copied, then `PARTS_HERE=1`, `CLUSTER=` and
  `make up` on the other host, and the records of `sfu.<domain>` and the
  ports they publish follow. Two that run at once split the traffic: each
  node's users would have a MUX of their own. (`ROOMS=mux` with rooms on
  more domains is not built for a cluster and refused.) **MUX is one
  instance on one server, also beside a cluster.** While its host or its
  container is away, its rooms are away: nobody enters them or writes
  there, their voice calls end, and with `ROOMS=mux` those are all the
  rooms there are. Chats between two people, the gateways and push go on.
  The rooms and their history are in MUX's store and are there again when
  it runs again; a second instance on the same store, waiting to take over,
  is described in `compose.mux.yaml` (a lease), and is not set up by `make
  env`. The Matrix
  gateway (switched off now, "Matrix" below) would run on every node, its rows in PostgreSQL
  (ejabberd/modules/mod_matrix_gw/README.md, "In a cluster").
- Hosts that lose each other. The nodes hold together through a short
  trouble: ten seconds without a packet, or a network interface gone for
  one second, changed nothing. What parts them is a link that is silent
  for more than about a minute (ten seconds held, ninety parted; the limit
  between was not looked for), or connections between them that are
  reset. They do not find each other again by themselves: each side then
  serves alone on the one database, and people on different sides get
  each other's messages only from the archive. After any trouble with the
  network between the hosts look at `make status` on each; it ends with
  an error when a node it knows is missing. Restart the node that stands
  alone (`make down`, `make up`); if all stand alone, one of them. In our
  tests, three nodes on one machine, all were together again within half
  a minute of the node's restart.
- Per node: guests' rate and cap (`mod_guests`), `mod_megolm`'s rates.
- **What people notice when a node goes** (measured with three writing 5 to
  8 messages a second, 2026-12-24; `tests/cluster-loss.sh`). A node
  stopped, or replaced by a new one, loses nothing: its people are
  signed in on another node after half a second, a room that ran on it is
  silent for up to 7 seconds. MUX and the Telegram gateway, when they were
  connected to that node, are with another after 4 to 33 seconds (five
  orderly stops; 2 after a kill), and MUX's rooms are silent that long.
  Killed, the same, but for
  a message on its way into a room of that node at that very moment (one of
  1255 in three runs): it is there only if the client sends it again. A
  message a client got no answer for and sends again may be there twice.
  A host that vanishes without a word (power, cable) is another matter: the
  others notice it only after about a minute. Messages written in that
  minute to people whose connection was on it can be missing from their
  archive, though the sender was told "received"; rooms, MUX's too, are
  silent for a minute and a half, and what is written into them meanwhile
  is there only if the client sends it again. That is ejabberd's design and
  no setting: it writes a message into the recipient's archive in the
  recipient's own session, wherever that is. `net_ticktime` in `ejabberd.yml` (60 seconds, ejabberd's
  default) shortens that minute, for all nodes at once and with all of them
  stopped: a short one takes a busy node or a brief cut for a dead one, and
  what comes of that split mnesia does not heal by itself.
- **With the bundled PostgreSQL the whole cluster hangs on the first host.**
  While its database is away nobody can log in on any node, and those who
  are signed in lose their connection within seconds of writing; ten
  seconds after it is back they are in again. Nothing that was acknowledged
  in a chat was lost in our test, but what the apps then sent again was often there
  twice. If the first host is lost for good, everything the database held
  is lost with it, whatever the other nodes do. A cluster that is to
  outlive any one host has its PostgreSQL elsewhere, with its own standby
  and backups (`SQL_HOST=`).
- One ejabberd on a good host is simpler, and a cluster is no backup.
- Sizes (100k connected): three nodes of 8 vCPU and 16 GB (any two carry
  the load), `SQL_POOL=32`, PostgreSQL with `max_connections` above the
  pools' sum; `NOFILE` (compose.env, 524288) descriptors per node (rootless
  podman: the user's own hard limit at most); the image's ejabberdctl.cfg
  raises Erlang's ports and processes.
- Tested on one machine: `make test-cluster` (three nodes of one compose
  project), `make test-cluster-hosts` (three hosts made by `make env
  MODE=cluster`, each its own project and network, joined by a network
  standing for the private link, the operator's PostgreSQL prepared by
  `make pg-schema`, `make status`, `make dns`, `make leave` and back, a host
  lost and made anew), `tests/cluster-loss.sh` (above) and
  `tests/cluster-roll.sh` (one node at a time from our 26.09 image to 26.12
  while people write: 4,967 messages, none lost).
  The example above was also walked once by hand: the first host with its
  bundled PostgreSQL, MUX and the Telegram gateway, the state copied to two
  more, each host's published TCP ports (4370, 5347-5352 and 5432 on `NODE`
  among them) forwarded as its compose files name them.
  Not tested: two real machines, so the engine's own publishing of those
  ports, and UDP; `make pg-schema`'s psql over `--network host` (the test
  runs it on the private network); firewalling the private ports;
  `SQL_SSL=1`; TLS for the distribution; an upload directory on NFS or
  CephFS.

### Images

| image | from | default |
|---|---|---|
| the server | `make image` here | `dev.another.im/another-im/anotherim-server:<the release's tag>` |
| the server with `SERVER=prosody` | `make image SERVER=prosody` here | `dev.another.im/another-im/anotherim-server-prosody:<the release's tag>` |
| the server with `SERVER=openfire` (experimental) | `make image SERVER=openfire` here | `dev.another.im/another-im/anotherim-server-openfire:<the release's tag>` |
| its TURN server, eturnal | `ghcr.io/processone/eturnal`, 1.12.3 by digest | the Makefile's `TURN_IMAGE` |
| apushd | its own repository (`make image` there) | `dev.another.im/another-im/apushd:0.5`, the 0.5 line: 0.5.3 now (0.6.0-rc1 is a pre-release) |
| tackygram, with `TACKYGRAM=1` | its own repository (`make image` there) | `dev.another.im/another-im/tackygram:0.6`, the 0.6 line: 0.6.6 now (`sha256:bcfd1cb7...`) |
| deltagram, with `DELTAGRAM=1` | its own repository (`make image` there) | none yet: it has no released image, and until it has `make env` answers `DELTAGRAM=1` with "not available yet" unless `DELTAGRAM_IMAGE=` names an image of your own |
| MUX, with `MUX=1` | its own repository (`make image` there) | `dev.another.im/another-im/mux:0.3`, the 0.3 line: 0.3.3 now, a security release (`sha256:9bfc85f6...`); with `ROOMS=mux` `mux:0.4.0-rc1` (`sha256:200033a5...`), a pre-release, which alone lets an ordinary client make a room ("Rooms") |
| matrigram, with `MATRIGRAM=1` | its own repository | none yet: as deltagram, with `MATRIGRAM_IMAGE=` |

They are on the registry at dev.another.im: `make publish` pushes each from
its own repository, after you log in to dev.another.im. A server pulls what it does not have.

**Back up before you update.** A newer server may change what is in the
database at its first start (ejabberd 26.12 stores a room's changed
affiliations in a form 26.09 does not read), so an older image named
again does not simply bring the old state back. With the bundled
PostgreSQL:

```sh
docker compose --env-file state/<domain>/compose.env exec -T postgres \
    pg_dump -Fc -U ejabberd -d ejabberd > ejabberd-before-update.dump
```

(the user and database are the server's name unless `SQL_USER` and
`SQL_DATABASE` say otherwise; your own PostgreSQL by your own means), and
keep `state/<domain>/` with it. The way back is that backup.

**Updating.** `make up` starts the images that are on the machine and
fetches only one that is missing, so after a release it starts the old
image again. `make update DOMAIN=<domain>` fetches every image the
deployment names anew (`compose pull`) and then does `make up`; that
brings the patches of a release line (apushd's `:0.5`, the Telegram
gateway's `:0.6`, MUX's `:0.3`: tags that follow their line). A newer
line is a newer name, and a tree that has it says so ("Releases and
tags"). The server's own image is named by a release's tag, which never
moves: a newer server is `make env ... IMAGE=...:<the newer tag>`, then
`make up` ("Releases and tags" below).

```sh
make update DOMAIN=chat.example.org
```

A deployment names its images in `state/<domain>/compose.env` (`IMAGE=`
and the parts'), the defaults of the table above unless you gave another
at `make env`; `make show DOMAIN=<domain>` lists them.

**Releases and tags.** A release is a tag `YYYYMMDD.N` (`20261225.0` is the
first of its day), with nothing behind it, and its image has that tag and
no other. `make env` writes that name into a new deployment (`IMAGE=` in
`compose.env`: the tag of the tree it is run from), and a deployment keeps
the image it names until you give another: a newer release is a newer
name, `make env ... IMAGE=...:<the newer tag>`, then `make up`. So that
nobody stays on an older one without knowing, `make env` (without
`IMAGE=`) and `make show`, run from a newer tree, say in a line which
image the tree is of, which the deployment runs, and the two commands
that update it. The same holds for apushd's image and the parts' (MUX,
the Telegram gateway): a deployment keeps the one it names, and is told
when this tree would take another, since a newer one may be a security
release, as MUX 0.3.3 was. A tree that is not at a release tag names what `make
image` builds there.

**`:latest` is not this line's.** This release does not move it: it is
still the image of the 0.1 line, and a deployment of this line never names
it for the server.

**The 0.1 line is another line.** 0.1.0 and 0.1.1 keep the accounts in
mnesia and the archive in SQLite; everything since keeps them in
PostgreSQL, and neither image starts on the other's deployment.

- A deployment made with 0.1.x that does nothing stays as it is and goes
  on working. Let its `IMAGE=` say `...:0.1`, the tag a fix of that line
  moves (`:0.1.0` and `:0.1.1` never move), rather than `:latest`, which
  may move in a later release; `make show DOMAIN=<domain>` tells you which
  line a deployment is of. Use that line's tree (the tag `v0.1.1`) for its
  `make env` and `make update`.
- It can be moved to this line, by hand: "Moving a 0.1.x deployment"
  below. No image and no `make update` does it for you.
- This tree's `make env` refuses a 0.1.x state directory and writes
  nothing, so that nobody puts the PostgreSQL settings over one by
  accident; the move's own step says `MOVED_FROM_01=1`.
- A new installation takes this line.

### Moving a 0.1.x deployment

**What does not come along:** FAST tokens and the remembered clients (so
everybody signs in once more, with the password they had), OAuth tokens,
and invitations not yet used. **Not tried:** a 0.1 deployment with MUX or
a gateway beside it; `CERTS=acme` (the certificate lies in the `database`
volume: expect a new one to be asked for); the graphical apps; push and
calls after the move; a deployment larger than the test's (17 accounts,
300,000 archived messages). A client that knows no more than SCRAM-SHA-1
(Dino 0.5) needs the account's password set once more ("What the server
does", login).

What comes, each read back by a client in `make test-move-01` (every check,
from the 0.1.1 image to this line): the accounts with their passwords, a
non-Latin name among them; rosters; the archive, every row; messages
waiting for somebody offline; vCards with their photos; PEP (bookmarks,
OMEMO device lists and bundles, avatars); block lists; rooms with their
history and their owners, admins and members; uploads; push
registrations. A real client kept its room list and its OMEMO sessions,
with no question about trust.

The steps, on the deployment's host, in the directory it is run from.
**The server is away from the 0.1 server's stop (step 3) to the `make up`
that ends step 6.** Clients find no server meanwhile, and never one that
refuses them: the new server is first reachable when it has the accounts
(the test has a client trying to log in the whole time: no server, then
in). The import of the test's 300,000 messages took under half a minute
on a loaded machine.

1. **A full copy first**, which is the way back: the volumes `database`
   and `uploads` and `state/<domain>/`, with the server stopped, then the
   server started again for step 2. Everything the move writes goes into
   one directory that no other user can enter, `move-files`, since it
   holds every account's password verifier and every message:

   ```sh
   mkdir -m 0700 move-files
   E=docker                           # or podman: the engine this deployment runs on (the one make uses)
   make down DOMAIN=<domain>
   copy() { $E run --rm -v "$1:/v:$2" -v "$PWD/move-files:/b:z" docker.io/library/python:3-slim tar -C /v "$3" "/b/$4.tar" .; }
   copy <project>_database ro -cf database        # <project>: COMPOSE_PROJECT_NAME in compose.env
   copy <project>_uploads ro -cf uploads
   copy "$PWD/state/<domain>" ro,z -cf state      # (cp would lose the group that apushd reads its files by)
   tar -tf move-files/database.tar | grep -q ejabberd.sqlite || echo "database.tar is NOT the deployment's volume: stop here"
   make up DOMAIN=<domain>
   ```

   The line before the last matters: with the wrong engine or project
   name the copy is made of a new, empty volume, without an error, and
   you would learn it only when the way back is needed.

   (A volume is put back by the reverse: its contents removed, then
   `copy <project>_database rw -xpf database`.)
2. **ejabberd's export, with the 0.1 server running.** `ejabberdctl
   export2sql` cannot be used on 0.1.x (a fault of ejabberd's own); the
   same export is called inside the node:

   ```sh
   C="$E compose --env-file state/<domain>/compose.env"
   $C exec -T ejabberd sh -c 'echo "ejd2sql:export(<<\"<domain>\">>, \"/opt/ejabberd/database/export.sql\")." |
       $(ls /opt/ejabberd-*/erts-*/bin/erl_call) -n ejabberd@localhost -c "$(cat /opt/ejabberd/.erlang.cookie)" -e' < /dev/null   # answers {ok, ok}
   $C exec -T ejabberd cat /opt/ejabberd/database/export.sql < /dev/null > move-files/export.sql
   echo; echo "accounts on the server: $($C exec -T ejabberd ejabberdctl registered_users <domain> < /dev/null | wc -l)"
   echo "accounts in export.sql: $(grep -i '^insert into users(' move-files/export.sql | awk -F"'" '{ print $2 }' | sort -u | wc -l)"
   $C logs ejabberd 2>&1 | grep "Failed export"      # says nothing when all is well
   ```

   The two numbers have to be the same, and the last line has to say
   nothing: the export answers `{ok, ok}` also when it had to leave a
   table out. If not, do not go on; the 0.1 server still runs.
3. **Stop it, and take this tree**, right after step 2: what changes on
   the server between the export and the stop (a registration, a contact
   added) does not come along. The containers go, the volumes stay; then
   this release in the same directory (`state/` and `move-files/` are not
   the repository's and stay):

   ```sh
   $C down
   git checkout <this release's tag>
   ```
4. **The archive**, which the export does not read: it is in SQLite, in
   the `database` volume. The script opens the file read-only.

   ```sh
   $E run --rm --network none -v <project>_database:/db:ro \
       -v "$PWD/ejabberd/move-01/archive.py:/archive.py:ro,z" docker.io/library/python:3-slim \
       python3 /archive.py /db/ejabberd.sqlite > move-files/archive.sql      # <project>: COMPOSE_PROJECT_NAME in compose.env
   ```
5. **This line's deployment on the same state directory, and its
   tables**, with no server anybody can reach. ejabberd makes its own
   tables at its first start, and an import before that finds none; `make
   pg-schema SERVER_TABLES=1` does that start in a one-off container that
   publishes no port, ends it, and leaves PostgreSQL running. This `make
   env` takes this line's images for the server and for apushd, whatever
   the 0.1 deployment named:

   ```sh
   make env DOMAIN=<domain> IP=<address> MOVED_FROM_01=1
   make pg-schema DOMAIN=<domain> SERVER_TABLES=1      # says: made; the server is not running
   ```
6. **The import**, then the sequences, once (without them every publish
   that makes a new PEP node fails); then the server, for the first time.
   One chain: it looks first whether both files are there whole, before
   anything is written; a file that then does not go in whole stops it,
   nothing of that file stays in the database, and the server is not
   started on half the accounts. (An account that is missing would be a
   free name for whoever registers first.)

   ```sh
   P='psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
   { grep -qi '^insert into users' move-files/export.sql && tail -n 1 move-files/archive.sql | grep -qx 'COMMIT;' ||
       { echo "export.sql has no accounts, or archive.sql is cut: nothing was imported; make them again (steps 2 and 4)"; false; }; } &&
   $C exec -T postgres sh -c "$P -1 -f -" < move-files/export.sql &&
   $C exec -T postgres sh -c "$P -f -" < move-files/archive.sql &&
   $C exec -T postgres sh -c "$P -1 -f -" < ejabberd/move-01/sequences.sql &&
   make up DOMAIN=<domain>
   ```

   If it says that a file is empty or cut, nothing has been written. (The
   export needs the 0.1 server: the way back below, then step 2 again.)
   If it stops later: read the error, and start again from an empty
   database, not from the middle: `$C down`, `$E volume rm
   <project>_postgres`, then step 5 and this one. The archive's file refuses an archive that
   already has messages, so it is never imported twice.
7. **Take the files away**, once you are sure that you do not go back:
   `move-files` is the way back, and it holds every account's password
   verifier and every message. The export lies in the old volume too:

   ```sh
   $E run --rm -v <project>_database:/v docker.io/library/python:3-slim rm -f /v/export.sql
   rm -rf move-files
   ```

**The way back**, after which the 0.1 deployment has what it had. The new
state directory is moved aside first: copying into it would leave the new
line's files among the old. (`$C` and `copy` are those of the steps.)

```sh
$C down
git checkout v0.1.1
mv state/<domain> move-files/state.new
mkdir -m 0700 state/<domain>
copy "$PWD/state/<domain>" rw,z -xpf state
make up DOMAIN=<domain>
```

The new server does not change the old `database` volume's mnesia files
or its SQLite archive (the test starts the old deployment again on them
after every run); the copy of step 1 is for everything else that can go
wrong. Once you are sure, the SQLite file and the mnesia files in that
volume are no longer used.

After the way back, the new line's PostgreSQL volume (`<project>_postgres`)
is left behind, unused. Remove it before a second try of the move
(`$E volume rm <project>_postgres`), and `move-files/state.new` with
it: the import must go into an empty database.

An image built on the machine (`make image`) is not on a registry and
cannot be fetched: build it anew, then `make up`.
The names at `make env` are `IMAGE=`, `APUSHD_IMAGE=`, `TACKYGRAM_IMAGE=`,
`DELTAGRAM_IMAGE=`, `MATRIGRAM_IMAGE=` and `MUX_IMAGE=`.

### Certificate

Two ways, chosen at `make env`:

- **`CERTS=files`, the default.** Put PEM files in `state/<domain>/certs/`:
  your own certificate (a wildcard one is fine) with its chain and key, in
  one file or several (certbot's `fullchain.pem` and `privkey.pem` as they
  are), readable by everyone (0644), since ejabberd runs as uid 9000;
  `state/<domain>/` itself is 0700, so no other user of the host reads them. With
  `TACKYGRAM=1` one of them must name `<domain>` itself, not only
  `*.<domain>`: the gateway's links are on `https://<domain>:5444`. With
  `PUBLIC_PUSH=1` one must name `push.<domain>` (a `*.<domain>` one does),
  with `MUX=1` `mux.<domain>` the same way. For a trial, `make
  certs-selfsigned DOMAIN=...` makes one. **A renewed certificate** put
  there is not taken by itself: `podman exec <the ejabberd container>
  ejabberdctl reload_config` (or `docker exec`) serves it, with no restart
  and the open sessions kept; in a cluster the files and the command on
  every host.
- **`CERTS=acme`.** ejabberd gets a Let's Encrypt certificate itself, for
  the domain and `conference.<domain>` (and `push.<domain>` with
  `PUBLIC_PUSH=1`, `mux.<domain>` with `MUX=1`), over HTTP-01 on port 80, which then has to reach this
  host for each name (`make dns`'s records). `make up` asks for it once
  ejabberd has started, when ejabberd holds none for one of the names (a
  new database volume, or `PUBLIC_PUSH=1` or `MUX=1` newly given), and stops with
  ejabberd's error if it fails; run it again once DNS and port 80 are
  right. The certificate and the ACME account key are kept in the
  `database` volume, beside mnesia's files, and ejabberd renews the
  certificate in place a week before it expires, with no restart and no
  other container. It asks for those names only, not for every name
  it routes (`acme: auto` would add `pubsub.`, `upload.` and the
  components, which have no address here). `ACME_URL` at `make env` names
  another ACME directory; Let's Encrypt's is the default.

### Configuration

(With `SERVER=prosody`: "How the Prosody one is made" above; the settings
below that it has are the same.) `ejabberd/ejabberd.yml` is the same everywhere. A deployment is ejabberd's
`EJABBERD_MACRO_<NAME>` variables in two files the container gets:

- `settings.env`, rewritten by every `make env`, each setting as given,
  else as before, else its default:

  | variable | | default |
  |---|---|---|
  | `SERVER` | `ejabberd`, `prosody` or `openfire`, fixed once started ("Three servers"; in `compose.env`) | `ejabberd` |
  | `ROOMS`, `ROOMS_BY_JOIN`, `ROOMS_DOMAINS` | the server's own rooms or MUX in their place, whether a client makes a room there by joining, and with more domains which have rooms ("Rooms"; in `compose.env`) | `muc` |
  | `MORE_DOMAINS` | more domains on the one server ("More domains"; in `compose.env`) | none |
  | `CONVERTED` | `1`, once, beside a new value of a fixed choice: you moved the data yourself ("What you choose"); not kept | |
  | `PROTOCOLS` | `xmpp`, `imap` ("What you choose"); not kept by itself: it is what the parts that are on say | `xmpp` |
  | `FEDERATION` | `on`, `off` or domains ("Federation" below; in `compose.env` when not `on`) | `on` |
  | `USER_INVITES` | with `SERVER=prosody` alone: 1 lets every account invite new accounts | 0 |
  | `DOMAIN` | the XMPP domain | required |
  | `IP` | the server's public IPv4 address: the TURN relay's, and the streamhost the bytestreams proxy names | required |
  | `POW_DIFFICULTY` | hashcash hex digits; 6 is a few seconds for a client | 6 |
  | `REGISTRATION_TIMEOUT` | seconds between registrations per IP, or `infinity` | 600 |
  | `UPLOAD_URL` | where a slot's PUT and GET URLs point: the TLS proxy to the upload listener ("Uploads") | `https://upload.<domain>/files/` |
  | `ACME_URL` | the ACME directory, with `CERTS=acme` | Let's Encrypt's |
  | `AUTH_METHOD` | not a setting: `[sql, anonymous]` with `MUX=1` (Guests, below), else `sql` | |
  | `SQL_HOST`, `SQL_PORT`, `SQL_DATABASE`, `SQL_USER`, `SQL_POOL`, `SQL_SSL` | the PostgreSQL ("PostgreSQL" above); `SQL_HOST` not given or `postgres`: the bundled one | `postgres`, 5432, `ejabberd`, `ejabberd`, 10, 0 |
  | `GUEST_SERVICES` | not a setting: where a guest may write, `[conference.<domain>]`, and `mux.<domain>` with `MUX=1` | |
  | `ANONYMOUS_POW` | the guests' proof of work in hex digits, `auto` (`POW_DIFFICULTY`'s) or 0 for none | auto |
  | `MATRIX_GW` | the Matrix gateway `mod_matrix_gw`, switched off ("Matrix" below): `1` is refused, and a deployment that had it on loses it at the next `make env`; `mod_megolm` is on either way | off |

- `secrets.env` (0600): the PostgreSQL's password (`SQL_PASSWORD`), the
  STUN secret and each component listener's `hosts` map (below), each made
  once; `postgres.env` (0600), the bundled PostgreSQL's user, database and
  password.
- `compose.env`, compose's own variables: the project's name, the compose
  files, the domain, the images and `UPLOAD_PORT` (the upload listener on
  the host's loopback, 5445 unless given).
- `unstarted`, an empty file from the first `make env` until the first
  `make up`: while it is there every choice may still be changed.

Beside them are `apushd/` (Push, below) and, with `TACKYGRAM=1`,
`tackygram/` (Telegram, below), with `DELTAGRAM=1` `deltagram/` (Delta
Chat, below), with `MUX=1`
`mux/` (Group rooms, below). All of it is written by `env.sh`, which
`make env` runs and whose header lists every file and setting. It checks
what it is given before it writes anything, so a refused `make env`
changes nothing, and running it again keeps the secrets, the keys and
every setting not given: `CERTS`, the parts (`TACKYGRAM=1`, `MUX=1`, ...)
and the rest. A part is turned off with `0` (`MUX=0`): the next `make up`
takes its containers away and says which, and what the part kept (its
volume: rooms, links, keys) stays for when it is turned on again. `make up`
takes away every container of the deployment's compose project that none
of its compose files names, so one you added to that project by hand goes
too: give such a container a project of its own, or a compose file the
deployment names.

In the configuration the domain is the macro `XMPP_DOMAIN` where a whole
value is the domain, and the keyword `@DOMAIN@` inside module options.
Each component has a listener of its own on 127.0.0.1, its `hosts` map a
macro in `secrets.env` naming it alone with a secret of its own, and only
its own secret in its env: apushd (`push.<domain>`) on
5347, MUX on 5348, the Telegram gateway on 5350, the Delta Chat gateway
on 5351, the Matrix gateway matrigram on 5352. A listener lets a component send
from any name in its map, so one component per listener is what keeps
apushd or a gateway from acting as another (the gateways
hold XEP-0356 privileges). A part that is off still has its entry, its
secret in no one's env; matrigram's is made when it is first turned on,
and until then its listener's map is empty and nothing can attach.

### DNS

`make dns` writes the records the domain needs:

- A, and AAAA with `IP6`, for the domain and `conference`;
- SRV for clients (`_xmpp-client._tcp` 5222, `_xmpps-client._tcp` 5223);
- SRV for servers (`_xmpp-server._tcp` 5269, also for `conference`);
- SRV for calls (`_stun` and `_turn`, udp and tcp, 3478);
- with `DELTAGRAM=1`, the domain's mail: MX, SPF, DKIM and DMARC, and a
  note of the PTR to set (see "Delta Chat");
- with `PUBLIC_PUSH=1`, A (and AAAA) and the servers' SRV for `push`;
- with `MUX=1` (given, or in `compose.env`), the same for `mux`;
- A (and AAAA) for `upload`, the TLS proxy's host for the uploads, unless
  `UPLOAD_URL` names another.

`proxy.<domain>`, the bytestreams
proxy, needs no record: a client asks it over XMPP, and its answer gives
the server's `IP` and port 7777, which the client connects to by address.
`make dns` lists it as a comment, A/AAAA records to add only if you like
the name to resolve.

### Federation

`FEDERATION` says which other XMPP servers the deployment talks to.

| | |
|---|---|
| `FEDERATION=on` | every server. The default, and what a deployment made before this setting is |
| `FEDERATION=off` | none: the accounts reach each other, the rooms and the parts here, nobody elsewhere, and nobody from elsewhere reaches them |
| `FEDERATION="friend.example.org other.example.net"` | those domains alone (spaces or commas) |

A list covers both directions, to and from; each domain with its
subdomains (`conference.friend.example.org`); and the deployment's own
names (`conference.`, `push.`, `mux.`, ...) are never asked about: they are
not other servers. With ejabberd the list is the access rule `s2s_access`
(two macros in `settings.env`, written only when `FEDERATION` is not `on`).

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| `on` | yes | yes | yes |
| `off` | yes | yes: no listener on 5269, `mod_s2s` not loaded | no, refused by `make env`: not built |
| a list | yes | no, refused by `make env`: the community module for it (`mod_s2s_whitelist`) compares whole names, so no subdomains, and acts only on the hosts it is loaded on | no, refused: not built |

`make test-federation` and `make test-federation SERVER=prosody` are the
proof: the deployment beside two other servers, each setting, each
direction (tests/federation.sh).

An image from before this setting does not know it and would federate with
every server whatever `make env` wrote. `make up` therefore asks the image
first, when `FEDERATION` is not `on`, and does not start one that does not
know the setting: it says so, and that the ways out are a newer image
(`make image`) or `FEDERATION=on`.

What goes with it:

- `PUBLIC_PUSH=1` is other servers' accounts reaching `push.<domain>` over
  federation, from any server: beside `off` or a list `make env` refuses it.
- Port 5269 stays published by compose either way; with `off` ejabberd
  answers there and refuses, Prosody does not listen.

### More domains

`MORE_DOMAINS="b.example.org c.example.net"` puts more domains on the one
server, beside `DOMAIN`, which stays the first: the name of
`state/<domain>/`, of the compose project and of every component.

- Each domain has its accounts, its registration and its rooms
  (`conference.<each>`); accounts of the domains write to each other as
  accounts of one server do.
- Uploads: one HTTP name for all. The first domain's address and files are
  as with one domain (`UPLOAD_URL`, by default
  `https://upload.<first>/files/`); each further domain has a service of its
  own, `upload.<that domain>` (a name inside the server; no DNS record), on
  the same address with the domain after it
  (`https://upload.<first>/files/<that domain>/`) and its files in a
  directory of that name. Your TLS proxy passes them if its rule goes by
  the name or by the path's beginning. An account's files go with the
  account, on every domain.
- One for all, and the first domain's: the database, push (`push.<first>`,
  which every domain's service
  discovery lists, since the apps look their push service up there), the
  administrator (`admin@<first>` alone; `admin@` of another domain is an
  ordinary account, and no client can register it), the guests (anonymous
  logins on the first domain only), `FEDERATION`.
- The parts serve the first domain, and `make env` says so for each that is
  on: the Telegram gateway and the Delta Chat gateway are its users' alone;
  to MUX the accounts of the other domains are users of another server.
- `make dns` writes a zone for each domain (`state/<first>/dns.<other>.zone`:
  the host, its rooms, the SRV records), `make check` goes over all of them,
  and the certificate must name every domain and its `conference.`.
  With `CERTS=acme` one name that cannot be proven fails the whole order.
- `MORE_DOMAINS=` (empty) goes back to one domain; the accounts of the
  others stay in the database, unreachable.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| `MORE_DOMAINS` | two domains on one server, live [`test-domains`: 54 of 54] | no, refused: not built into its configuration here | no, refused: Openfire serves one domain by design |

**With `ROOMS=mux`** there is one MUX for each domain, not one with several
names: `conference.<each domain>`, each with a secret, a store (the volume
`mux-<domain>`, to back up beside `mux`) and a container of its own.
`ROOMS_DOMAINS="a.example.org b.example.org"` narrows it to the domains
named; the first domain always has one, and a domain left out has no rooms'
service at all: `make env` says so, and its accounts make their rooms at
the first domain's MUX, where they count as its own. Voice and guests are
the first domain's MUX's alone: the others run without voice (each would
start a media server on the same ports). In a cluster one instance of each
is active at a time, as with one. (Live with two domains, both MUXes
connected; not in a cluster.)

**The account quota's exceptions.** A file
`state/<domain>/quota-exempt.yml`, an ejabberd configuration file with the
ACL `quota_exempt` alone, names accounts the quota is not for; when it is
there `make env` mounts it and the server includes it. Without the file the
quota is for every account, as before. (The server starts with it; that
the named account is let past the quota is not tried.)

```yaml
acl:
  quota_exempt:
    user:
      - "archive@chat.example.org"
```

### Rooms

`ROOMS` says what serves the rooms, `conference.<domain>`.

| | |
|---|---|
| `ROOMS=muc` | the server's own rooms (XEP-0045), as always. `MUX=1` beside it is a second service, `mux.<domain>` |
| `ROOMS=mux` | the group rooms of MUX are `conference.<domain>`; the server's own rooms are not loaded, and there is no `mux.<domain>`. It turns `MUX=1` on, and `MUX=0` beside it is refused |

`ROOMS=mux` is meant for MUX 0.4.0 on. An ordinary client
(Conversations, Gajim, Dino, Monal) makes a room by entering an address
nobody uses, and MUX allows that only where it is told to, from MUX 0.4.0
on (an older MUX made rooms by its own request alone, and ignores the
setting). So with `ROOMS=mux` a new deployment's MUX is `mux:0.4.0-rc1`,
a pre-release, and `make env` says so in a line; `MUX=1` beside the
server's own rooms stays on `mux:0.3`. A deployment keeps the MUX image
it names: one that became `ROOMS=mux` on an older MUX is told the image
that makes rooms by joining possible. It is seen working with MUX
0.4.0-rc1, on Prosody: a room made by joining, and its message read by
another ordinary client. **Who is rung for a room:** a member who joined
with an ordinary client is pushed while their session lives or is held,
not after signing out; one who joined MUX's own way, as our apps do, is
pushed then too. `ROOMS_BY_JOIN` says whether MUX is told
(`MUX_POLICY_CREATE_BY_PRESENCE` in `state/<domain>/mux/env`):

- a deployment **made new** with `ROOMS=mux` has `ROOMS_BY_JOIN=1`;
- a deployment that **had rooms of the server's own** (`ROOMS_CONVERTED=1`
  was needed) has `ROOMS_BY_JOIN=0`. Until the old rooms are converted, an
  old room's address looks unused to MUX, and the first person whose app
  still has it bookmarked would own a new, empty room by the old name.
  When every room that matters is converted, `make env ... ROOMS_BY_JOIN=1`
  turns it on.

`MUX=1` beside the server's own rooms is not given it: rooms of
`mux.<domain>` are made by MUX's own request, as our apps do. What else differs from the
server's own rooms: in a channel other than a room's lobby an ordinary
client needs OMEMO turned on, unless the channel was made unencrypted; a
moderator sees the members' real addresses only with MUX's `view-jids`
right; ejabberd's CAPTCHA-protected rooms and `ejabberdctl`'s room commands
are the server's own rooms' and are not there; in a cluster every room is
on the one MUX.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| `ROOMS=mux` | live with MUX 0.4.0-rc1: MUX is `conference.<domain>`, the server's own rooms are not there [`test-rooms`: 30 of 30] | live with MUX 0.4.0-rc1 [10 of 10] | live with MUX 0.4.0-rc1 [10 of 10]; its own service is taken out before the start |

**The rooms that exist stay where they were made.** The server's rooms,
their members and their history are the server's; MUX keeps its own. So
`make env` refuses to change `ROOMS` on a deployment that has started, in
either direction ("What you choose": fixed once started). The conversion
is written and not released yet; it is not in this tree. Once the rooms
are moved, give `ROOMS=mux CONVERTED=1` once. A deployment that has not
started chooses freely.

The image must know the setting (ejabberd's entry point leaves `mod_muc`
out; Prosody's configuration puts a component where its `muc` was): `make
up` asks the image first and does not start one that does not.

### Checking DNS, ports and the certificate

```sh
make check DOMAIN=chat.example.org            # IP and IP6 as the last make dns had them
make check DOMAIN=chat.example.org IP=203.0.113.7 IP6=2001:db8::7
```

It compares what the deployment needs with what is there and prints a line
for each thing: `ok`, `WRONG` (what is there; what is needed) or `--` (not
checkable from here, and why). It exits 1 when a line is `WRONG`.

- **Records**: every A, AAAA, SRV and MX record `make dns` writes for the
  deployment as it is (clients, clients' direct TLS, servers, each name
  other servers reach, calls); with the Delta Chat gateway SPF, the DKIM
  key, DMARC and the PTR of the address; that no `_xmpps-server` record
  sends servers to a direct TLS port, which is not there.
- **Ports**: every TCP port of the server and the parts that are on, at
  `IP`: does it take a connection. UDP ports (calls, TURN, voice) cannot be
  seen this way and are listed as not checkable. From the server's own
  host this does not show what a firewall in front does.
- **Certificate**: the names it must cover (the domain, `conference.`,
  `push.` with `PUBLIC_PUSH=1`, `mux.` with `MUX=1`), in the files of
  `state/<domain>/certs` and as the server presents it.

It asks DNS, and the deployment's own names and address; nothing else. DNS
is asked with `dig`, `drill` or `host`, whichever is there; without any of
them, with a small query inside the server's own image. Where the zone's
own name servers answer, they are asked, so that a fresh change is not
judged by a resolver's cache; the first line says who was asked. No outside
checking service is called; where one is worth a look, its address is
printed for you to open.

### Ports

Published on the host:

- 5222 and 5223 for clients (STARTTLS and direct TLS);
- 5269 for other servers;
- 5443 for the WebSocket, the `.well-known` documents and `/files`
  (the uploads, for a deployment without a TLS proxy);
- 5445 on the host's loopback alone (`UPLOAD_PORT`), the uploads over
  plain HTTP, for the TLS proxy that is `https://upload.<domain>` (see
  "Uploads");
- 3478 udp and tcp for STUN and TURN, with the relay range 49160-49199 udp;
- 7777 tcp for the SOCKS5 bytestreams proxy (file transfers between peers
  that cannot connect to each other); open it in the firewall to wherever
  the users' clients are, on the address `IP` names;
- 80 for the ACME challenges, with `CERTS=acme` (ejabberd's 8080 in the
  container: its uid may not bind 80 in a rootless one);
- 5444 with `TACKYGRAM=1`, the Telegram gateway's media links over HTTPS
  (`TACKYGRAM_HTTPS_PORT`, see "Telegram");
- 50300-50399 udp with `TACKYGRAM=1`, the gateway's calls
  (`TACKYGRAM_CALL_PORTS`, clear of every other UDP range here);
- 25 for mail, with `DELTAGRAM=1` (the gateway's 2525 in ejabberd's
  container, whose network it shares);
- with `MUX=1`, the group rooms' voice (the box in the component's image,
  which shares ejabberd's network): 50000-50200 udp and 7881 tcp for the
  media, 3479 udp and 5349 tcp for LiveKit's own TURN (plain, and over TLS
  with the certificate), and 7880 on the host's loopback alone (the
  component's `-voice-bind`), for the TLS proxy that is `wss://sfu.<domain>`
  (see "Group rooms (MUX)").

The component ports (5347-5352) and the admin API on 5280 stay inside the container.
A reverse proxy on 443 is the deployment's choice.

The published ports must reach the containers with each client's own
address: ejabberd's per-address limits (one registration an address per
`REGISTRATION_TIMEOUT`, the guests' rate) and
the Telegram gateway's (its rate limit and its places for streams) key on
it. A port forwarder that relays connections in user space shows every
client as one internal address, and those limits then act on all users
together: one registration holds back everyone's, one video seek slows
every user's files. Rootless Podman relays a compose network's
published ports so (rootlessport), and Docker's userland proxy does for
IPv6 clients of an IPv4-only network; rootful Podman and Docker forward
IPv4 in the kernel and keep the address. Check it once: ejabberd's log
line for a login names the client's address, not a private one.

**The limit on failed logins** (ejabberd, `mod_fail2ban`): twenty in a row
from one address, and that address is refused for ten minutes. It slows
simple guessing and no more: any login that succeeds from the address
clears its count, so somebody with an account there can go on guessing;
private addresses are never counted, so behind rootless Podman or a proxy
with a private address there is no limit at all. A long random password is
what protects the administrator ("The admin"). Two places where it can shut
out people who did nothing:

- Clients that reach the server through one public address, a proxy or a
  balancer in front of the ports or a NAT: anybody there, or for a proxy
  anybody at all, shuts all of them out with twenty wrong passwords. Give
  the proxy a private address towards the server. With `MODE=cluster` the
  limit is off for this reason.
- Many devices behind one address right after a move from 0.1.x, whose
  remembered logins are no longer good: ten minutes' wait, or `ejabberdctl
  unban_ip <address>`.

### Push

apushd runs in ejabberd's network namespace: it connects to the component
port on 127.0.0.1, and nothing outside can reach it. Its settings are
`state/<domain>/apushd/settings.json`, which `make env` writes with one push
service per key it finds in that directory:

| push service | for | what it needs |
|---|---|---|
| Web Push | the web app, the installed PWA, Android over UnifiedPush | nothing: `make env` makes the VAPID key (`vapid.pem`) once |
| APNs | iOS, alerts and PushKit calls | `apns.p8`, with `APNS_KEY_ID`, `APNS_TEAM_ID` and `IOS_BUNDLE` at `make env` |
| FCM | Android over Firebase | `fcm.json`, the Firebase service account's key: `FCM_KEY=` at `make env` |

`make env ... FCM_KEY=/path/to/key.json` copies the key Firebase's console
gives (Project settings, Service accounts, Generate new private key) to
`apushd/fcm.json`, after checking that it is a service account's key (its
`type` is `service_account`, with `project_id`, `client_email` and
`private_key`); nothing of it is printed. It is given once: a later
`make env` without `FCM_KEY` keeps the copy, and one with it replaces the
copy. The module is `anotherimAndroid`. Removing `fcm.json` and running
`make env` again turns FCM off.

The clients find the Web Push key and the FCM module's name through
apushd's disco (`https://ns.another.im/push/webpush/0` and `https://ns.another.im/push/fcm/0`), so
nothing in the apps depends on them; an Android app on a server with no FCM
module stays connected instead. apushd runs as 65534:65534 (nobody), so
`make env` leaves every file of this directory to its owner and that group
as the containers see it, mode 0640 (with rootless podman the group is one
of the user's subordinate ids, set by `podman unshare`); no other user of
the host reads the component secret, the keys or the FCM account.

### Push for other servers

`make env ... PUBLIC_PUSH=1` makes `push.<domain>` the App Server of
accounts on other servers too (ejabberd's `mod_push`, Prosody's
`mod_cloud_notify`, any XEP-0357 server), the way Conversations has
`p2.siacs.eu`; `PUBLIC_PUSH=0` turns it off. Both are kept. An account
there runs apushd's ad-hoc command `https://ns.another.im/push/register/0` at
`push.<domain>` and gets a secret for its token, tag and server, and
enables push at its own server with it (XEP-0357's `secret`). apushd keeps
nothing: the secret is an HMAC with `apushd/register-1.key`, which `make
env` makes once. What such an account's device gets is contentless (a
message or a wake, and the account's tag): its server's publish says
nothing more, and apushd uses nothing more. A publish from another server
with no secret, or a wrong one, is refused `forbidden` (ejabberd then
drops the registration, Prosody 13.0's own mod_cloud_notify does not), past 600 a minute per server `wait`.

- The other servers reach `push.<domain>` over federation, on 5269:
  `make dns` lists its A and SRV records, the certificate must name it
  (Certificate, above), and ejabberd needs nothing else.
- `PUBLIC_PUSH_DENY="spam.example other.example"` refuses those servers
  (and their subdomains), the command and the pushes; kept like
  `PUBLIC_PUSH`.
- A new key: put a random `register-2.key` beside the first (`head -c 32
  /dev/urandom | base64`) and `make env`; the highest number signs, the
  others are still accepted. Remove the old one and `make env` 30 days
  later, when the apps have asked again.

This server's own accounts are not on that path: their pushes come from
the domain, through `mod_apush`, with no secret.

A Prosody server can do for its accounts what `mod_apush` does here (one
made with `SERVER=prosody` does, through its own apushd):
`prosody/mod_apush/` is a module for Prosody 13 beside its
`mod_cloud_notify` (its README says how to install it). Its accounts'
apps then send it the device's key and the mute lists, it pushes messages,
calls and reads only, sealed to the device and named, and apushd's public
path passes the sealed summary on (apushd 0.5 on). `make
test-prosody-apush` runs it on this rig.

### Telegram

`make env ... TACKYGRAM=1 TG_API_ID=... TG_API_HASH=...` adds the gateway
(`compose.tackygram.yaml`); the API id and hash are an application's, from
https://my.telegram.org. The gateway runs in ejabberd's network namespace
as the component `telegram.<domain>`, and users of the domain link their
Telegram account through its ad-hoc commands (by QR code or phone number).
ejabberd gives that name, and no other, the XEP-0356 privileges it needs:
the linked contacts go into the user's roster with their presence, what
the user writes from Telegram's own apps comes back as carbons, the user's
XEP-0191 blocklist on the server and their Telegram blocklist are kept the
same both ways (an iq privilege on `urn:xmpp:blocking`), and through pubsub
iqs on the user's behalf (an iq privilege on
`http://jabber.org/protocol/pubsub`) the user's Telegram groups appear as
bookmarks (XEP-0402) in their PEP. The same
name, and no other component, may ask `upload.<domain>` for a slot: the
stickers users get from Telegram go there (see "Uploads"). ejabberd's
mod_privilege drops every iq a component sends to a bare JID that is not
the domain itself, such as `upload.<domain>` and `pubsub.<domain>`
(processone/ejabberd#4472); since 26.12 (our processone/ejabberd#4651,
a patch here before) those that wrap no privileged iq go as they are. It may also
create and publish on `pubsub.<domain>`, where a gateway before 0.5 put
the Telegram sticker sets its users imported (see "Sticker packs"). Users of
other servers cannot use it, so the name needs no DNS record.

Media links (tackygram 0.5). The gateway serves Telegram files itself
and takes uploads for Telegram chats (XEP-0363 on its users' and rooms'
JIDs) instead of copying every file into `upload.<domain>`: its links
are `https://<domain>:5444/tg/...`, a signed token in each, and nothing
of a Telegram file is stored on the server. In compose the gateway
serves them over HTTPS itself, on its own port (`TACKYGRAM_HTTPS_PORT`,
5444 by default, published on ejabberd, whose network namespace it
shares), with the server's certificate: the small service
`tackygram-tls` (`tls-sync.sh`, as root with only the capabilities to
read ejabberd's files and to give the copy away, no network, a read-only
root, in a container of the server's image) copies the certificate for
`<domain>`, its chain and its key from where ejabberd keeps them (the
database volume's `acme/live/` with `CERTS=acme`, mounted into it only
then; `state/<domain>/certs/` otherwise, in one file or several) into
the volume `tackygram-tls`, owned by the gateway's uid 65534 and readable
by it alone, at start, every hour and so after each renewal, and the
gateway mounts that volume read-only and picks a new certificate up by
itself. Of several certificates it takes the one valid now for
`<domain>`, with its key there, that expires last, and it takes no file
while ejabberd is still writing it. `make env` writes the gateway's
`TACKYGRAM_HTTPS_LISTEN`, `TACKYGRAM_TLS_CERT`, `TACKYGRAM_TLS_KEY` and
`TACKYGRAM_PROXY_URL=https://<domain>:5444/tg/`, and turns its plain
loopback listener off (`TACKYGRAM_HTTP_LISTEN=off`): ejabberd and apushd
share its network namespace, and that listener
takes a client's address from `X-Real-IP` sent from the loopback. If
`tackygram-tls` logs "no certificate for <domain> with its key yet",
the gateway has no HTTPS and copies files.
A gateway whose `/tg/` does not answer its health check falls back to
copying files into `upload.<domain>`, as before 0.5.

A server that runs ProcessOne's ejabberd package behind nginx instead
(the gateway started by hand beside it) gives the gateway's plain
loopback listener (`-http-listen`, `127.0.0.1:5380`) one `location` in
the server block that already fronts the domain:

```nginx
location /tg/ {
    proxy_pass http://127.0.0.1:5380;
    proxy_http_version 1.1;
    proxy_set_header Connection "";
    proxy_set_header X-Real-IP $remote_addr;
    proxy_buffering off;
    proxy_request_buffering off;
    proxy_read_timeout 1h;
    proxy_send_timeout 1h;
    client_max_body_size 4g;
    access_log off;
}
```

with the gateway's `-proxy-url https://<that host>/tg/`. The streaming
lines keep a file out of nginx's temporary files and in one piece:
nginx speaks HTTP/1.0 to a backend unless told otherwise, and then holds
a client's chunked upload in its temporary files before passing it on,
whatever `proxy_request_buffering` says; and its 60 s default timeouts
cut an upload the gateway holds while Telegram asks it to wait, or a
download queued for a free place. The two lines after them matter more. The gateway's per-address limits key
on `X-Real-IP`, the one header it trusts, and only from the loopback:
without `proxy_set_header` nginx passes on whatever `X-Real-IP` a client
sends, or none, so every user shares one rate bucket (one video seek
429s everyone) and any client can pick its own. And the links' paths are
their only credential, each token valid for a year, so no log may hold
them: without `access_log off` (or a `log_format` without `$request_uri`
for this location) nginx writes every link to its access log. The
gateway never logs a path, and ejabberd logs request paths only at
`loglevel: debug`, which a production server should not run at.

Voice calls go through the gateway too: a Telegram contact rings the
user's devices over Jingle, and the user calls Telegram users from their
contact. The gateway's engine is one end of the media towards the devices
(ICE over UDP, DTLS-SRTP), so the host opens what it listens on:

| what | default | set at `make env` with |
|---|---|---|
| UDP ports, published one to one on ejabberd's service (the gateway shares its network namespace) | `50300-50399` | `TACKYGRAM_CALL_PORTS=min-max` |
| the public address put in the gateway's candidates | `IP`, as for TURN | `TACKYGRAM_CALL_IP=` (comma-separated), at every `make env` |
| the STUN server it asks for its reflexive address | `stun:<domain>:3478`, ejabberd's own listener | `TACKYGRAM_CALL_STUN=` (a URL, or empty for none) |
| Telegram's test servers instead of production, for test accounts only (an interop stand; tackygram's `-test-dc`, read from the env by tackygram after 0.5.0-rc7) | off | `TACKYGRAM_TEST_DC=1` (`TACKYGRAM_TEST_DC=` turns it off) |

`make env` refuses a range that overlaps another UDP port the server
publishes: 3478, the TURN relay's 49160-49199 and, with `MUX=1`, the
group rooms' voice on 50000-50200 and 3479.

Open that UDP range in the firewall to wherever the users' clients are,
beside 3478 and the TURN relay's 49160-49199, which serve the clients
that cannot reach it directly. A call takes a port or two, so the range
bounds the calls at once. The Telegram side of a call goes out to
Telegram over UDP and needs nothing opened. The range and the STUN server
are kept from one `make env` to the next; `compose.env` gets the range for
the ports.

`state/<domain>/tackygram/` holds `env` (the gateway's domain, its
component secret, the API credentials and the calls' settings, 0600;
`make env` rewrites its own lines and keeps any other `KEY=value` line
added by hand, such as one of tackygram's settings) and `key`, the master key
the users' Telegram sessions are sealed under, made by the first `make env`
with `TACKYGRAM=1` and handed to the container's user (0400). The sessions
are in the compose volume `tackygram`, which opens nothing without the key:
back the key up apart from the volume (with Podman it reads as `podman
unshare cat state/<domain>/tackygram/key`). Without it, every user links
again.

The image is tackygram's two executables on Debian's slim base:
`tackygram`, the component with its own Tcl and libtacky inside, and
`paperplaned`, the Telegram engine, which tackygram runs beside it; no Tcl
is installed. Once ejabberd is up the gateway logs `connected as
telegram.<domain>`, and ejabberd logs the permissions it grants it.

To try it with no Telegram account or API credentials, run the gateway on
its engine's fake Telegram, with a compose file of your own beside the
others:

```yaml
# fake.yaml
services:
  tackygram:
    command: [-data, /var/lib/tackygram, -engine-args, -fake]
```

```sh
COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' state/<domain>/compose.env):fake.yaml \
    docker compose --env-file state/<domain>/compose.env up -d   # the deployment's own files, and yours last
```

The fake account links by QR code or by phone `+15550000000` with code
`12345`, and its contact `@alice` answers every message with an echo.

### Delta Chat

**Optional, not part of the default stack, and with no released image
yet**: `make env` answers `DELTAGRAM=1` with "not available yet" unless
`DELTAGRAM_IMAGE=` names an image of your own; what follows describes the
gateway as 0.0.6 runs. Without `DELTAGRAM=1` no
mail runs: no gateway container, no port 25, no mail records in `make
dns`. ejabberd.yml keeps `delta.<domain>`'s loopback listener (5351), ACL
and privileges; they are idle while nothing connects as that name, whose
secret is in no one's env.

`make env ... DELTAGRAM=1` adds the Delta Chat gateway
(`compose.deltagram.yaml`): every user of the domain is a Delta Chat
(chatmail) address at their own JID, `ann@chat.example.org`, and their
mail contacts are `bob\40example.org@delta.<domain>` in their roster.
The OpenPGP keys are on the users' devices (the app publishes the public
key in PEP); the gateway carries their encrypted mail and never reads it.
It holds two keys of its own: the domain's DKIM key and the master key its
queue and the users' settings are sealed under.

1. `make env ... DELTAGRAM=1`. The first one makes both keys with the gateway's image.
2. `make dns ... DELTAGRAM=1`: the four records, `MX 10 <domain>.` (this
   host), `"v=spf1 a mx -all"`, `deltagram._domainkey` and `_dmarc`
   (`p=reject`). The domain's mail now comes here: if the domain has an
   SPF record already, merge `a mx` into it rather than adding a second.
   Ask the hosting provider for the PTR record: the server's address
   pointing back at the domain, without which most receivers refuse the
   mail.
3. Port 25 open both ways. Many hosts block 25 out: then send through a
   smarthost, `SMARTHOST='host:port [user:pass]'` at `make env`. Rootless
   Podman binds 25 only with `net.ipv4.ip_unprivileged_port_start` at 25
   or below.

A domain whose mail lived elsewhere keeps it with `LEGACY_MX=host[:port]`:
classic mail the users' settings do not take goes there unchanged
instead of being refused. Both settings are
kept from one `make env` to the next; `LEGACY_MX=` empties one.

Who gets in: encrypted mail to a user with a key, the SecureJoin handshake,
and chat messages from people the user knows. A chat message from a
stranger is a contact request by default; `DELTAGRAM_STRANGERS=encrypted`
(in a compose override's `environment`) refuses those. Classic mail (a
Thunderbird, a web form) is each user's choice in the gateway's Settings,
as Delta Chat's "Show classic emails": from contacts (the default), from
anyone whose SPF or DKIM passes, or none.

`state/<domain>/deltagram/` holds `env` (0600), `key` and `dkim.pem` (both
0400, the container's user's) and `dkim.txt`, the record for `make dns`.
Losing `dkim.pem`: `make env` again (it makes a new one when the file is
gone) and change the DNS record; until the record changes, the mail fails
DKIM and DMARC refuses it. Losing `key`: the
queued mail and the users' settings are gone, nothing else (contacts and
keys are in the users' rosters and PEP); back it up apart from the volume
`deltagram` (with Podman, `podman unshare cat`).

### Sticker packs

XEP-0449 has no registry of public sticker packs, so the server keeps its
own: the **sticker catalogue**, node `urn:xmpp:stickers:0` on the pubsub
service `pubsub.<domain>` (`access_model` open, `persist_items`,
`max_items` max, `publish_model` publishers). Each item is a pack; every
client reads the node with plain XEP-0060 and adds a pack from it by its
URI, `xmpp:pubsub.<domain>?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=<id>`
(anotherim's Stickers page, "All stickers", lists it). Two kinds of pack go
there (the second only in the past):

- **The admin's.** libtacky's `tackyd stickers publish -acc admin@<domain>
  -password … -dir DIR -name NAME [-summary TEXT]` makes a pack of the
  images in DIR (each put into `upload.<domain>`), publishes it on the
  catalogue, creating the node when it is not there, and prints its URI.
  Run it from any machine with libtacky's `tackyd` that reaches the
  server.
- **Telegram sets, before tackygram 0.5.** Older gateways published
  imported sets here; their packs stay and are still read. Since 0.5 the
  gateway serves Telegram sets itself, as node `urn:xmpp:stickers:0` on
  `telegram.<domain>` (its "Import Telegram sticker pack" command answers
  that URI), and writes nothing to this catalogue.

Whoever creates the node owns it, and only the owner and its publishers
may publish. `pubsub_createnode` in ejabberd.yml lets local users create
nodes (and a pre-0.5 gateway, which created the node itself).

The packs' files are ordinary uploads (see "Uploads"): whatever removes
old files from the `uploads` volume empties the catalogue's packs with
them.

### User directory

There is none by default, and no component of ours: a public server
lists nobody, and people find each other by address or invite link
(`mod_invites`). For an organisation where everyone is meant to be found
(a provisioned staff or citizen registry), stock `mod_vcard` search
answers XEP-0055 on `vjud.<domain>` (Gajim and Psi search it;
Conversations and Dino do not). `ejabberd.yml` carries it commented out
under `mod_vcard`; uncomment it and replace `search: false`.

It is **not opt-in**: it lists every account whose client wrote a vCard
with a name, searches the vCard's other fields too (email, birthday,
city, organisation; `prefix*` wildcards), and has no access rule or rate
limit of its own, so anyone may search it, other servers' users
included, over federation. On a public server that is a name/email to
JID list for spammers; keep it off there. With an LDAP registry,
`db_type: ldap` and `ldap_search_fields` make any attribute searchable
(a phone number, a personal code), and the vCards come read-only from
LDAP.

### Group rooms (MUX)

`make env ... MUX=1` adds [MUX](https://dev.another.im/another-im/mux)
(`compose.mux.yaml`) as the component `mux.<domain>`, in ejabberd's
network namespace on the loopback, on a component listener of its own
(5348) with a secret of its own. A room there holds text, voice and feed channels, members, roles
(hats) and invite links; each text channel is an ordinary XEP-0045 room to
any MUC client, and the room's own JID is its first one. ejabberd needs no
module for it and grants it no privilege. Its store is the compose volume
`mux`, SQLite, not encrypted at rest.

1. The image, `dev.another.im/another-im/mux:0.3` (`MUX_IMAGE`, pinned by
   tag in the Makefile; another one: `MUX_IMAGE=`), which `make up` pulls.
2. `make env ... MUX=1`. It writes
   `state/<domain>/mux/env` (0600): `MUX_DOMAIN=mux.<domain>`,
   `MUX_SERVER=<domain>`, `MUX_PORT=5348` and its secret, the one
   `secrets.env`'s `MUX_COMPONENT` holds. `MUX=0` leaves it out.
3. DNS and the certificate. Other servers' users reach `mux.<domain>`
   over federation on 5269, as they reach `conference.<domain>`: `make dns`
   lists its A, AAAA and SRV records, and the certificate names it (a
   `*.<domain>` one does; `make certs-selfsigned` always names it; with
   `CERTS=acme` `make up` asks for it).
4. The voice. The image runs its own LiveKit server (the box, MUX's
   `docs/in-a-box.md`), and the overlay opens its ports on the host (the
   "Ports" section): the media on 50000-50200 udp and 7881 tcp, LiveKit's
   TURN for the voice on 3479 udp (3478 is ejabberd's STUN/TURN, in the
   same network namespace) and 5349 tcp over TLS, all announced at the
   deployment's `IP` (`-public-ip`; the box asks no STUN server). The
   signalling is a WebSocket on port 7880; a published port arrives at the
   container's address in the namespace, not its loopback, so the overlay
   gives the component `-voice-bind 0.0.0.0:7880` (mux 0.2 and later; the
   0.1 image refuses the option) and publishes 7880 on the host's loopback
   alone as 127.0.0.1:7880: run a TLS proxy in front of it as
   `wss://sfu.<domain>` (`make dns` lists `sfu`'s A record; its certificate
   is the proxy's own), for nginx:

   ```nginx
   server {
       listen 443 ssl;
       server_name sfu.chat.example.org;
       # ssl_certificate ...; ssl_certificate_key ...;
       location / {
           proxy_pass http://127.0.0.1:7880;
           proxy_http_version 1.1;
           proxy_set_header Upgrade $http_upgrade;
           proxy_set_header Connection "upgrade";
           proxy_read_timeout 1h;
       }
   }
   ```

   The box's general TURN server (eturnal, for 1:1 calls) stays off here
   (`-turn off`): ejabberd's TURN on 3478 serves this server's calls, and
   its ports would clash. TURN over TLS wants the server's certificate: the
   service `mux-tls` (`tls-sync.sh`, as the Telegram gateway's copy) puts
   the certificate and its key into the volume `mux-tls` for the component,
   which reads them at start and when they change; with `CERTS=acme`
   `compose.mux-acme.yaml` gives it the database volume where ejabberd
   keeps the certificate. The component refuses to start while the pair is
   not there yet (the first seconds; with `CERTS=acme` until `make up` has
   asked for the certificate) and is restarted until it is: "cannot read
   /run/tls/cert.pem" in its log meanwhile is that wait, not a fault.

After `make up` the component logs `connected as mux.<domain>`, and
ejabberd lists `mux.<domain>` among the domain's disco items while it is
connected, as it lists every component: a client finds it there beside
`conference.<domain>`, a `conference`/`text` service with MUC, MAM and
MUC/Sub, and its `disco#items` lists the public rooms. This server's users
may create rooms (the component's default, `-policy-create local`); who
joins one is the room's join model. The component's other options
(admins, who may create, limits, the invite landing page; its
`component/main.tcl` header lists them) are its command in a compose
override. An override's `command` takes the place of the whole of
`compose.mux.yaml`'s, so copy that one and add to it:

```yaml
services:
  mux:
    command: [..., the options of compose.mux.yaml's command, ..., -admins, admin@chat.example.org]
```

One instance runs; a second one (a standby, or beside a second ejabberd
node) only with the lease, as `compose.mux.yaml`'s header says: ejabberd
routes a component's name to every connection of it, so two connected at
once split the traffic. In a cluster (`MODE=cluster`, "Modes and cluster")
MUX is still one instance, on one host.

Pushes. A member who is not in a channel gets its messages at their bare
JID as ejabberd's MUC/Sub wrapper, archived like any message, and a message
that mentions them as XEP-0452's forward (`urn:xmpp:mmn:0`) instead.
`mod_apush` opens both, as it opens another server's room's wrappers, when
they come from a room's JID (not this server's own hosts or pubsub
services): the forward is pushed as a mention when the user bookmarked the
room or listed it mentions-only, and the copy of a member's own message,
which MUX marks with the push hint of kind `own`, wakes no one. A XEP-0513 mention by occupant id is found only in this
server's own rooms, whose salt `mod_apush` reads from `mod_muc`; MUX's
forward needs none.

A server on ProcessOne's ejabberd package runs the image beside it with
the host's network, the component port being ejabberd's on the loopback
there:

```sh
podman run -d --name mux --network host --restart unless-stopped \
    --env-file /etc/mux/env -v mux:/var/lib/mux dev.another.im/another-im/mux:0.3 \
    -data /var/lib/mux -public-ip <the host's address> -turn off -voice-turn-udp 3479
```

(or MUX's Podman quadlet, `deploy/mux.container`, which says the same and
holds the box's options; its ports, the TLS proxy for `sfu.<domain>` and
`-tls-cert`/`-tls-key` for TURN over TLS are the operator's there, and
`-turn off` only where ejabberd's own TURN is on 3478; with the host's
network LiveKit's 127.0.0.1:7880 is already the host's, so no
`-voice-bind` and no relay)

with `/etc/mux/env` (0600) holding `MUX_DOMAIN=mux.<domain>`,
`MUX_SERVER=<domain>`, `COMPONENT_SECRET=` and `MUX_PORT=5348` (the
listener below). The component listens on nothing, so the host's
network opens no port. ejabberd's `ejabberd.yml` there gets a component
listener of its own on `127.0.0.1` (a listener lets a component send as
any name in its `hosts`, so one per component):

```yaml
listen:
  -
    port: 5348
    ip: "127.0.0.1"
    module: ejabberd_service
    hosts:
      mux.chat.example.org:
        password: "<mux's secret>"
```

and the server's certificate (`certfiles`) names `mux.<domain>`, which
the zone points at the host (the A and SRV records `make dns MUX=1`
prints, for that domain). Pushes for MUX's rooms need the
`ejabberd-mod-apush` package of this release or later (`make module-deb`);
an older one pushes none of them. Nothing else in ejabberd changes.

Megolm channels (encrypted with Megolm, chosen when a channel is made) need
no Matrix gateway: `mod_megolm` hands out their one-time keys. Channels
that mirror a Matrix room did need one; MUX has refused to make them since
0.2.0.

### Matrix

The server does not federate with Matrix now. `mod_matrix_gw`, our fork of
ejabberd's Matrix gateway, is switched off (2026-12-24): `make env
MATRIX_GW=1` is refused, and the next `make env` of a deployment that had
it on turns it off and says so. Its signing key (`secrets.env`) and its
rows in PostgreSQL stay: keep both, they say which Matrix rooms the users
were in. Those rooms are out of reach meanwhile, and what is written there
does not arrive. The module, its package and its rigs (`make test-matrix`,
`test-matrix-cluster`) are still here, as the reference for what replaces
it.

A `/.well-known/matrix/server` that names this server, or a published port
8448, has no use while it is off.

**matrigram** ([its repository](https://dev.another.im/another-im/matrigram))
takes its place: a program beside the server, with any of the three, as
the component `matrix.<domain>`. Its first version is 0.1.0; what that
holds comes with its release. It has no released image yet, so
`MATRIGRAM=1` is answered "not available yet" unless `MATRIGRAM_IMAGE=`
names one; its place is ready and has not been run:

- the server gives it a component listener (ejabberd 5352, Prosody 5352,
  Openfire its one port 5347), a secret of its own and no privilege;
- other Matrix servers reach it on tcp 8448, with the domain's
  certificate; the accounts are `@user:<domain>`. It federates with every
  Matrix server or is off, so `FEDERATION=off` beside it is refused
  unless `MATRIX_FEDERATION=on` says it is meant;
- `make env` writes its one file of configuration,
  `state/<domain>/matrigram/config.json`, readable by its container's
  user alone since the component's secret is in it;
- **back up the volume `matrigram`**: it holds the gateway's signing key,
  which is the domain's identity to the Matrix federation. With a lost key
  the domain is a new server to every other one, and nothing brings the
  old one back.

It serves the first domain alone, and one instance, also beside a cluster.

### Guests

(On Prosody `prosody/mod_guests` does the same, over the same protocol and
with the same limits, with three differences: a guest makes no roster
invitation, its proof of work is 6 digits unless `ANONYMOUS_POW` says
otherwise, and its connection is held to 3000 bytes a second, not 1000. The text below names ejabberd's parts.)

(On Openfire our plugin does it, and a guest's name is a random UUID.
**Leave the proof of work on there**, as it is by default: with it turned
off (`ANONYMOUS_POW=0`, or `POW_DIFFICULTY=0` alone) guests of apps on
libtacky 1.5.0-rc1 or older cannot log in.)

With `MUX=1` the domain also takes anonymous logins: `make env` gives
ejabberd `auth_method: [sql, anonymous]` (the macro `AUTH_METHOD`) and
`ejabberd.yml` has `anonymous_protocol: sasl_anon`. Whoever opens a room's
link in the web app without an account joins as a guest (MUX's
`docs/guests.md`): a client offering SASL ANONYMOUS gets a random user on
the domain itself, digits alone (`83020187743518290031@<domain>`),
for one session. No other host,
so no DNS record and no certificate name is added. The accounts log in,
register and are pushed as before.

- **SASL2 or SASL1.** A guest's stream names no user. The release offers
  SASL2 only to a stream whose `from` names one, and then accepts no
  identity but that user's, which an anonymous one never is; since 26.12
  (processone/xmpp#121 and processone/ejabberd#4671, patches here
  before) a stream that names no user is offered SASL2 with the
  mechanisms of SASL, ANONYMOUS among them, so a guest
  logs in and binds inline with Bind 2 as an account does, with no FAST
  token and no SCRAM upgrade (a token would outlive the user, an upgrade
  would make it an account). The RFC 6120 way with a resource bind works
  as before. Naming a user that does not exist no longer logs a crash
  report from `mod_scram_upgrade`.
- **The fence.** `mod_guests` (ours, `ejabberd/modules/mod_guests`) goes by
  how the session logged in, not by its name. A guest's stanza goes only to
  its own JIDs (its roster, PEP, private storage, vCard, archive), the bare
  domain and `GUEST_SERVICES`, the rooms: `conference.<domain>` and, with
  `MUX=1`, `mux.<domain>`, their
  occupants included. Anything else gets `not-allowed`: another user of
  this or any server (no s2s connection is opened), the gateways
  (`telegram.`, `delta.`, the Matrix gateway's `matrix.`),
  push, upload, `pubsub.`; any presence subscription and any push enable,
  wherever it goes. Of the bare domain a guest may ask (an iq get or set) only disco,
  ping, time, version, last activity, the server's vCard and a roster
  invitation (XEP-0401's `invite` command); everything else there is
  refused, so TURN and the external services (XEP-0215), an invitation
  that creates an account, in-band registration, the other ad-hoc
  commands and any module's iq that acts later or for the user stay the
  accounts'. Nor may a guest have a room
  relay for it to another JID: a mediated invitation or a decline
  (`muc#user`; one the codec cannot read too) or a MucSub subscription of
  another JID.
- **Proof of work first.** While ANONYMOUS is offered, the stream's features
  carry `<pow xmlns='https://ns.another.im/pow/0' algo='sha-256'
  prefix='PREFIX'>SUFFIX</pow>`: PREFIX random for that stream, single-use,
  good for 120 seconds, SUFFIX as many hex digits as `ANONYMOUS_POW` asks.
  The `<auth mechanism='ANONYMOUS'>` trace (over SASL2 the
  `<authenticate mechanism='ANONYMOUS'>`'s initial response, the same proof
  asked the same way) must be `pow:PREFIX:SUFFIX:COUNTER`,
  SHA-256 of PREFIX followed by COUNTER ending in SUFFIX: the registration's
  hashcash (`captcha_pow`), as `tacky::hashcash` solves it. A missing,
  wrong, used or late answer is `<failure><not-authorized/><text>proof of
  work required</text></failure>` and the stream ends; no session is made.
  `ANONYMOUS_POW=` at `make env`: `auto` (the default: `POW_DIFFICULTY`'s,
  6 by default, a registration's work: a native client's median solve is
  some 2.4 s at libtacky's 4.8 M tries/s, each digit more is 16 times
  that), a number of hex digits, or 0 for none (no `<pow/>` offered, a
  trace ignored).
- **A rate and a cap.** At most 20 anonymous logins an address (an IPv6
  address's /64) a minute, and at most 1000 guests on the node at once;
  past either, `temporary-auth-failure`. `mod_guests`' `max_logins_per_ip`,
  `login_window` and `max_sessions` in `ejabberd.yml` (0: no limit). The
  rate and the cap count this node's guests only (a cluster of N takes N
  times as many).
- **Gone at logout.** When a guest's session ends, ejabberd removes
  everything it kept for it: roster, archive, PEP, private storage,
  vCard, push registrations, invitations, last activity. 26.09 removed
  none of it (its anonymous backend did not recognise a SASL ANONYMOUS
  session as its own) and let a guest set a password, which turned it
  into an account with no registration; 26.12 has the fix, a patch here
  before.
  A guest whose connection drops is held for resumption five minutes
  (stream management's default): it cannot enable push, so never the 24
  hours a push-enabled session is held.
- **After a crash.** A guest whose server stops or crashes under it runs no
  logout: its rows stay, its user no longer exists. At start (once ejabberd
  has started) `mod_guests` removes them, as `ejabberdctl unregister
  <guest> <domain>` would for one: every user of a guest's name (digits alone) that is neither an account
  nor connected, found in `mod_last`'s store (each
  session leaves a row there) and, on Mnesia, in the roster, private
  storage and vCard tables (`sweep: false` turns it off). In a cluster
  only a node that starts alone sweeps, and a guest connected to any node
  is kept.
- **Not purged, anywhere.** What a guest left outside ejabberd stays: its
  rows in MUX's store (a guest is never a member there, but the archive
  keeps its messages), Matrix gateway rooms, apushd's registrations.
- **Named by ejabberd, told apart by the session.** ejabberd names an anonymous user by digits alone (a random
  number and a counter) and has the ACL rule `anonymous_user: true`
  (processone/ejabberd#4670): the ACL `anonymous` is that rule, which
  matches a session by how it logged in and a JID by its user's live
  anonymous sessions.
- **No account of a guest's name.** An account named as a guest could be
  taken for one while that guest is connected, so none may be made: the
  access rule `register` (`- deny: guest_names`, 16 digits or more, then
  `- allow: all`), which `mod_register`'s `access` names, refuses it in
  band and through an invitation (both go through `mod_register`; the
  client gets `forbidden`); and `mod_guests` refuses it on every path,
  `ejabberdctl register` and the admin API included, on a host where
  anonymous logins are on (`check_register_user`: 16 digits or more).
  `guest-carol`, `guestbook` and a phone number's 15 digits register.
- **Fewer rights.** Besides the fence, the ACL `anonymous` is
  refused rooms on `conference.<domain>` (`muc_create`), nodes on
  `pubsub.<domain>`, upload slots, the bytestreams proxy, TURN and
  account invitations (`accounts`), gets the shaper `guest` and one
  session, and leaves no tombstone. What matters goes by the session
  first: pubsub., upload, the proxy, TURN and invitations are the
  fence's, so the ACL there only repeats it. Left to the ACL alone:
  creating a room on `conference.<domain>`, the shaper and
  `max_user_sessions`; the tombstones and the sweep run with no session
  (the sweep takes only users of a guest's name that are neither an
  account nor connected, so it never touches an account; an anonymous
  user leaves no tombstone).
- **Shaped.** A guest's connection gets the shaper `guest` (1000 bytes a
  second, bursts of 10000; its voice and video go to the room's media
  server, not through ejabberd), and `max_user_sessions` is 1 for it.
- **In the rooms** a guest is whatever the room makes of a stranger: on
  `conference.<domain>` a participant; MUX gives a guest that says so
  (its joins carry `<guest/>`) the hat `guest`.

A server on ProcessOne's ejabberd package gets the same with four things:

1. `ejabberd-patch-captcha-pow` of this release or later and
   `ejabberd-mod-guests` (`make module-deb`), and a restart. Without the
   patch package a resumption waits a second (see "Patched ejabberd");
   without `mod_guests` a guest reaches anyone.
2. In its `ejabberd.yml`, anonymous logins for the one domain only, under
   `host_config` (at the top level they would be every virtual host's),
   the host's own method kept, with `mod_guests`; the ACL and rules of
   this repository's `ejabberd.yml` for that host (search it for
   `anonymous`):

   ```yaml
   host_config:
     chat.example.org:
       auth_method: [sql, anonymous]  # the method the host had (production: sql, on pgsql), then anonymous
       anonymous_protocol: sasl_anon
   append_host_config:
     chat.example.org:
       modules:
         mod_guests:
           services: [conference.chat.example.org, mux.chat.example.org]
           anonymous_pow: auto        # captcha_pow's
           max_logins_per_ip: 20
           login_window: 60
           max_sessions: 1000
   acl:
     anonymous:
       anonymous_user: true    # by how a session logged in
       user_regexp: "^[0-9]{16,}$"   # and by name, for one that has left (tombstones)
     guest_names:              # what no account may be named
       user_regexp: "^[0-9]{16,}$"
   access_rules:
     register:                 # global: harmless on a host without guests
       - deny: guest_names
       # - deny: role_names    # with the ACL of the reserved names ("Reserved names")
       - allow: all            # or whatever the rule allowed before
     muc_create:
       - deny: anonymous
       - allow: local
     # ... the same deny first in the rules for pubsub nodes, uploads,
     # mod_invites' access_create_account, mod_proxy65 and mod_stun_disco
   shaper:
     guest:
       rate: 1000
       burst_size: 10000
   shaper_rules:
     max_user_sessions:
       1: anonymous
       10: all
     c2s_shaper:
       none: admin
       guest: anonymous
       normal: all
   modules:
     mod_register:
       access: register        # ProcessOne's file names no access (so `all`):
                               # without this line the rule above does nothing
       # ... the options it has (captcha_protected, ip_access, ...) kept
   ```

   `mod_guests` refuses a guest's name on every path anyway once it is
   loaded for the host, but name the rule: `mod_register` answers the
   client `forbidden` before it asks.
3. Before that, no account named like a guest: `ejabberdctl
   registered_users <domain> | grep -E '^[0-9]{16,}$'` prints
   nothing (such an account would get a guest's rights from the ACL; the
   sweep never touches an account).
4. After a restart that left guests behind, the log says "Removed N
   guests of <domain> that a stop or crash left behind".

### The admin

`admin@<domain>` is the admin, and only the operator makes that account:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl register admin <domain> <password>
```

Take a long random password (`openssl rand -base64 24`): this account can
set every other one's, and nothing else holds a guesser off for good
("Ports", the limit on failed logins).
Do it right after the first `make up`. No client can register `admin`, in
band or through an invitation, nor another reserved name; `ejabberdctl
register` makes them. The admin may run the ad-hoc administration commands
(XEP-0133) from a client: other accounts' passwords, their removal, the
node's restart.

**Before 0.1.1** the admin was whoever held the name `admin`, and a client
could register it: on a server whose operator had not made the account
yet, the first stranger to register `admin` was its administrator. On a
deployment made with an older image, make sure the account is yours: the
command above; if it answers that the account exists and you did not make
it, `ejabberdctl change_password admin <domain> <password>` and
`ejabberdctl kick_user admin <domain>`. A stranger who held the name could
set any account's password and so open it: look in ejabberd's log (`make
logs`) for the passwords changed since the server was made, give those
users new ones, and look at the accounts that are there (`ejabberdctl
registered_users <domain>`). The fix is in the image of the 0.1 line
since 0.1.1: let the deployment name it (`IMAGE=...:0.1`, "Images"),
fetch it and `make up`; nothing in `state/` changes, and an
administrator called `admin@<domain>` stays one.

With `SERVER=prosody` there is no such name: the first administrator comes
by the invitation "Three servers" shows, and others by `prosodyctl`. With
`SERVER=openfire` the account `admin` is there from the first start, its
password made by `make env` (`ADMIN_PASSWORD` in
`state/<domain>/openfire.env`), so no client can take it.

### Reserved names

Some names no client registers, in band or through an invitation: those
of a role (`admin`, `root`, `postmaster`, `abuse`, `support`), of the
server's own voice (`info`, `noreply`, `official`, `moderator`) and of its
services (`conference`, `upload`, `push`, `xmpp`), 119 in all, in the
file [`reserved-names`](reserved-names). An account by such a name could
pass for the server's own. The operator makes the ones that are wanted
(`ejabberdctl register`, `prosodyctl adduser`), and accounts that were
there before stay.

A deployment's own list: copy `reserved-names` to
`state/<domain>/reserved-names`, change it, then `make env` and `make up`;
it stands in place of the default as a whole. With ejabberd it has to
keep `admin`, since that name is the administrator.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| how | the ACL `role_names` in the access rule `register` (`ejabberd.yml`) | `mod_block_registrations`, a community module, which refuses look-alikes too (`аdmin` with a Cyrillic letter) | our plugin |
| the list | the 119, or the deployment's own | the 119, or the deployment's own | the 119, or the deployment's own |
| run live | with this list, 18 of its names tried in band and `admin` with an invitation [`test-admin-name`: 31 of 31] | with this list, two of its names tried, with an invitation [`test-prosody`] | with this list, two of its names tried in band [`tests/openfire.sh`] |

The admin API on the loopback's 5280 takes the admin's OAuth token alone
(no password, nothing for the address; the sidecars share that loopback):

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl oauth_issue_token admin <domain> 3600 ejabberd:admin
curl -H "Authorization: Bearer <token>" -d '{"host":"<domain>"}' http://127.0.0.1:5280/api/registered_users   # inside the container's network
```

No sidecar calls the API; ejabberdctl does the work.

### Deleted accounts

Whoever registered the username of a deleted account would inherit what
the name still owns elsewhere: the Telegram gateway's link (when the
account was deleted while the gateway was down), room affiliations,
entries in other people's rosters, bookmarks, OMEMO trust. So
`mod_tombstones` (ours, `ejabberd/modules/mod_tombstones`) keeps a
tombstone, in PostgreSQL (`default_db`), for every account removed, by whatever path:
XEP-0077 `<remove/>` from a client, `ejabberdctl unregister`, the admin
API, `delete_old_users` (an `unregister` of a name that never existed
leaves one too). A registration of a tombstoned name is refused, by
whatever path:

| path | answer |
|---|---|
| in band (XEP-0077), as the apps register | `<conflict/>` "This username was used before and cannot be registered again", after the proof of work |
| in band with an invitation (XEP-0401, XEP-0445) | the same conflict; the invitation stays usable for another name |
| `ejabberdctl register`, the admin API's `register` | "Can't register user …: Not allowed" (ejabberd's own text; the log says it was a tombstone) |

The admin lists the tombstones and frees a name by hand:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl list_tombstones <domain>
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl remove_tombstone <user> <domain>
```

A tombstone is kept forever; `expire` under `mod_tombstones` (e.g.
`365days`) would let names come back after that long. `db_type: mnesia`
keeps them in mnesia instead; on SQL it takes SQLite or PostgreSQL (with
another `sql_type` the module does not start). A server on ProcessOne's own .deb gets the
module as the package ejabberd-mod-tombstones (`make module-deb`); its
README has the one line to add under `modules:`. Accounts removed before
the module ran have no tombstone. A guest of the group rooms (an anonymous
user, removed at every logout and by `mod_guests`' sweep) leaves none:
`access: accounts` under `mod_tombstones` keeps tombstones for the accounts
alone.

### The archive's partitions

On PostgreSQL the message archive (mod_mam's table `archive`) is
partitioned by month: `ejabberd/sql/archive-partitioned.sql` makes it
before ejabberd first starts (the bundled PostgreSQL's first start, `make
pg-schema` for yours), with upstream's columns and indexes, so ejabberd
uses it unchanged. A month is `archive_yYYYYmMM`; `archive_default` takes
a row no month is made for, so an insert never fails. `make pg-schema`
again makes the months up to 24 ahead (`SELECT anotherim_archive_partitions(24)`;
once a year is enough, several nodes at once are fine). A MAM page reads
the months newest first and stops at its limit; a time bound skips the
months outside it. Old months can go whole (`DROP TABLE archive_y2025m01`)
if a retention is ever wanted; mod_account_quota trims by rows as before.

An existing plain `archive` (an older server's, or one ejabberd made
because the file was not applied first) is partitioned in place by
`ejabberd/sql/migrate/`: `archive-migrate-1.sql` online (indexes, a
validated CHECK), then `archive-migrate-2.sql` (under a second, ejabberd
may keep running); the old table becomes the history partition
`archive_old`, nothing is copied. `archive-rollback.sql` undoes it. Steps
and numbers: docs/scale.md, "Archive migration".


## Login

In our apps nobody types a JID and a password (other clients log in with
them as with any server). (A guest of the group rooms types
neither: it logs in anonymously, see "Guests".)

- **Registration.** A new account is the proof of work, and the client makes
  a long random password and keeps it.
- **Sessions.** Every device has a FAST token of its own from its first
  login, and its sessions use that token.
- **The password** does two things only:
  - It changes the password. A session that logged in with a token may not
    (`not-allowed`), so a device's token is never enough to take the
    account.
  - It takes the account back: changing the password ends every token.

**Other clients** (Conversations, Dino, Gajim and the like) log in with the
address and the password.

- **An older account and a client that knows no more than SCRAM-SHA-1**
  (Dino 0.5), on ejabberd: an account made with 20261225.0, or moved from
  0.1.x, has no SHA-1 form of its password. Dino says "Wrong username or
  password" there, though it is right, until the password is set once
  more; it may be the same one. Best the person does it, in a client that
  gets in; else the operator, `ejabberdctl change_password <name> <domain>
  <password>`, and then the password stands in the shell's history and,
  for that moment, in the host's list of processes. A client that goes on
  trying by itself runs into the limit on failed logins ("Ports"): after
  twenty in a row its whole address, everybody behind it, is refused for
  ten minutes. On Openfire there is nothing to do: it has always kept all
  three forms.
- **Prosody** keeps one form, SCRAM-SHA-256's, and so has no SCRAM-SHA-1
  beside it. For clients that do not know SCRAM-SHA-256 (Dino 0.5) it takes
  PLAIN, as a stock Prosody does, inside TLS alone, for every account old
  or new: the password itself then goes to the server at each such login,
  which checks it and does not store it. Dino does not tell its user
  that. Clients that know SCRAM-SHA-256 take that, and their password never
  leaves the device.
- **What the SHA-1 form costs.** Something only if the database is stolen:
  a weak password is guessed from it more cheaply than from the two
  others.
- **Registering, on ejabberd.** Conversations cannot make an account in the
  open way: it wants a CAPTCHA with a picture and has no proof of work. It
  comes in by an invitation: `ejabberdctl generate_invite <domain>`, or
  one that somebody with an account makes in the app, and the link opened
  on the phone.
- **Files and pictures** need your TLS proxy for `upload.<domain>`
  ("Uploads" has the block for nginx). Without it a client is given an
  address where nothing answers; `make check` says so.

Planned:
- **Pairing by QR code.** A new device shows a one-time key as a QR code.
  A logged-in device scans it, and a module of ours makes a token for the
  new device, sealed to that key. The new device collects it and logs in.
  The password never leaves the first device.
- **Recovery.** The password itself, shown once at registration as a code
  to write down.

## Uploads

A client asks `upload.<domain>` for a slot and gets two URLs under
`UPLOAD_URL`: a PUT for exactly the size asked (another size is refused
413, the slot open for 5 hours), and the GET where the file will be. The
service is the release's own `mod_http_upload`; ejabberd keeps the files
itself, in the volume `uploads` (`/opt/ejabberd/upload`), and serves both
URLs. The path is `<sha1 of the uploader's bare JID>/<40 random
characters>/<name>`: the URL is the secret, the same hash marks one
uploader's files, and OMEMO files are encrypted anyway. An account's files
are deleted with the account. The limit is 100 MiB, for local users and for
the Telegram gateway, which puts there the stickers its users get, asking
as the peer's JID (`<id>@telegram.<domain>`), and the Delta Chat gateway,
which puts there the files that come by mail: the access rule `upload` in
ejabberd.yml grants the ACLs `telegram_gateway` and `delta_gateway` beside
`local`. Every answer carries CORS headers for any origin (GET, HEAD, PUT),
for the web client.

The listener is plain HTTP on 5445, which compose publishes on the host's
loopback alone (`UPLOAD_PORT`): your TLS
proxy is `https://upload.<domain>/` and passes everything to
`http://127.0.0.1:5445/`, request bodies up to 100 MiB, the `Host` header
as it is (`mod_http_upload` finds the slot's service by host and path).
With nginx:

    server {
        listen 443 ssl; server_name upload.chat.example;
        client_max_body_size 101m;
        location /files/ {
            proxy_pass http://127.0.0.1:5445;
            proxy_set_header Host $host;
            proxy_request_buffering off;
        }
    }

Without a proxy, `make env UPLOAD_URL=https://<domain>:5443/files/` has
the slots on 5443, which serves `/files` too under the domain's
certificate.

**With `SERVER=openfire` nothing limits what one account uploads** but the
100 MiB of a file: no limit a day or in all, the account quota does not count
uploads, and nothing removes them. Give their volume (`openfire`) a file
system of its own, apart from the database's (`postgres`), so that uploads
that fill it do not stop the server. For a directory `/srv/uploads` on such a
file system, before the first `make up` (`<project>`: `COMPOSE_PROJECT_NAME`
in `compose.env`; `9000` is the container's user; with podman, `podman
unshare chown` and `podman volume`):

    chown 9000:9000 /srv/uploads
    docker volume create --opt type=none --opt o=bind \
        --opt device=/srv/uploads <project>_openfire

`make up` then warns that it did not make that volume itself, and uses it.

Nothing expires files: remove old ones from the volume if that is wanted
(not with sticker packs in the catalogue, whose files are uploads too).
`mod_http_upload_quota` (the release's) could, and is not loaded.

### Matrix files

The Matrix gateway (`mod_matrix_gw`, the fork in
`ejabberd/modules/mod_matrix_gw`; its media are `mod_matrix_gw_media`)
carries files both ways through this store and keeps no bytes itself:

- **From Matrix.** A file in a Matrix chat is fetched once over the
  federation (the signed `/_matrix/federation/v1/media/download`, the
  older unauthenticated `/_matrix/media/v3/download` for servers that lack
  it), put here through a slot the gateway asks for as its own JID
  `matrix.<domain>` (the ACL `matrix_gateway` in the access rule `upload`),
  and the XMPP side gets that link (XEP-0066 and XEP-0447). In an encrypted
  chat the device asks the gateway for the copy and gets the ciphertext's
  link; the key never leaves the device.
- **To Matrix.** A share of a file here gets an `mxc://<domain>/<id>`, and
  other servers fetching it are sent to the file's URL here (a `Location`
  in the federation's answer, a 307 on the old endpoint when it allows
  one, else the bytes read from the store). A link anywhere else is sent
  as text.

What the gateway keeps, in mnesia: for each file of ours, the id it named
it by, its URL, name, type, size and when (`matrix_media`, at most
`media_max_entries`, the oldest forgotten first); for each file it fetched,
the remote server and id, the URL of the copy here, name, type, size and
when (`matrix_media_remote`), so a file is fetched once however many ask.
The copies are ordinary uploads, kept as any other.

| `mod_matrix_gw` option | default | |
|---|---|---|
| `upload_url` | where `mod_http_upload` says its files are read (`get_url`, else `put_url`) | the store's base URL: only a file under it crosses to Matrix |
| `media_max_bytes` | `104857600` | the largest file fetched from Matrix or served from the store, as the store's own limit |
| `media_max_entries` | `100000` | how many of the users' files have an `mxc://` id |

None of them needs a line in ejabberd.yml here.

## Patched ejabberd

One release for the image and for the .debs, 26.12, and one series of patches
on it, `ejabberd/patches/`, applied in the order of its `series`: those
upstream has taken since the release (none now) and those it has not taken
yet. The image is built from source at upstream's tag (`ejabberd/Dockerfile`);
the .debs are for ProcessOne's package of the same release
(`ejabberd/deb.Dockerfile`), the patched files compiled with its erl. Each
patch's own header says what it changes and why, `series` where it stands.

The base is always the newest release, never a commit after it; what is needed
from upstream's master comes in as a patch. A newer release: in
`ejabberd/Dockerfile` set `EJABBERD_VERSION` and `EJABBERD_SRC_SHA256`; in
`ejabberd/deb.Dockerfile` `EJABBERD_VERSION` and the two URLs and SHA-256; in
`ejabberd/module-deb.sh` `ejabberd_version` and `release_dir`; and drop from
`ejabberd/patches/` what the release has.

The aim is none: what is needed goes upstream, what upstream would not take
belongs in a module. "Offered" is the state on 2026-12-24.

| patch | what it fixes | upstream | dropped when |
|---|---|---|---|
| muc-captcha-subscribe-grace | a MUC/Sub subscribe's CAPTCHA solve counts for the grace period | #4683, open | a release has it |
| sm-replaced-wait | stream resumption no longer waits a second | #4662, open | a release has it |
| blocking-error | XEP-0191's `<blocked/>` in the error | #4684, open | a release has it |
| blocked-not-archived | a blocked message neither archived nor carboned | #4685, open | a release has it |
| muc-membersonly | a members-only room holds no non-member | #4686, open | a release has it |
| captcha-pow-web | the proof of work solved in a web page | #4682, open | a release has it |
| invite-preauth-captcha | an invitation registers without a CAPTCHA | #4680, open; our rule that an invited account's own invitations ask for it is the option `captcha_if_inviter_invited`, #4715, open | a release has both, the option set |
| muc-admin-affiliations | `get_room_affiliations` on a room stored by an older release | #4711, open | a release has it, or every room's affiliations are stored anew |
| muc-captcha-retry | a retried join not failed by its abandoned challenge | #4695, open | a release has it |
| muc-captcha-pass-bound | CAPTCHA passes only in captcha rooms, at most 10000 | #4694, open | a release has it |
| http-upload-cluster-slot | an upload slot from another node of a cluster accepted | #4712, open | a release has it |
| sql-schema-lock | nodes started at once on one PostgreSQL make its tables one at a time | #4713, open | a release has it |
| register-web-host | `mod_register_web`'s page asked for by a name that is no virtual host | #4716, open (a bug of 26.12) | a release has it |
| captcha-cluster | a challenge's page or answer on another node of a cluster | not offered; to be reshaped after #4682, whose functions it wraps | a release has it, or no cluster is run |

None of the last seven can be a module: each changes what a function of
ejabberd's own does, where there is no hook. `entrypoint.sh`'s shared key goes
with a release whose nodes, upgraded in a cluster, share one key from their
first start; upstream's b05d02426 (after 26.12) does it from the second.

Every name is `ejabberd-<patch>.patch`.

On a server running ProcessOne's 26.12-1 .deb, `make module-deb` builds the
modules' packages and `ejabberd-patch-captcha-pow`: the patched beams
installed over the release's with `dpkg-divert` (the release's kept as
`<name>.distrib`); removing the package puts them back. Each package depends
on exactly 26.12-1.

### The modules on an ejabberd of your own

For ProcessOne's 26.12-1 .deb on Debian 13 (amd64), each package alone or
several; the modules need neither the image nor `ejabberd-patch-captcha-pow`
(fixes to ejabberd itself, taken or left).

1. `apt-get install ./ejabberd-mod-apush_*.deb` (and others). Nothing changes yet.
2. Add the module's lines to `/opt/ejabberd/conf/ejabberd.yml`. They are in
   `/usr/share/doc/<package>/README`. A line for a module whose package is not
   installed keeps ejabberd from starting ("unknown ejabberd module"), so
   the package comes first.
3. `systemctl restart ejabberd`. The first time a reload is not enough: the
   running ejabberd does not know a module installed after its start and
   refuses the file, changing nothing. Later changes of options take
   `ejabberdctl reload_config`.
4. `mod_apush` also needs [apushd](https://dev.another.im/another-im/apushd),
   the service that sends to Apple, Google and the browsers, with the keys of
   the app it pushes to. Its README has the settings; in `ejabberd.yml`, under
   `listen`:

   ```yaml
     -
       port: 5347
       ip: "127.0.0.1"
       module: ejabberd_service
       hosts:
         push.example.org:
           password: "<componentKey of apushd's settings.json>"
   ```

   Without apushd everything else works and ejabberd's log says, for each
   message to a device that is away, "Push of a message through
   push.example.org held: it is not connected (the registration is kept)";
   the latest per chat goes out if apushd connects within `deferred_max`
   (2 minutes).

To remove one: take its lines out of `ejabberd.yml`, `systemctl restart
ejabberd`, then `apt-get remove <package>`. The other way round ejabberd runs
on until its next start, which fails. A module's tables stay in the database.
A newer ejabberd needs our packages built for it, all in one `apt-get install`.

### Upgrading a .deb server from 26.09

Never under a running node, and with every package in one apt run
(`make test-deb-upgrade` does these steps, and the way back):

1. Back up the database (`pg_dump -Fc -d ejabberd -f ejabberd-26.09.dump`,
   with your connection's options), `/opt/ejabberd/conf` and, once
   stopped, `/opt/ejabberd/database`. That backup is the sure way back;
   the rollback below is the other.
2. `systemctl stop ejabberd`, then `systemctl mask ejabberd`: ProcessOne's
   package restarts the service as soon as it is configured, before ours are.
   `/opt/ejabberd-26.09/erts-*/bin/epmd -kill` ends the old epmd.
3. `ejabberd.yml`: take out `anonymous_username` (26.12 refuses a file with
   an option it does not know). The guests are named by digits alone from
   then on, which the ACLs `anonymous` and `guest_names` must match
   (`^[0-9]{16,}$`, "Guests" above).
4. `ejabberdctl.cfg`: the Matrix gateway's `-pa` path to
   `/opt/ejabberd-26.12/...`; and where `ERLANG_NODE` is not
   `ejabberd@localhost`, `INET_DIST_INTERFACE` and `ERL_EPMD_ADDRESS` set to
   the address its host name resolves to: both are 127.0.0.1 by default since
   26.12, and `ejabberdctl` asks the epmd at the node's own address.
5. `apt-get install -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold ./ejabberd_26.12-1_amd64.deb
   ./ejabberd-*.deb`.
6. `ejabberd.yml`, with the new packages in place: under `mod_invites`
   `captcha_if_inviter_invited: true` (the 26.09 patch had this rule always;
   without the line an invited account's invitations ask for no CAPTCHA). An
   ejabberd without the option refuses the file, so before a rollback it goes.
   Where `default_db` is `sql`, `db_type: mnesia` under `mod_client_access`
   for as long as a way back is wanted: else it moves the remembered clients
   to SQL at the first start and 26.09 finds none after a rollback.
   `systemctl unmask ejabberd`, `systemctl start ejabberd`.

The SQL schema is the same in both. Back to 26.09: stop, mask, the old
packages with `--allow-downgrades`, the two files as they were, and
`psql -d ejabberd -f ejabberd/sql/migrate/muc-rollback-26.09.sql` before the
start: 26.12 stores a changed room affiliation in a form that crashes the
room in 26.09. What changes for users and scripts: the
occupant ids (XEP-0421) of every room are new, once (26.12 computes them
another way); guests are named by digits alone; the commands `oauth_issue_token`,
`add_rosteritem`, `delete_rosteritem`, `create_room`, `create_room_with_opts`,
`get_room_affiliation`, `user_sessions_info` and `connected_users_info` take or
give other arguments (`ejabberdctl help <command>`; `ejabberdctl --version 3
<command>` for the old ones). Never `apt remove ejabberd`: its script deletes
the user and the cookie.

A cluster made without this image: since 26.12 each node makes a random
shared key at its first start (`ejabberd.shared_key.txt` in the mnesia
directory) and takes the cluster's only when it joins. Nodes upgraded in
place must be given one file, or an answer to an iq of ejabberd's own that
reaches another node is dropped. The image does it (`entrypoint.sh`).

## Licence

anotherim-server and the modules of ours are under the MIT License
([LICENSE](LICENSE)): the Makefile and the scripts, the compose files, the
tests, our ejabberd modules (`ejabberd/modules/`, but for the one fork
below), our Prosody modules (`prosody/mod_*`) and our Openfire plugin
(`openfire/plugin/`, with `openfire/Setup.java`).

One module of ours is not: `openfire/privilege-plugin/`, the XEP-0356
plugin for Openfire, is under the GNU General Public License, version 3
(its `LICENSE` and the header of each file). It was written with the
Openfire plugin of tackygram, by og9jcr2gy and under that licence, as its
model.

What is somebody else's code changed keeps that code's licence:

- the patches to ejabberd (`ejabberd/patches/`)
  and the Matrix gateway `ejabberd/modules/mod_matrix_gw`, a fork of
  ejabberd's own module, are under ejabberd's GNU General Public License,
  version 2 or later;
- the patches to Openfire and to Ignite Realtime's plugins
  (`openfire/patches/`, `openfire/*-patches/`) are under their Apache
  License 2.0;
- the patch to a Prosody community module (`prosody/patches/`) is under
  that module's MIT licence.

Third-party software the images fetch and run keeps its own licence:
ejabberd (GPL-2.0-or-later), Prosody and its community modules (MIT),
Openfire and Ignite Realtime's plugins (Apache-2.0), eturnal, PostgreSQL,
lego, and the parts' own images.

Our ejabberd modules are loaded into ejabberd, which is under the GPL: the
MIT License is compatible with it, so they may be combined and distributed
together, and the combination, such as the image, is then distributed
under the GPL's terms. The `.deb` of each module carries its licence in
`/usr/share/doc/<package>/copyright`.

## Tests

```sh
make test               # the modules' eunit suites (≥ 99 % lines covered), in the image build
make test-login         # live: FAST tokens, the password rule, upload, proxy, components
make test-tls-sync      # tls-sync.sh on the certificate layouts a server keeps
make test-guests        # live: anonymous logins with MUX=1, proof of work, fence, rate, sweep; ~1 min
make test-acme          # live: the compose deployment with CERTS=acme against step-ca; ~2 min
make test-push          # live: a push end to end on the compose deployment
make test-probe         # live: does an account exist? what a component learns by asking, and what that stores or wakes; ~5 min
make test-push-ways     # live: every kind of push registration side by side, mod_push alone and with mod_apush, over restarts; ~9 min
make test-push-mux      # live: who is rung by a group room's messages and mentions, encrypted ones too; ~5 min
make test-ejabberd-apush DEBS=DIR  # live: our module's .deb on ProcessOne's server, pushing through another server's apushd; ~3 min
make test-push-dead     # live: pushes to phones gone quiet, and to an apushd away; ~5 min
make test-push-public   # live: other servers' accounts pushed through push.<domain> (also a rig); ~10 min; apushd 0.5 on
make test-prosody-apush # live: prosody/mod_apush on a Prosody 13 beside mod_cloud_notify, through push.<domain>; ~4 min
make test-prosody-mux   # live: MUX inside a Prosody deployment, beside its own rooms (ROOMS_AS=side) or as them (ROOMS_AS=rooms); IMAGE= a Prosody image
make test-prosody-combos # live: Prosody by combination of push modules (PUSH=both|cloud_notify|none) and of ours (OURS=); tests/prosody-probe.sh measures the account probe on what it leaves up
make test-ejabberd      # live: a deployment on ejabberd as make env writes it, used as a person uses it; SETTINGS="MUX=1 TACKYGRAM=1" and the like for the parts
make test-fail2ban      # live: the limit on failed logins from both sides: a private address is never shut out, another is after 20 wrong passwords, for ten minutes (it waits them once; WAIT=0 skips), and nobody with a cluster's setting; 12 of 12
make test-switch        # live: the parts turned on one at a time, all together, off and on again, on a deployment with a person's data in it; SERVER= for the other servers (ejabberd and Prosody: 43 of 43 each)
make test-update        # live: a running deployment on an older image (OLD_IMAGE=) takes the new one by make env and make up
make test-move-01       # live: a 0.1.1 deployment (OLD_IMAGE= its image) with a person's data moved to this line by the steps of "Moving a 0.1.x deployment", and the way back, its commands read out of this file and run in one shell
make test-ejabberd-deb  # live: ProcessOne's 26.12-1 package as a person uses it, alone or with our .debs (PACKAGES="mod-apush", "all")
make test-prosody-modules # live: make modules SERVER=prosody on a clean Debian 13, used, Prosody upgraded under it, removed; ~4 min
make test-prosody       # live: a deployment with SERVER=prosody, all it does, CERTS=acme, MUX and the Telegram gateway; ~6 min
make test-offline       # live: an archived message never bounced as "queue full"; ~30 s
make test-ping          # live: a mute client offline, or held for resumption, in time; ~4 min
make test-client-access # live: XEP-0494, a user's clients listed and revoked
make test-admin-name    # live: no client registers admin or another role's name; ejabberdctl does; ~1 min
make test-tombstones    # live: a deleted username refused, freed by hand, expired
make test-account-quota # live: the account quota: PEP to the byte, the archive trimmed
make test-archive-partition # the archive partitioned: migration under a writer, plans, rollback, the image on it; ~5 min
make test-admin-api     # live: the admin API takes the admin's OAuth token alone; ~30 s
make test-module-deb    # the module .debs and the patch package beside ProcessOne's 26.12-1 .deb
make test-deb-upgrade FROM_DEBS=DIR  # a 26.09 .deb server with DIR's packages and data in PostgreSQL, upgraded and rolled back
make test-matrix        # live: Matrix federation with a Synapse, both ways
make test-matrix-deb    # the Matrix gateway's .deb on ProcessOne's release
make test-megolm        # live: MUX channels in Megolm mode with libtacky's device
make test-compat        # state directories made by master's make env go on: same files, modes, bytes; no image needed
make test-matrix-off     # dry: MATRIX_GW=1 is refused, a deployment that had it on goes on without it, its key kept
make test-check         # make check against a stand-in resolver and ports; no image needed
make test-component     # a part added as a directory and nothing else; no image needed
make test-domains       # MORE_DOMAINS: make env, the zones, the refusals; LIVE=1 brings two domains up on ejabberd; no image needed dry
make test-rooms         # ROOMS=mux: make env, dns, show and the refusals; SERVER=prosody for Prosody; LIVE=1 brings it up; no image needed dry
make test-parts         # live: ejabberd with the Telegram gateway and MUX together, both connected; ~2 min
make test-federation    # live: FEDERATION on, a list, off, against two other servers; SERVER=prosody for Prosody; ~4 min
make test-deltagram     # make env and make dns DELTAGRAM=1, compose config; no image needed
make test-mux           # make env and make dns MUX=1, compose config; no image needed
```

Each script's header in tests/ lists what it checks and its knobs (KEEP=1,
FROM_DEBS, MATRIX_ONLY, ...). `tests/xmpp-client.py` is the live tests'
client, written with Python's standard library only.
