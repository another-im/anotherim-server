# anotherim-server

The XMPP server for the AnotherIM clients: ejabberd (upstream's master at
a pinned commit, with the patches it lacks; production's own runs
ProcessOne's 26.09 .deb with our packages) with the modules of ours and one
configuration for every deployment, run by compose (Docker or Podman) with the push daemon
[apushd](https://dev.another.im/another-im/apushd) beside it and, if you
like, the Telegram gateway
[tackygram](https://dev.another.im/another-im/tackygram), the Delta Chat
gateway [deltagram](https://dev.another.im/another-im/deltagram), the
people directory, the group rooms of
[MUX](https://dev.another.im/another-im/mux) and a UnifiedPush gateway
for Conversations-style distributors (apushd's). The Makefile builds the
image and writes a deployment's environment and DNS zone.

```
anotherim-server/
  Makefile                 image, publish, tests, env, dns, certs-selfsigned, up/down/logs/status
  compose.yaml             ejabberd and apushd
  compose.acme.yaml        port 80 for ejabberd's own Let's Encrypt, when CERTS=acme
  compose.tackygram.yaml   the Telegram gateway beside them, when TACKYGRAM=1
  compose.deltagram.yaml   the Delta Chat gateway beside them and port 25, when DELTAGRAM=1
  compose.directory.yaml   the people directory beside them, when DIRECTORY=1
  compose.mux.yaml        the group rooms (MUX) beside them, when MUX=1
  compose.up-gateway.yaml  apushd's UnifiedPush gateway: its endpoint's port, its volume, when UP_GATEWAY=1
  docs/up-gateway.md       the UnifiedPush gateway: protocol, endpoints, rollout, a client note
  directory/               the people directory: its component (Tcl on libtacky's component API),
                           protocol (docs/directory-0.md), suites and image (libtacky's tackyd
                           built from its source, the component appended)
  env.sh                   make env: every file of a deployment, from its settings
  ejabberd/
    Dockerfile             the image: ejabberd master at a pinned commit, built from source with
                           patches-master/, on Debian trixie; the modules compiled with the
                           release's erl, their tests run in the build
    deb.Dockerfile         the .debs' build (make module-deb): ProcessOne's 26.09-1 with patches/
    ejabberd.yml           the configuration, carried by the image
    build-modules.sh       compiles the modules and runs their tests
    test_runner.erl        runs the tests under cover; starts the ejabberd they test on
    modules/
      mod_apush/           what a device is woken for, sealed to its key (a mod_push plugin)
      mod_pep_quota/       a byte quota on each account's PEP: a publish past it refused, nothing evicted
      mod_component_iq/    a component's iqs to pubsub and upload not dropped by mod_privilege
      mod_schedule/        a message held and sent later as the user (https://ns.another.im/schedule/0)
      mod_client_access/   XEP-0494: a user's sessions, FAST tokens and push registrations, listed and revoked
      mod_guests/          anonymous sessions (the rooms' guests): the fence, proof of work, rate, cap, sweep
      mod_tombstones/      a deleted account's username never registered again
      mod_asip/            the XMPP-to-SIP phone gateway (numbers as <number>@sip.<domain>, the PBX
                           registered as its SIP peer); upstream.patch, mod_sip's fixes offered to ProcessOne
    patches/               changes to ejabberd 26.09's own source, for the .debs (see "Patched ejabberd")
    patches-master/        those master does not have yet, for the image (see "Patched ejabberd")
  tests/                   live tests of the image and their client
  state/<domain>/          a deployment's settings, secrets, zone and certificate (not in git)
```

## What the server does

| | |
|---|---|
| **registration** | In band (XEP-0077) behind a proof of work: an XEP-0158 SHA-256 hashcash, `captcha_pow` with `mod_register`. Invitations (XEP-0401, XEP-0445) register without one. One registration per IP per `REGISTRATION_TIMEOUT`. The username of a deleted account is never registered again (`mod_tombstones`, see "Deleted accounts" below). |
| **room joins** | A room its owner made CAPTCHA-protected challenges a newcomer with the same XEP-0158 proof of work (`captcha_pow`), which the client solves by itself, or, for a client that cannot, a web browser on the challenge's page (`/captcha` on 5443, linked from the challenge); the release needs patches of ours for it (see "Patched ejabberd"). |
| **login** | SASL2 (XEP-0388) with Bind 2 and FAST tokens (XEP-0484); SCRAM-SHA-256 and -512, with channel binding, are the only password mechanisms, and passwords are stored only as those hashes. See "Login" below. |
| **push** | XEP-0357 by `mod_push`, with `mod_apush` deciding each push to another.im's apps (other clients' registrations, such as Conversations' or Monal's, are `mod_push`'s alone): an incoming message or call only, the summary sealed to the device's key and naming the contact or room as the user's roster and bookmarks do; muted chats, mentions-only rooms and a grace period while the user is active elsewhere are held. A room's message that mentions the user (the nick, a XEP-0372 reference, or a XEP-0513 mention by occupant id, JID or `#channel`) is flagged `mention` in the summary and is never held by the window; a message sent quietly (`https://ns.another.im/silent/0`) is flagged `silent`, pushed all the same. A burst in one chat is one push at once and, after a 20-second window, one with the latest count. A chat read or answered on one device sends the others whose app is frozen or killed, and that asked for it (the Android app), a silent read push, so that the chat's notice goes (`read_push`). A call answered or declined on one device, or given up by the caller, sends the other devices it rang a `callend` push, so that they stop ringing. The App Server is [apushd](https://dev.another.im/another-im/apushd). Details: `ejabberd/modules/mod_apush/README.md`. |
| **scheduled messages** | `mod_schedule` (`https://ns.another.im/schedule/0`): a user's message held in Mnesia (replicated over a cluster, and sent once by whichever node claims it; SQL with `db_type: sql`) and sent at its time as the user's bare JID, into their archive and their devices' carbons; listed, changed, cancelled or sent now from any device, every change told to all of them. A year ahead, 100 per chat, 500 per account at most. The Telegram gateway's contacts are scheduled in Telegram itself (a submit for one is redirected there). Details: `ejabberd/modules/mod_schedule/README.md`. |
| **sessions** | `mod_client_access`, XEP-0494 Client Access Management (`urn:xmpp:cam:0`, 0.1.0) for the user's own account: the live sessions (device and software as the SASL2 user agent named them, address, resource, since when), sessions waiting for XEP-0198 resumption, clients holding a FAST token and push registrations, each a client with first and last seen; revoking one deletes its tokens and push registrations and ends its sessions (a hibernated one not resumable), so only the password lets it back. A client not connected is remembered 30 days, its address not kept. Details: `ejabberd/modules/mod_client_access/README.md`. |
| **uploads** | XEP-0363 on `upload.<domain>` by the release's own `mod_http_upload`, the files in the `uploads` volume, behind the operator's TLS proxy. See "Uploads" below. |
| **PEP quota** | Everything an account keeps in its PEP (XEP-0163: the sync store, shared items, bookmarks, OMEMO, the avatar…) within 10 MiB (`mod_pep_quota`): a publish past it is refused with `<resource-constraint/>`, nothing is evicted. Details: `ejabberd/modules/mod_pep_quota/README.md`. |
| **Telegram** | Optional: the gateway [tackygram](https://dev.another.im/another-im/tackygram) as the component `telegram.<domain>`, with the XEP-0356 privileges `mod_privilege` grants that name alone. See "Telegram" below. |
| **Delta Chat** | Optional: the gateway [deltagram](https://dev.another.im/another-im/deltagram) as `delta.<domain>` and the domain's mail server on port 25, so every user is reachable at their JID from Delta Chat. See "Delta Chat" below. |
| **sticker packs** | A catalogue of public XEP-0449 packs on `pubsub.<domain>`, published by the admin (libtacky's `tackyd stickers publish`) and by the Telegram gateway (sets its users import). See "Sticker packs" below. |
| **people directory** | Optional: `people.<domain>`, a component that finds a person by name, phone number or personal code among the users who listed themselves, and an imported registry. See "People directory" below. |
| **group rooms (MUX)** | Optional: the component [MUX](https://dev.another.im/another-im/mux) as `mux.<domain>`: rooms of text, voice and feed channels with members, roles and invite links, open to the users of every server over federation; any MUC client joins a text channel as an XEP-0045 room. See "Group rooms (MUX)" below. |
| **guests** | With the group rooms: anonymous logins (SASL ANONYMOUS, RFC 4505) on the domain itself, for whoever opens a room's link without an account, after a proof of work, at most 20 an address a minute and 1000 at once. A guest is a random user for one session that writes only to itself, the domain and the rooms (`mod_guests`), and everything ejabberd kept for it goes when it leaves, or at the next start after a crash. See "Guests" below. |
| **file transfer** | A SOCKS5 bytestreams proxy (XEP-0065, `mod_proxy65`) as `proxy.<domain>` on port 7777, for the local users: the relay a Jingle file transfer's SOCKS5 transport (XEP-0260) falls back on when the two peers cannot connect to each other. It names the server's public `IP` as its streamhost; each transfer is held to 2 MiB/s (the admin's not), a user to ten at once. |
| **phone calls** | Off unless configured: `mod_asip`, the XMPP-to-SIP gateway inside ejabberd. Users call phone numbers as `<number>@sip.<domain>` from any Jingle client and the PBX (FreeSWITCH) calls them, every device ringing; the PBX registers with ejabberd's own registrar as `pbx@<domain>` with the module's `peer_password` (no XMPP account), and the calls both ways go down that connection. Media runs between the device and the PBX. It replaces the release's `mod_sip`, which stays unloaded. The listener and module blocks are in `ejabberd.yml`, commented out. Details: `ejabberd/modules/mod_asip/README.md`. |
| **calls** | STUN and TURN on 3478 (udp and tcp, relay ports 49160-49199 udp); `mod_stun_disco` (XEP-0215) gives every client temporary TURN credentials. |
| **the rest** | Message archive (MAM) in SQLite, MUC on `conference.<domain>`, PEP and bookmarks, carbons, avatars, blocking, stream management, client state, server pings (XEP-0199: a client silent for two minutes is pinged and, unanswered in 32 seconds, disconnected; one with stream management is asked for an acknowledgement instead, given 15 seconds, and its session then held for resumption, five minutes, or `mod_push_keepalive`'s 24 hours with push enabled), vCard, the WebSocket and host-meta on 5443, the admin API on the loopback's 5280. |

Everything but the archive is in mnesia. Past a few thousand users the
archive moves to PostgreSQL: `sql_type: pgsql` and its connection options.

### Namespaces

another.im's own XMPP namespaces are `https://ns.another.im/<name>/<n>`
(libtacky 1.3 on), and only these: every module, the Matrix gateway, the
people directory and apushd read, advertise, answer and send them alone.

**Removed:** the first names, `urn:tacky:<name>:<n>`, deprecated since
2026-11-21, are no longer read, advertised, answered or sent
(`mod_matrix_gw_ns`, which renamed them at the gateway's edge, is gone).
Clients on libtacky 1.2.x / app 0.8.x (and the Swift app before its move)
lose, on this server: push hints, quiet and sealed-signal handling and poll
and live-location kinds in `mod_apush`, scheduled messages
(`mod_schedule`), the extension elements of `mod_client_access`, the
Matrix gateway's MatrixRTC iq, the people directory's listing iq, and
apushd's Web Push key, FCM module and register command. apushd's register
secret keeps its HMAC label `urn:tacky:push:register:0`: a crypto label,
part of the secret's format, never on the wire.

## Running a server

```sh
make env  DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme
make dns  DOMAIN=chat.example.org IP=203.0.113.7 IP6=2001:db8::7
make up   DOMAIN=chat.example.org
make status DOMAIN=chat.example.org     # also: make logs, make down
```

`make env` writes everything a deployment is into `state/<domain>/`. `make
up` runs compose on it:

```sh
docker compose --env-file state/chat.example.org/compose.env up -d    # or podman compose
```

That is all `make up` does, but for asking for the certificate once with
`CERTS=acme` (below), so compose can be used the same way by hand.
`IP` is the server's public IPv4 address: the TURN relay's, and the zone's.

### Images

| image | from | default |
|---|---|---|
| the server | `make image` here | `dev.another.im/another-im/anotherim-server:latest` |
| apushd | its own repository (`make image` there; with `UP_GATEWAY=1` a build with the UnifiedPush gateway, its `feat/up-gateway` and later) | `dev.another.im/another-im/apushd:latest` |
| tackygram, with `TACKYGRAM=1` | its own repository (`make image` there) | `dev.another.im/another-im/tackygram:latest` |
| deltagram, with `DELTAGRAM=1` | its own repository (`make image` there) | `dev.another.im/another-im/deltagram:latest` |
| the people directory, with `DIRECTORY=1` | `make directory-image` here | `dev.another.im/another-im/people-directory:latest` |
| MUX, with `MUX=1` | its own repository (`make image` there) | `dev.another.im/another-im/mux:latest` |

They are on the registry at dev.another.im: `make publish` pushes each from
its own repository (the directory's is `make directory-publish` here),
after you log in to dev.another.im. A server pulls what it does not have.
Other names are `IMAGE=`, `APUSHD_IMAGE=`, `TACKYGRAM_IMAGE=`,
`DELTAGRAM_IMAGE=`, `DIRECTORY_IMAGE=` and `MUX_IMAGE=` at `make env`.

### Certificate

Two ways, chosen at `make env`:

- **`CERTS=files`, the default.** Put PEM files in `state/<domain>/certs/`:
  your own certificate (a wildcard one is fine) with its chain and key, in
  one file or several (certbot's `fullchain.pem` and `privkey.pem` as they
  are), readable by everyone (0644), since ejabberd runs as uid 9000. With
  `TACKYGRAM=1` one of them must name `<domain>` itself, not only
  `*.<domain>`: the gateway's links are on `https://<domain>:5444`. With
  `PUBLIC_PUSH=1` one must name `push.<domain>` (a `*.<domain>` one does),
  with `MUX=1` `mux.<domain>` the same way. For a trial, `make
  certs-selfsigned DOMAIN=...` makes one.
- **`CERTS=acme`.** ejabberd gets a Let's Encrypt certificate itself, for
  the domain and `conference.<domain>` (and `push.<domain>` with
  `PUBLIC_PUSH=1`, `mux.<domain>` with `MUX=1`, `up.<domain>` with
  `UP_GATEWAY_OPEN=1`), over HTTP-01 on port 80, which then has to reach this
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

`ejabberd/ejabberd.yml` is the same everywhere. A deployment is ejabberd's
`EJABBERD_MACRO_<NAME>` variables in two files the container gets:

- `settings.env`, rewritten by every `make env`:

  | variable | | default |
  |---|---|---|
  | `DOMAIN` | the XMPP domain | required |
  | `IP` | the server's public IPv4 address: the TURN relay's, and the streamhost the bytestreams proxy names | required |
  | `POW_DIFFICULTY` | hashcash hex digits; 6 is a few seconds for a client | 6 |
  | `REGISTRATION_TIMEOUT` | seconds between registrations per IP, or `infinity` | 600 |
  | `UPLOAD_URL` | where a slot's PUT and GET URLs point: the TLS proxy to the upload listener ("Uploads") | `https://upload.<domain>/files/` |
  | `ACME_URL` | the ACME directory, with `CERTS=acme` | Let's Encrypt's |
  | `AUTH_METHOD` | not a setting: `[mnesia, anonymous]` with `MUX=1` (Guests, below), else `mnesia` | |
  | `GUEST_SERVICES` | not a setting: where a guest may write, `[conference.<domain>]`, and `mux.<domain>` with `MUX=1` | |
  | `ANONYMOUS_POW` | the guests' proof of work in hex digits, `auto` (`POW_DIFFICULTY`'s) or 0 for none | auto |
  | `MATRIX_GW` | `1` turns the Matrix gateway on: the image then runs `ejabberd/matrix-gw.yml` (`ejabberd.yml` plus `mod_matrix_gw` and its 8448 listener) and `compose.matrix-gw.yaml` publishes 8448; `mod_megolm` is on either way | off |

- `secrets.env` (0600), made once with the component and STUN secrets.
- `compose.env`, compose's own variables: the project's name, the compose
  files, the domain, the images and `UPLOAD_PORT` (the upload listener on
  the host's loopback, 5445 unless given).

Beside them are `apushd/` (Push, below) and, with `TACKYGRAM=1`,
`tackygram/` (Telegram, below), with `DELTAGRAM=1` `deltagram/` (Delta
Chat, below), with `DIRECTORY=1` `directory/` (People directory, below), with `MUX=1`
`mux/` (Group rooms, below). All of it is written by `env.sh`, which
`make env` runs and whose header lists every file and setting. It checks
what it is given before it writes anything, so a refused `make env`
changes nothing, and running it again keeps the secrets and keys.

In the configuration the domain is the macro `XMPP_DOMAIN` where a whole
value is the domain, and the keyword `@DOMAIN@` inside module options. A
listener's `hosts` takes neither, so the component listener on 5347
accepts its secret for any component name. It listens on 127.0.0.1 only,
and that is this deployment's choice: everything that can reach the port
runs in ejabberd's own network namespace. The group rooms (MUX), the one
component that parses what every other server's users send, get a
listener of their own on 127.0.0.1:5348 in the stricter form: a `hosts:`
map naming `mux.<domain>` alone with a secret of its own (the macro
`MUX_COMPONENT`, which `make env` writes into `secrets.env` once, the
whole map as its value), so its secret opens no other name and the
others' secret is not in its env. A listener with `hosts` accepts no name
outside it. The other components still share the one secret on 5347.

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
- with `UP_GATEWAY=1` (given, or in `compose.env`), A (and AAAA) for `up`,
  the endpoints' host, and with `UP_GATEWAY_OPEN=1` its servers' SRV too;
- A (and AAAA) for `upload`, the TLS proxy's host for the uploads, unless
  `UPLOAD_URL` names another.

Matrix federation (`MATRIX_GW=1`) needs no record of its own: other homeservers reach the
gateway at `<domain>:8448`, the Matrix default (a deployment that cannot
open 8448 on the domain delegates with `/.well-known/matrix/server`
instead, ejabberd/modules/mod_matrix_gw/README.md).

`proxy.<domain>`, the bytestreams
proxy, needs no record: a client asks it over XMPP, and its answer gives
the server's `IP` and port 7777, which the client connects to by address.
`make dns` lists it as a comment, A/AAAA records to add only if you like
the name to resolve.

### Ports

Published on the host:

- 5222 and 5223 for clients (STARTTLS and direct TLS);
- 5269 for other servers;
- 5443 for the WebSocket, the `.well-known` documents and `/files`
  (the uploads, for a deployment without a TLS proxy);
- 5445 on the host's loopback alone (`UPLOAD_PORT`), the uploads over
  plain HTTP, for the TLS proxy that is `https://upload.<domain>` (see
  "Uploads");
- 8448 for Matrix federation with `MATRIX_GW=1` (the Matrix gateway, our
  fork of `mod_matrix_gw`: ejabberd/modules/mod_matrix_gw/README.md);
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
  (see "Group rooms (MUX)");
- with `UP_GATEWAY=1`, 8091 on the host's loopback alone
  (`UP_GATEWAY_PORT`), the UnifiedPush endpoints, for the TLS proxy that
  is `https://up.<domain>` (see "UnifiedPush gateway").

The component port 5347 and the admin API on 5280 stay inside the container.
A reverse proxy on 443 is the deployment's choice.

The published ports must reach the containers with each client's own
address: ejabberd's per-address limits (mod_fail2ban, the shapers) and
the Telegram gateway's (its rate limit and its places for streams) key on
it. A port forwarder that relays connections in user space shows every
client as one internal address, and those limits then act on all users
together: one user's failed logins lock everyone out, one video seek
slows every user's files. Rootless Podman relays a compose network's
published ports so (rootlessport), and Docker's userland proxy does for
IPv6 clients of an IPv4-only network; rootful Podman and Docker forward
IPv4 in the kernel and keep the address. Check it once: ejabberd's log
line for a login names the client's address, not a private one.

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
with no secret, or a wrong one, is refused `forbidden` (the server then
drops the registration), past 600 a minute per server `wait`.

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

### UnifiedPush gateway

`make env ... UP_GATEWAY=1` adds a UnifiedPush gateway over XMPP, as
Conversations has `up.conversations.im`: Conversations, Monocles and
Cheogram can be the phone's UnifiedPush distributor, and with the
gateway's name as their UnifiedPush push server (`up.<domain>`) they register each app there
over XMPP and hand the app an `https://up.<domain>/push/<token>` endpoint.
The app's server POSTs its pushes there; the gateway sends each on as an
iq to the account's client, whose open connection wakes the app. Off by
default. apushd is the gateway (its README, "UnifiedPush gateway"): its
second component, `up.<domain>`, on the shared component secret, and an
HTTP endpoint in ejabberd's network namespace. `docs/up-gateway.md` has
the protocol and the details.

- **Your TLS proxy.** `compose.up-gateway.yaml` publishes the endpoint on
  the host's loopback alone, `127.0.0.1:8091` (`UP_GATEWAY_PORT` changes
  the host's side). Serve it as `https://up.<domain>` (`UP_GATEWAY_URL`
  names another URL), with the proxy's own certificate, for nginx:

  ```nginx
  server {
      listen 443 ssl;
      server_name up.chat.example.org;
      # ssl_certificate ...; ssl_certificate_key ...;  (certbot --nginx -d up.chat.example.org)
      location /push/ {
          proxy_pass http://127.0.0.1:8091;
          proxy_http_version 1.1;
          proxy_set_header Connection "";
          client_max_body_size 8k;
          proxy_read_timeout 30s;
          access_log off;   # the token is in the path
      }
  }
  ```

  `make dns` lists `up`'s A record. With `CERTS=acme` port 80 is
  ejabberd's: get the proxy's certificate by DNS-01, or use a
  `*.<domain>` one.
- **Whose accounts.** This server's alone by default. `UP_GATEWAY_OPEN=1`
  lets other servers' accounts register too, over federation (`make dns`
  then lists `up`'s servers' SRV, the certificate must name `up.<domain>`,
  and with `CERTS=acme` `make up` asks for it); `UP_GATEWAY_DENY="a.example
  b.example"` refuses those servers and their subdomains;
  `UP_GATEWAY_OPEN=0` closes it again. All are kept in `compose.env`.
- **Endpoints.** The token in the URL is the registration sealed with
  `apushd/up.key` (made once by `make env`): unguessable, bound to the
  account's full JID, the app and its instance, and naming nobody to the
  app's server; good for 7 days, renewed by the distributor. Nothing of a
  push is stored: `201` with `TTL: 0`, delivered or dropped; `410` once the
  distributor says the app is gone (unregistered), or expired; `404` not
  ours; `413` over 4096 bytes; `429` past 30 at once, then 12 a minute per
  endpoint. The revocations are the one thing kept, in the volume
  `apushd-up`. A new `up.key` voids every endpoint (the apps register
  again).
- **Logs.** An hourly `unified push` line of counts in apushd's log;
  domains at most, never an account, a token or a payload.

### Telegram

`make env ... TACKYGRAM=1 TG_API_ID=... TG_API_HASH=...` adds the gateway
(`compose.tackygram.yaml`); the API id and hash are an application's, from
https://my.telegram.org. Like `CERTS=acme`, `TACKYGRAM=1` is given at
every `make env`, since compose.env is rewritten; the API id and hash are
kept from the first time. The gateway runs in ejabberd's network namespace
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
(processone/ejabberd#4472); `mod_component_iq`, ours, lets those
that wrap no privileged iq go as they are. The patched ejabberd here
(`ejabberd/patches/ejabberd-mod-privilege.patch`, our
processone/ejabberd#4651) lets them through itself, so `mod_component_iq`
is redundant beside it and changes nothing; it stays loaded, and the
`ejabberd-mod-component-iq` package installed, until production has the
patch package with #4651, after which both can be removed. It may also
create and publish on `pubsub.<domain>`, where its users import Telegram
sticker sets into the sticker catalogue (see "Sticker packs"). Users of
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
loopback listener off (`TACKYGRAM_HTTP_LISTEN=off`): ejabberd, apushd and
the people directory share its network namespace, and that listener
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
group rooms' voice on 50000-50200 and 3479. A deployment made before
2026-11-27 keeps the old default, 50000-50099, in its gateway's env; with
`MUX=1` it gives `make env ... TACKYGRAM_CALL_PORTS=50300-50399` once (and
opens that range in the firewall instead).

Open that UDP range in the firewall to wherever the users' clients are,
beside 3478 and the TURN relay's 49160-49199, which serve the clients
that cannot reach it directly. A call takes a port or two, so the range
bounds the calls at once. The Telegram side of a call goes out to
Telegram over UDP and needs nothing opened. The range and the STUN server
are kept from one `make env` to the next; `compose.env` gets the range for
the ports.

`state/<domain>/tackygram/` holds `env` (the gateway's domain, the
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
COMPOSE_FILE=compose.yaml:compose.tackygram.yaml:fake.yaml \
    docker compose --env-file state/<domain>/compose.env up -d
```

The fake account links by QR code or by phone `+15550000000` with code
`12345`, and its contact `@alice` answers every message with an echo.

### Delta Chat

`make env ... DELTAGRAM=1` adds the Delta Chat gateway
(`compose.deltagram.yaml`): every user of the domain is a Delta Chat
(chatmail) address at their own JID, `ann@chat.example.org`, and their
mail contacts are `bob\40example.org@delta.<domain>` in their roster.
The OpenPGP keys are on the users' devices (the app publishes the public
key in PEP); the gateway carries their encrypted mail and never reads it.
It holds two keys of its own: the domain's DKIM key and the master key its
queue and the users' settings are sealed under.

1. `make env ... DELTAGRAM=1`, at every `make env` like `TACKYGRAM=1`. The
   first one makes both keys with the gateway's image.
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

### People directory

`make env ... DIRECTORY=1 DIRECTORY_COUNTRY_CODE=372` adds the people
directory (`compose.directory.yaml`), `people-directory` (`directory/`) as the
component `people.<domain>` in ejabberd's network namespace, on the
loopback component port with the component secret. ejabberd lists it among
the domain's disco items while it is connected; a client finds it there as
a `directory`/`user` service with `jabber:iq:search`. Like `TACKYGRAM=1`,
`DIRECTORY=1` is given at every `make env`; `env.sh` writes
`state/<domain>/directory/env` (0600), and each setting below is the one
given, else the one written last time, else the directory's default:

| setting | | default |
|---|---|---|
| `DIRECTORY_COUNTRY_CODE` | the country of a phone number written without one, 1-3 digits | none: such a number is taken as international |
| `DIRECTORY_LOCAL_ONLY` | `1`: only this server's users may search; `0`: users of every federated server too | `1` |
| `DIRECTORY_SELF_PHONE` | `1`: a user may list a phone number of their own; `0`: only the one the registry gave them | `1` |
| `DIRECTORY_SELF_CODE` | the same for the personal code | `1` |

- **Search** (XEP-0055, a data form): `name` (each word starts a word of
  the listed name, case aside; the longest word at least two letters),
  `phone` (exact, after normalising to digits, no `+`; a number written
  without a country code is taken in `DIRECTORY_COUNTRY_CODE`, so `+372
  5123 4567`, `37251234567` and `5123 4567` are one number), `code` (the
  personal code, exact). The answer gives the address and the name, never
  the phone or the code; 30 rows at most, nothing for an empty query.
  Searches are limited per minute to 30 per user, 90 per server and 300 in
  all, beyond which the answer is `resource-constraint`; other limits are
  the program's options, given as the service's command in a compose
  override (`command: [run, -rate, "60", -domain-rate, "300"]`).
- **Opt-in.** Nobody is listed until they list themselves: an iq
  `<listing xmlns='https://ns.another.im/directory/0'>` with `<name/>`,
  `<phone/>` and `<code/>` (what is left out is not listed), or the
  ad-hoc command `list`
  on `people.<domain>`; `<unlist/>` or the command `unlist` removes the
  entry. Only users of this domain list, and only themselves. A personal
  code or a registry's phone number someone else holds is refused. A
  self-listed phone or code is a claim nobody checked; with a registry,
  `DIRECTORY_SELF_PHONE=0` and `DIRECTORY_SELF_CODE=0` take both from it
  alone.
- **A registry.** For a provisioned population (the state-messenger case),
  load a CSV of `jid,name,phone,code` into the running directory:

  ```sh
  make directory-import DOMAIN=chat.example.org CSV=registry.csv
  ```

  The rows are provisioned: their owners cannot change or remove the name,
  the code or a phone the registry gave, but may add a phone where it gave
  none. One bad line fails the whole import, every bad line named.

The store is the compose volume `directory`, a plain SQLite file
(`people.db`): names, phone numbers and personal codes are **not
encrypted at rest**, so treat the volume as the server's own data. The
directory logs counts only, never what was searched or listed.
`directory/docs/directory-0.md` is the protocol in full, the single
source of truth (libtacky keeps only the client's side), and
`directory/README.md` the program, its options and the personal-code
lookup (`people-directory broker`).

The directory is a Tcl component on libtacky's public component API
(`tacky::xmpp::component`); until libtacky 1.3 it was libtacky's own
`tackyd directory`. `make directory-image` (`directory/Dockerfile`) builds
libtacky's `tackyd` from its source at `LIBTACKY_REF`, with no media
backend, appends `directory/component/` to it as the program
`people-directory`, and puts it on Debian's slim base. `LIBTACKY_REF=`
and `LIBTACKY_GIT=` (another clone) at `make directory-image` build
another libtacky. `make directory-test` runs its suites in libtacky's
build image against a built libtacky checkout (`LIBTACKY`, default
`../libtacky`).

### Group rooms (MUX)

`make env ... MUX=1` adds [MUX](https://dev.another.im/another-im/mux)
(`compose.mux.yaml`) as the component `mux.<domain>`, in ejabberd's
network namespace on the loopback, on a component listener of its own
(5348) with a secret of its own. A room there holds text, voice and feed channels, members, roles
(hats) and invite links; each text channel is an ordinary XEP-0045 room to
any MUC client, and the room's own JID is its first one. ejabberd needs no
module for it and grants it no privilege. Its store is the compose volume
`mux`, SQLite, not encrypted at rest.

1. The image, `dev.another.im/another-im/mux:0.2` (`MUX_IMAGE`, pinned by
   tag in the Makefile; another one: `MUX_IMAGE=`), which `make up` pulls.
   <!-- rename-mux:keep-begin -->
   0.1 is the first release under the name MUX; `muc2:0.0.2` was the last
   under the old one, and this overlay runs it too (below, "MUC2 is MUX").
   <!-- rename-mux:keep-end -->
2. `make env ... MUX=1`, at every `make env` like `TACKYGRAM=1`. It writes
   `state/<domain>/mux/env` (0600): `MUX_DOMAIN=mux.<domain>`,
   `MUX_SERVER=<domain>`, `MUX_PORT=5348` and its secret, the one
   `secrets.env`'s `MUX_COMPONENT` holds. `MUX=0`, or none, leaves it out.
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
override:

```yaml
services:
  mux:
    command: [-data, /var/lib/mux, -admins, admin@chat.example.org]
```

One instance runs; a second one (a standby, or beside a second ejabberd
node) only with the lease, as `compose.mux.yaml`'s header says: ejabberd
routes a component's name to every connection of it, so two connected at
once split the traffic. A clustered setup, two hosts as one server, is
designed on the branch `wip/cluster` (`docs/cluster.md`); nothing of it is
in a release yet.

<!-- rename-mux:keep-begin -->
**MUC2 is MUX** (2026-11-23; MUX's `docs/rename-mux.md`): the component,
its image and the namespaces were renamed, and so was everything here. For
one release `make env MUC2=1` is still read as `MUX=1`, with a warning;
the next `make env` of an existing deployment renames `secrets.env`'s
`MUC2_COMPONENT` line to `MUX_COMPONENT`, the secret kept, and writes
`state/<domain>/mux/env` with the old `MUC2_*` names beside the new ones
(the `muc2` images read those, the `mux` image reads them with a warning;
gone the next release). The component's domain moves with it, from
`muc2.<domain>` to `mux.<domain>`: a 0.0.2 deployment's rooms, which clients
know by their JIDs, are exported from the old store and imported with the
new domain as MUX's `docs/operations.md` ("From MUC2 0.0.2: the rename")
says, and the compose volume is `mux` now (the old `muc2` volume stays
until removed; mount it as `/var/lib/mux` in an override to keep its store,
whose `muc2.db` the component renames at its first start). Make `dns` and
the certificate name `mux.<domain>`; `muc2.<domain>` is no longer served.
<!-- rename-mux:keep-end -->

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
    --env-file /etc/mux/env -v mux:/var/lib/mux dev.another.im/another-im/mux:0.1 \
    -data /var/lib/mux -public-ip <the host's address> -turn off -voice-turn-udp 3479
```

(or MUX's Podman quadlet, `deploy/mux.container`, which says the same and
holds the box's options; its ports, the TLS proxy for `sfu.<domain>` and
`-tls-cert`/`-tls-key` for TURN over TLS are the operator's there, and
`-turn off` only where ejabberd's own TURN is on 3478; with the host's
network LiveKit's 127.0.0.1:7880 is already the host's, so no
`-voice-bind` and no relay)

with `/etc/mux/env` (0600) holding `MUX_DOMAIN=mux.<domain>`,
`MUX_SERVER=<domain>` and `COMPONENT_SECRET=` (`MUX_PORT=` when the
listener is not on 5347). The component listens on nothing, so the host's
network opens no port. ejabberd's `ejabberd.yml` there gets the component
listener on `127.0.0.1` if it has none, best in the stricter form with
`hosts:`, naming every component that connects:

```yaml
listen:
  -
    port: 5347
    ip: "127.0.0.1"
    module: ejabberd_service
    access: all
    global_routes: false
    hosts:
      mux.chat.example.org:
        password: "<mux's secret>"
      push.chat.example.org:
        password: "<apushd's secret>"
```

and the server's certificate (`certfiles`) names `mux.<domain>`, which
the zone points at the host (the A and SRV records `make dns MUX=1`
prints, for that domain). Pushes for MUX's rooms need the
`ejabberd-mod-apush` package of this release or later (`make module-deb`);
an older one pushes none of them. Nothing else in ejabberd changes.

Beyond that, Megolm channels (a channel whose room is a Matrix room the gateway hosts,
open to Matrix users) need the Matrix gateway to take `mux.<domain>` as
its Matrix user `@mux:<domain>`: the image's `mod_matrix_gw` (`MATRIX_GW=1`, `ejabberd/matrix-gw.yml`) has
`service_users: [{host: "mux.@DOMAIN@", user: mux, name: MUX}]`, and a
server on ProcessOne's package adds the same to its `mod_matrix_gw`
(ejabberd/modules/mod_matrix_gw/README.md, "Service users and service
rooms"). An account named `mux` is then refused by the gateway.

### Guests

With `MUX=1` the domain also takes anonymous logins: `make env` gives
ejabberd `auth_method: [mnesia, anonymous]` (the macro `AUTH_METHOD`) and
`ejabberd.yml` has `anonymous_protocol: sasl_anon`. Whoever opens a room's
link in the web app without an account joins as a guest (MUX's
`docs/guests.md`): a client offering SASL ANONYMOUS gets a random user on
the domain itself, `guest-<16 hex>@<domain>` (`guest-7fa598d93c1e04b2`),
for one session. No other host,
so no DNS record and no certificate name is added. The accounts log in,
register and are pushed as before.

- **SASL2 or SASL1.** A guest's stream names no user. The release offers
  SASL2 only to a stream whose `from` names one, and then accepts no
  identity but that user's, which an anonymous one never is; with
  `xmpp-sasl2-anonymous.patch` and `ejabberd-sasl2-anonymous.patch`
  (upstream's processone/xmpp#121 and processone/ejabberd#4671, Patched
  ejabberd, below) a stream that names no user is offered SASL2 with the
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
  `MUX=1`, `mux.<domain>` (`mux.<domain>` after the rename), their
  occupants included. Anything else gets `not-allowed`: another user of
  this or any server (no s2s connection is opened), the gateways
  (`telegram.`, `delta.`, the Matrix gateway's `matrix.`), the directory,
  push, upload, `pubsub.`; any presence subscription, any push enable and
  any scheduled message (`mod_schedule`, either namespace), wherever it
  goes. Of the bare domain a guest may ask (an iq get or set) only disco,
  ping, time, version, last activity, the server's vCard and a roster
  invitation (XEP-0401's `invite` command); everything else there is
  refused, so TURN and the external services (XEP-0215), an invitation
  that creates an account, in-band registration, the other ad-hoc
  commands and any module's iq that acts later or for the user (as
  `mod_schedule` would) stay the accounts'. A room can still relay what its rules allow
  (a mediated invitation where members may invite; MUX gives a guest
  none).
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
  cap counts this node's guests only.
- **Gone at logout.** When a guest's session ends, ejabberd removes
  everything it kept for it: roster, archive, PEP, private storage,
  vCard, push registrations, invitations, last activity. The release
  removes none of it (its anonymous backend does not recognise a SASL
  ANONYMOUS session as its own): `ejabberd-sasl-anonymous.patch` (Patched
  ejabberd, below) fixes that, and also stops a guest setting a password,
  which in the release turned it into an account with no registration.
  A guest whose connection drops is held for resumption five minutes
  (stream management's default): it cannot enable push, so never the 24
  hours a push-enabled session is held.
- **After a crash.** A guest whose server stops or crashes under it runs no
  logout: its rows stay, its user no longer exists. At start (once ejabberd
  has started) `mod_guests` removes them, as `ejabberdctl unregister
  <guest> <domain>` would for one: every user of a guest's name (starting
  with `guest-`, or the release's digits alone) that is neither an account
  nor connected, found in `mod_last`'s store (each
  session leaves a row there) and, on Mnesia, in the roster, private
  storage and vCard tables (`sweep: false` turns it off).
- **Not purged, anywhere.** What a guest left outside ejabberd stays: its
  rows in MUX's store (a guest is never a member there, but the archive
  keeps its messages), Matrix gateway rooms, a directory listing (the
  fence keeps a guest from the directory and the gateways now, but not
  what was made before), apushd's registrations.
- **Named by ejabberd, told apart by the session.** The image's ejabberd
  (upstream's master) names an anonymous user by digits alone (a random
  number and a counter) and has the ACL rule `anonymous_user: true`
  (processone/ejabberd#4670): the ACL `anonymous` is that rule, which
  matches a session by how it logged in and a JID by its user's live
  anonymous sessions. (ProcessOne's 26.09 has no such rule: a server on
  the .debs names its guests `guest-<16 hex>` with the patch package's
  option `anonymous_username` and matches them by name, below.)
- **No account of a guest's name.** An account named as a guest could be
  taken for one while that guest is connected, so none may be made: the
  access rule `register` (`- deny: guest_names`, 16 digits or more, then
  `- allow: all`), which `mod_register`'s `access` names, refuses it in
  band and through an invitation (both go through `mod_register`; the
  client gets `forbidden`); and `mod_guests` refuses it on every path,
  `ejabberdctl register` and the admin API included, on a host where
  anonymous logins are on (`check_register_user`: 16 digits or more, and
  with `anonymous_username` set, any name starting with its prefix).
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
   patch no guest's data is ever removed and the guests are named by
   digits; without `mod_guests` a guest reaches anyone.
2. In its `ejabberd.yml`, anonymous logins for the one domain only, under
   `host_config` (at the top level they would be every virtual host's),
   the host's own method kept, with `mod_guests`; the ACL and rules of
   this repository's `ejabberd.yml` for that host (search it for
   `anonymous`):

   ```yaml
   anonymous_username:         # global: the guests' names, guest-<16 hex>
     prefix: guest-
     hex: 16
   host_config:
     another.im:
       auth_method: [sql, anonymous]  # the method the host had (production: sql, on pgsql), then anonymous
       anonymous_protocol: sasl_anon
   append_host_config:
     another.im:
       modules:
         mod_guests:
           services: [conference.another.im, mux.another.im]
           anonymous_pow: auto        # captcha_pow's
           max_logins_per_ip: 20
           login_window: 60
           max_sessions: 1000
   acl:
     anonymous:
       user_regexp:
         - "^guest-[0-9a-f]+$"
         - "^[0-9]{16,}$"      # the release's guests, for one release
     guest_names:              # what no account may be named
       user_regexp:
         - "^guest-"
         - "^[0-9]{16,}$"
   access_rules:
     register:                 # global: harmless on a host without guests
       - deny: guest_names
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
   registered_users <domain> | grep -E '^(guest-|[0-9]{16,}$)'` prints
   nothing (such an account would get a guest's rights from the ACL; the
   sweep never touches an account).
4. After a restart that left guests behind, the log says "Removed N
   guests of <domain> that a stop or crash left behind".

### The admin

`admin@<domain>` is the admin. To create the account:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl register admin <domain> <password>
```

The admin API on the loopback's 5280 takes the admin's OAuth token alone
(no password, nothing for the address; the sidecars share that loopback):

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl oauth_issue_token admin <domain> 3600 ejabberd:admin
curl -H "Authorization: Bearer <token>" -d '{"host":"<domain>"}' http://127.0.0.1:5280/api/registered_users   # inside the container's network
```

No sidecar calls the API; ejabberdctl does the work. (The image's
ejabberd is master's, whose `oauth_issue_token` takes the user and the
host apart; on ProcessOne's 26.09 it is `oauth_issue_token
admin@<domain> 3600 ejabberd:admin`.)

### Deleted accounts

Whoever registered the username of a deleted account would inherit what
the name still owns elsewhere: the Telegram gateway's link (when the
account was deleted while the gateway was down), room affiliations,
entries in other people's rosters, bookmarks, OMEMO trust. So
`mod_tombstones` (ours, `ejabberd/modules/mod_tombstones`) keeps a
tombstone, in mnesia, for every account removed, by whatever path:
XEP-0077 `<remove/>` from a client, `ejabberdctl unregister`, the admin
API, `delete_old_users` (an `unregister` of a name that never existed
leaves one too). A registration of a tombstoned name is refused, by
whatever path:

| path | answer |
|---|---|
| in band (XEP-0077), as the apps register | `<conflict/>` "This username was used before and cannot be registered again", after the proof of work |
| in band with an invitation (XEP-0401, XEP-0445) | the same conflict; the invitation stays usable for another name |
| `ejabberdctl register`, the admin API's `register` | "Can't register user …: Not allowed" (ejabberd's own text; the log says it was a tombstone) |
| the web forms (an invitation's landing page on `/invite`) | "Not allowed" |

The admin lists the tombstones and frees a name by hand:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl list_tombstones <domain>
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl remove_tombstone <user> <domain>
```

A tombstone is kept forever; `expire` under `mod_tombstones` (e.g.
`365days`) would let names come back after that long. `db_type: sql`
keeps them in SQL instead (SQLite or PostgreSQL; with another `sql_type`
the module does not start). A server on ProcessOne's own .deb gets the
module as the package ejabberd-mod-tombstones (`make module-deb`); its
README has the one line to add under `modules:`. Accounts removed before
the module ran have no tombstone. A guest of the group rooms (an anonymous
user, removed at every logout and by `mod_guests`' sweep) leaves none:
`access: accounts` under `mod_tombstones` keeps tombstones for the accounts
alone.


## Login

Nobody types a JID and a password. (A guest of the group rooms types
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
loopback alone (`UPLOAD_PORT`), as the UnifiedPush gateway's 8091: your TLS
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

Two ejabberds, two sets of patches (2026-11-30):

- **The image** (`make image`, `ejabberd/Dockerfile`) is upstream's master
  at a pinned commit (`EJABBERD_COMMIT`: 8dabd0932 of 2026-11-29, which
  upstream's configure calls 26.09.179), built from its source (pinned by
  SHA-256) as upstream's own release (`make rel`, its Erlang/OTP 28 runtime
  included, in `/opt/ejabberd-26.09.179`), with the patches master does
  not have yet: `ejabberd/patches-master/`, in the order of its `series`,
  the `xmpp-*.patch` to the xmpp library the commit's rebar.lock pins
  (1f05bf01, checked). The build stage runs `ejabberd/patches/test/` on
  it, and upstream's own suites for what it took of ours
  (`muc_captcha_grace_tests`, `captcha_pow_tests`).
- **Production's .debs** (`make module-deb`, `ejabberd/deb.Dockerfile`)
  stay on ProcessOne's 26.09-1 and `ejabberd/patches/`, the 26.09 set
  described below.

A newer master: set `EJABBERD_COMMIT`, `EJABBERD_SRC_SHA256`,
`EJABBERD_VERSION` (`git describe --tags` there, `-g...` dropped, the
first `-` a dot) and `XMPP_COMMIT` in `ejabberd/Dockerfile`, and drop from
`ejabberd/patches-master/` what upstream has taken. Where each patch of
the 26.09 set stands on master 8dabd0932:

| 26.09 patch | on master |
|---|---|
| ejabberd-captcha-pow-challenges | upstream: #4669 (ed8909029, reworked) |
| ejabberd-muc-captcha-grace | upstream: #4659 (5d0dc669a, 715e21bc1, 950c9a8a8; a kick or ban also revokes the pass) |
| ejabberd-muc-captcha-subscribe | upstream: #4660 (c805c5c91), but for the solve noted for the grace period: patches-master's ejabberd-muc-captcha-subscribe-grace (the two PRs went in apart) |
| ejabberd-mod-privilege | upstream: #4651 (39e941c2a, 63e521f01, 8f7be78b9, the same) |
| ejabberd-sm-replaced-wait | patches-master (upstream branch fix/sm-resume-replaced-wait, no PR yet) |
| ejabberd-sasl-anonymous | upstream: #4667 (809fbe766), #4668 (a3f5d0600); `mod_last`'s part by hook order in `ejabberd_sm` |
| ejabberd-anonymous-username | not on master: upstream's `anonymous_user` ACL rule (#4670, 95111b78e) in the image's ejabberd.yml instead; its guests have upstream's names, digits alone |
| ejabberd-sasl2-anonymous | upstream: #4671 (93ab163ca, the same; and 2af76a482) |
| xmpp-anonymous-username | not on master (the option's half, as above) |
| xmpp-sasl2-anonymous | upstream: processone/xmpp#121 (a06129d, the same) |
| ejabberd-roster-probe | upstream: #4663 (af2dfeeb9: mod_caps keeps a contact's caps until we approve its subscription), the same problem fixed; #4674 closed for it |
| ejabberd-blocking-error | patches-master (the export list on master's `mod_blocking`) |
| ejabberd-blocked-not-archived | patches-master |
| ejabberd-muc-membersonly | patches-master (master's `set_role/5`, `#affiliation{}`) |
| ejabberd-captcha-pow-web | patches-master (upstream branch fix/captcha-pow-web, 19b21af3f, with its doc and eunit cases) |
| ejabberd-invite-preauth-captcha | patches-master (upstream branch fix/invite-preauth-captcha) |
| ejabberd-muc-captcha-kick | upstream: 715e21bc1 (the same) |
| ejabberd-muc-captcha-pass-bound | patches-master (master's `remove_online_user/3`, the muc_remove_online_user hook) |
| ejabberd-muc-captcha-retry | patches-master (the same; no PR yet) |
| ejabberd-pubsub-pep-from | upstream: a816495f8 (the same), in the pinned commit |
| ejabberd-pubsub-pep-last-items | upstream: c1119a136 (the same), after the pinned commit: patches-master too |

The rest of this section is the 26.09 set.

The release's `captcha_pow` (our processone/ejabberd#4594) reaches only the
registration form: a CAPTCHA-protected room's join challenge has only the
image, and with no `captcha_cmd`, as here, a room cannot be made
CAPTCHA-protected at all and anyone joins. `ejabberd/patches/ejabberd-captcha-pow-challenges.patch`
gives `ejabberd_captcha:create_captcha/6`, the message challenge of
`mod_muc_room` (and `mod_block_strangers`), the SHA-256 field beside the
image (or alone), bound to the occupant JID, the
answer checked by the release's own `process_pow_reply`, and makes
`is_feature_available/0` true with `captcha_pow` alone. The .debs' build
stage (`ejabberd/deb.Dockerfile`) applies the patches to the release's 26.09 source (pinned by
SHA-256) in the order of `ejabberd/patches/series` (the pow challenges, the
grace period, the subscribe, mod_privilege, the resumption wait, SASL
ANONYMOUS, the anonymous username, SASL2 for anonymous logins, the roster probe,
XEP-0191's `<blocked/>`, no archive or carbon of a blocked message, the
members-only room, the web proof of work, the
invitation without a CAPTCHA; the
`xmpp-*.patch` among them to the
release's xmpp library, 1.13.5, the hex package pinned by SHA-256),
compiles the files they touch with the
modules -- and every file of the release that includes a header they
change -- and runs `ejabberd/patches/test/` and the patches' own tests on
them; the patch package carries the BEAM files over the release's own, the
headers over its include/. No configuration changes:
`captcha_pow` is already set. The patch is written against upstream
(`git format-patch`, it applies to master as well) and is a candidate for a
pull request to processone/ejabberd; once a release has it, the patches
directory goes. `ejabberd/patches/ejabberd-muc-captcha-subscribe.patch`
makes `mod_muc_room` answer a MUC/Sub subscribe that passed a
captcha-protected room's CAPTCHA; the release's took the answer for the
room's state and the room died at its next stanza, every occupant with it;
it goes after `ejabberd/patches/ejabberd-muc-captcha-grace.patch`, upstream's
processone/ejabberd#4659 (pounceandmiss) carried to 26.09: a room does not
challenge again, for `captcha_grace_period` (a new mod_muc option, default
3600 seconds, `0` challenges every join, `infinity` never again), a user
(bare JID) who solved its CAPTCHA, nor a current occupant or subscriber;
the subscribe patch notes a subscribe's solve for it as a join's is. The
grace patch adds a field to the room's `#state{}` (`mod_muc_room.hrl`), so
every module of the release built on that header (`mod_mam`,
`mod_mam_sql`, `mod_muc`, `mod_muc_admin`, `mod_muc_log`, `mod_muc_rtbl`)
is rebuilt against it and carried too -- a beam of the release's would take
the room's state for a record of another size -- and so is our
`mod_apush_muc`, which reads a room's salt from it.
`ejabberd/patches/ejabberd-sasl-anonymous.patch` (Guests, above):
ejabberd_c2s records a SASL ANONYMOUS session's `auth_module` as
`anonymous`, the mechanism's name, where `ejabberd_auth_anonymous` looked
for itself, so such a user was never known to exist, its first session
ran no `register_user` hook and its last no `remove_user` hook; it now
takes both names. `mod_register` refuses a password change from an
anonymous session as from a FAST token's, and `mod_last` stores no last
activity for a user that does not exist, since `unset_presence_hook`
runs after the removal (a lookup per unavailable presence, cached on
Mnesia; for upstream, running the removal after that hook in
`ejabberd_sm` would avoid it). Its tests are
`ejabberd/patches/test/sasl_anonymous_tests.erl`; a candidate for
upstream like the others.
`ejabberd/patches/ejabberd-anonymous-username.patch` and its library half
`ejabberd/patches/xmpp-anonymous-username.patch` (Guests, above): the
release names a SASL ANONYMOUS user in the xmpp library's
`xmpp_sasl_anonymous` (a random number and a counter), where ejabberd has
no say. The new top-level option `anonymous_username: {prefix: P, hex:
N}` (`ejabberd_options`, `ejabberd_option`, its doc in
`ejabberd_options_doc`) is handed by `ejabberd_config` to the library with
the `fqdn`, through `xmpp:set_config/1` at every load and reload, and
`xmpp_sasl_anonymous` names the user P and N random lower-case hex
characters (`crypto:strong_rand_bytes/1`); `hex` is 8 to 64 (16 when only
the prefix is given), the prefix a username's (nodeprep'd, may be empty);
unset, the release's name. Written to go upstream as it is (ejabberd and
processone/xmpp each their half). The library's three beams (`xmpp`,
`xmpp_config`, `xmpp_sasl_anonymous`) go over the release's own in
`lib/xmpp-1.13.5/ebin`. Its tests are
`ejabberd/patches/test/anonymous_username_tests.erl`.
`ejabberd/patches/xmpp-sasl2-anonymous.patch` (the xmpp library's
`xmpp_stream_in`, upstream's processone/xmpp#121, commits 11261ae and
8e7facd, ported to 1.13.5) and `ejabberd/patches/ejabberd-sasl2-anonymous.patch`
(`mod_auth_fast`, `mod_scram_upgrade`, processone/ejabberd#4671, commits
adcc267ee and fbe336548) (Guests, above): a client stream that names no
user is offered SASL2 with the same mechanisms as SASL (ANONYMOUS when the
host takes anonymous logins, the password ones, -PLUS as SASL offers them)
and no FAST mechanism; the user comes from the mechanism, whose password is
looked up as SASL does, so there is none in the header to compare it with;
a stream that names a user is unchanged. (11261ae alone offered ANONYMOUS
only there, and a client that prefers SASL2 and names no user, Gajim,
found no password mechanism and gave up.)
`mod_auth_fast` offers FAST to no such stream and gives no token to an
anonymous session, nor does `mod_scram_upgrade` upgrade one (both asked
inline in the `<authenticate/>`), and `mod_scram_upgrade` no longer
crashes at a SASL2 stream whose user has no stored password. `mod_guests`
asks its proof of work on the SASL2 `<authenticate/>` as on the SASL
`<auth/>`. Its tests are `ejabberd/patches/test/sasl2_anonymous_tests.erl`
and `make test-guests`' SASL2 checks.
`ejabberd/patches/ejabberd-mod-privilege.patch` is our
processone/ejabberd#4651 (its three commits, `src/mod_privilege.erl` only;
`ejabberd/patches/test/mod_privilege_tests.erl` stands for its common
tests): a component's plain iqs go as they are to any JID (#4472), a
component's result iq without a payload (a push service's answer to a
publish, tackygram's answer to a ping) no longer crashes the
`component_send_packet` hook, logged at error each time, and privileges
are recorded on every vhost that loads the module.

A server on ProcessOne's own ejabberd 26.09-1 .deb (production) gets the
same beams (`ejabberd_captcha`, `mod_register_web`, `mod_muc_room`,
`mod_muc`, `mod_muc_opt`, `mod_privilege`, `ejabberd_auth_anonymous`,
`mod_register`, `mod_last`, `mod_mam`, `mod_mam_sql`, `mod_muc_admin`,
`mod_muc_log`, `mod_muc_rtbl`, `mod_stream_mgmt`, `ejabberd_config`,
`ejabberd_option`, `ejabberd_options`, `ejabberd_options_doc`,
`mod_auth_fast`, `mod_scram_upgrade`, `mod_roster`, `mod_pubsub`; the xmpp library's `xmpp`,
`xmpp_config`, `xmpp_sasl_anonymous` and `xmpp_stream_in` in its own ebin)
and the patched `mod_muc_room.hrl`
from `make module-deb` as the package
`ejabberd-patch-captcha-pow`, built from `ejabberd/deb.Dockerfile`'s build
stage, the beams its eunit suites passed on. It installs them into the
release's ebin (the header into its include/) and moves the release's own
aside with `dpkg-divert` (to `<name>.distrib`, which the code loader never
reads); removing the package puts them back, and an upgrade to a package
that no longer carries a file an older one diverted (a patch dropped from
the series once upstream has it) gives the release's file back and drops
its diversion. `ejabberd-mod-apush`'s
`mod_apush_muc` is compiled against the patched header, so it depends on a
patch package with that header and the patch package breaks one built
before it; both name the version of the header's last change (#4659,
`0~20261118.091648`), not either package's own, so a patch package that
changes no header (#4651) installs alone beside the installed
`ejabberd-mod-apush`, and a new `ejabberd-mod-apush` beside the installed
patch package (`apt install ./<patch>.deb ./<apush>.deb` takes both at once;
`dpkg -i` either alone or both, in either order). Remove the two together. While it is installed, a reinstall of ejabberd
26.09-1 leaves the patched beams in place; it depends on exactly 26.09-1,
so before moving to another ejabberd release remove it (`apt remove
ejabberd-patch-captcha-pow`) and, until upstream carries the change,
rebuild it for that release. The code is loaded at start: restart ejabberd
(`systemctl restart ejabberd`) after installing or removing it. No
configuration: `captcha_pow` is what it reads.

`ejabberd/patches/ejabberd-sm-replaced-wait.patch` (the fifth in `series`,
`src/mod_stream_mgmt.erl` only, our upstream branch
`fix/sm-resume-replaced-wait`) takes a second off every stream resumption
(XEP-0198, inline in SASL2 or after the features). The release's new c2s
process takes the old one's state and then opens its session while the old
process is still registered under the same resource, so `ejabberd_sm` tells
the old process it is replaced and waits for it to end, up to
`replaced_connection_timeout` (1 s by default, 0 refused). `ejabberd_sm`
answers `replaced` with a conflict stream error; `mod_stream_mgmt` ends a
pending session on an outgoing stream error, since it has no stream to
carry it, but did nothing for a resumed one, so the wait ran its full
course and the client saw its `<success/>` a second late (a phone's
"Authenticating…" after a wake). With the patch a resumed session ends on
it the same way. Measured with libtacky's client against the rig: a resume
answered in 1001 ms before, in about 100 ms after (what remains is the old
process's `bounce_message_queue`, which drains late routes until 100 ms
pass without one; a fresh bind over a pending session pays the same). It
ships in `ejabberd-patch-captcha-pow` with the others (`mod_stream_mgmt`
diverted like the rest); it changes no header, so the installed
`ejabberd-mod-apush` stays.

`ejabberd/patches/ejabberd-roster-probe.patch` (the eleventh in `series`,
`src/mod_roster.erl` only, our upstream branch `fix/roster-probe-on-approval`)
lets a contact the user approved last hear the user's PEP events (avatar,
nick, mood, a profile cover). ejabberd notifies a contact of PEP items only
through the caps the user's session took from the contact's presence, and
`mod_caps` takes them only from a presence that arrives while the user's
roster item is `from` or `both`. When the user had the contact's approval
first (`to`) and approves the contact after, the contact's presence came
on `to` and was skipped, and nothing came again: no notification reached the
contact until it sent another presence or the user signed in again. Two
people adding each other at once hit this about every other time (10 of 20
on the rig, avatar and cover alike). On that transition (`to` to `both`)
the user's server now probes the contact, as Prosody does, and the
contact's presence comes again on `both` (20 of 20). It changes no header.

`ejabberd/patches/ejabberd-pubsub-pep-from.patch` and
`ejabberd-pubsub-pep-last-items.patch` (the last two in `series`,
`src/mod_pubsub.erl` only) are upstream's a816495f8 and c1119a136 as they
are. The first sends the last item of another user's PEP node to a user
subscribed to it explicitly from the node owner's bare JID, not from the
domain's pubsub service. The second sends a user's last PEP items to a
local contact when the contact's presence with new caps reaches the user's
session, instead of when its probe does: a client coming online probes all
its contacts before it sends its presence, so the probe came before the
caps and the items were dropped (with a few hundred contacts nearly always;
Conversations then missed contacts' OMEMO keys). `ignore_pep_from_offline`
(`mod_pubsub`, default true) is honoured again for local contacts. The
image has the first in its pinned master and takes the second from
`ejabberd/patches-master/`. `tests/module-deb.sh` and `make test-login`
check both live: a contact with 500 more in her roster gets the last item
from the owner's bare JID, and so does an explicit subscriber.

Two XEP-0191 fixes found by interop (2026-11-26), twelfth and thirteenth
in `series`, neither changing a header:
`ejabberd/patches/ejabberd-blocking-error.patch` (`ejabberd_c2s`,
`mod_blocking`; upstream branch `fix/blocking-error-blocked`) refuses a
stanza to a JID the user blocked with `<not-acceptable/>` and, as XEP-0191
asks, `<blocked xmlns='urn:xmpp:blocking:errors'/>` in it (the release sent
the condition alone; a deny by another privacy list keeps the plain error);
`ejabberd/patches/ejabberd-blocked-not-archived.patch` (`mod_mam`,
`mod_carboncopy`; upstream `fix/mam-skip-blocked-outgoing`) stops a
message the privacy list or blocklist refuses from being archived and
carboned to the user's other devices, which `user_send_packet` did before
`ejabberd_c2s` bounced it. Tests:
`ejabberd/patches/test/blocking_tests.erl` and `make test-module-deb`
(`xmpp-client.py blocked`). SCRAM without -PLUS refuses the gs2 flag `y`
on every listener, a WebSocket's too (the release's own check; our patch
that took it there was dropped on 2026-11-30, see CHANGELOG.md), and
`make test-module-deb` checks that (`xmpp-client.py wsscram`).

The proof of work in a web browser (2026-11-28), last in `series`:
`ejabberd/patches/ejabberd-captcha-pow-web.patch` (`ejabberd_captcha`,
`mod_register_web`; upstream branch `fix/captcha-pow-web`) is for the
clients that do not compute the XEP-0158 hashcash in band: libtacky's
`register.tcl` does, Conversations 2.21.5, Gajim 2.7.0 and Dino 0.5.1 have
no code for it (Gajim and Dino show the SHA-256 field as a text field
labelled with the hex suffix, Conversations fails a registration form
without an image). The challenge's web page, `<captcha_url>/<id>`, carries
the proof of work when the challenge has one, beside the image when
`captcha_cmd` is set too: a script in the page finds the counter the
in-band answer carries (hex sha256(`from` + counter) ending with the
field's label, the same binding) and shows the answer, `from` and the
counter, with a Copy button, to be entered in the field the client shows
(Gajim, Dino: the client answers in band and its join or registration
goes on as it expects). A challenge that calls something back (a room's
join, a stranger's subscription request) has a Send button too, for a
client that shows no form (Conversations, Dino in a room: the link in the
body): the page posts the counter and `check_captcha_counter/2` checks it
through the release's `check_captcha_pow`, so the join or the request
goes on exactly as when answered in band. The page is sent with a
Content-Security-Policy allowing that one inline script by its hash and
nothing else (no eval, nothing loaded from elsewhere, forms only to the
server, no framing), sets no cookie, `no-store`, `no-referrer`, and fits
a phone. SHA-256 runs in plain JavaScript, about 3 million tries a second
in a desktop Chromium where WebCrypto's asynchronous digest does 0.4
million, and in pages served over http, which have no WebCrypto; where
the page has WebCrypto it checks the answer once more. Production's
difficulty (6 hex digits, 16.7 million tries on average) takes seconds on
a desktop and tens of seconds on a phone, inside the challenge's 120
seconds. With `captcha_pow` alone and a page to send the user to
(`captcha_url` set, or `auto` and a listener serving `ejabberd_captcha`;
this image's 5443 listener does, at `https://<domain>:5443/captcha`), the
message challenge names the page in its body and as OOB, and the message
challenge's form and the in-band registration form name it in their
x:data instructions (which Gajim and Dino show, with the link clickable;
no OOB in the registration result, which Dino would take for "register on
the web" and hide the form); without a page they read as before.
`mod_register_web` with `captcha_pow` alone puts the proof of work on its
new-account form, solved while the form is filled in and sent once solved,
and refuses a registration without it (it registered with no CAPTCHA at
all before). A wrong counter fails the challenge, an expired or used one
is gone (404). Conversations still cannot register in band on a
`captcha_pow` server without an invitation (it needs an `ocr` image
field; with one, see below). Tests:
`ejabberd/patches/test/ejabberd_captcha_web_tests.erl` and `make
test-module-deb` (`xmpp-client.py webroom`, `webregister`, `websub`,
Chromium in `tests/captcha/`).

An invitation registers with no CAPTCHA (2026-11-30), last in `series`:
`ejabberd/patches/ejabberd-invite-preauth-captcha.patch` (`mod_register`,
`mod_invites_register`; upstream branch `fix/invite-preauth-captcha`).
The release's `mod_invites` (XEP-0401, XEP-0445) let a pre-authenticated
in-band registration skip only `redirect_url`: with `captcha_protected` the
register get still handed out the CAPTCHA form and the submit checked it,
so a client following an invitation link still had to solve the proof of
work, and Conversations 2.21.5, which takes an invitation
(`xmpp:<domain>?register;preauth=<token>`: the token in a `<preauth/>`,
then the register get) but fills only an image CAPTCHA's `ocr` field, gave
up ("Missing OCR form field"). Once a valid token is on the stream the get
now answers with the plain `<username/>` and `<password/>` (an invitation
for a name fills it in), and the submit takes them (or a data form's two)
with no CAPTCHA while the token still makes an account: it is checked
again at the submit by the rule of the `<preauth/>`, so a token used
meanwhile, expired, or whose inviter may no longer invite is refused
there (`not-allowed`) unless the CAPTCHA is solved. A failed CAPTCHA on
that path is answered instead of crashing the hook (the release returned
a bare error iq where `{error, IQ}` was matched). Without a token nothing
changes. Who makes invitations: an account (the ad-hoc commands
`urn:xmpp:invite#invite` and `#create-account`, `access_create_account`,
here `accounts`), an admin with `ejabberdctl generate_invite <domain>`
(or `generate_invite_with_username`), or the landing page on `/invite`.
Tests: `ejabberd/patches/test/invite_preauth_captcha_tests.erl` and `make
test-module-deb` (`xmpp-client.py invitereg`, Conversations' steps).

A members-only room holds no non-member (interop #64, 2026-11-28),
fourteenth in `series`: `ejabberd/patches/ejabberd-muc-membersonly.patch`
(`mod_muc_room`) makes a default role of none final in
`get_occupant_initial_role` (a moderated room remembered `visitor` for a
user whose affiliation was set to none while it was open, and let that
user in as a visitor with affiliation none once the room was
members-only), and `remove_nonmembers`, when a room becomes members-only,
also ends the MUC/Sub subscription of a subscriber whose own affiliation
is none (a subscriber counts as a member of a members-only room, so it
stayed, went on receiving the room, and a new session of it was admitted
as a member), before the 322 for every session. Test:
`ejabberd/patches/test/muc_membersonly_tests.erl` (a real room: the
sequence of #64, two sessions removed with 322 and a third refused, the
subscription gone and its next session refused, a member still in with
its remembered role).

## Production: what this release changes (2026-11-23)

For a server on ProcessOne's ejabberd 26.09-1 .deb with our packages
(`make module-deb`; the set in `/data/another-releases/server-<date>/`),
in this order, the deploy itself being the operator's:

1. **The patch package and the guests.** `ejabberd-patch-captcha-pow` of
   this build (the eleventh patch, the roster probe since
   server-2026-11-24, the ninth and tenth patches, SASL2 for anonymous logins and
   no FAST token or SCRAM upgrade for them, the seventh and eighth, the
   guests' names `guest-<hex>` with the xmpp library's half, the sixth,
   SASL ANONYMOUS, and the fifth, the resumption wait, are in it;
   twenty-seven files diverted now, four of them in `lib/xmpp-1.13.5/ebin`;
   `mod_roster` new among them since server-2026-11-24; since server-2026-11-23b, `mod_auth_fast`, `mod_scram_upgrade` and
   `xmpp_stream_in` are new among them) and
   `ejabberd-mod-guests`, then `ejabberd-mod-apush` of this build (the
   subscribe pushes for a transport's users, the call-end push). A restart
   of ejabberd after the patch package.
2. **Guests only with the group rooms.** Anonymous logins are for MUX's
   guests: turn them on only where `mux.<domain>` runs, with the whole
   "Guests" recipe (`anonymous_username: {prefix: guest-, hex: 16}` at the
   top level, `host_config` for the one domain with `auth_method: [sql,
   anonymous]` (production's accounts are on SQL, pgsql),
   `anonymous_protocol: sasl_anon`, the ACLs `anonymous` and
   `guest_names` and the `deny:` rules, `mod_register: {access: register}`,
   `mod_guests` with `services: [conference.<domain>, mux.<domain>]`, the
   shaper `guest`, `max_user_sessions`), and an explicit `anonymous_pow`
   (the image's default is `auto`, `captcha_pow`'s: on
   production say the number, so a later change of `captcha_pow` does not
   move it unseen). Before that: `ejabberdctl registered_users <domain> |
   grep -E '^(guest-|[0-9]{16,}$)'` prints nothing (such a name would get
   a guest's rights). Without the group rooms, change nothing of this but
   one: the ACL `guest_names`, the rule `register` with `- deny:
   guest_names` first and `mod_register`'s `access: register` may go in
   now on any host (they refuse only names starting with `guest-` or of 16
   digits or more), so no such account is made before the guests come and
   the check above stays empty:

   ```yaml
   acl:
     guest_names:
       user_regexp:
         - "^guest-"
         - "^[0-9]{16,}$"
   access_rules:
     register:
       - deny: guest_names
       - allow: all            # or what the rule allowed before
   modules:
     mod_register:
       access: register        # beside the options it has
   ```
3. **Tombstones.** `ejabberd-mod-tombstones` and `mod_tombstones: {access:
   accounts}` under `modules:` (with the `accounts` rule from the recipe;
   `{}` on a host without anonymous logins), on every node. Accounts
   removed before it has no tombstone.
4. **The small ones.** `mod_time: {}` under `modules:` (XEP-0202; the
   clients align their stamps to it; production has it already); under `api_permissions`, no "public
   commands" for the loopback (`status` and `connected_users_number` were
   answered to any local request unauthenticated; nothing of ours calls
   the HTTP API, ejabberdctl does the work).
5. **MUX** (when the group rooms go to production): the listener on 5348
   with `hosts: {mux.<domain>: {password: ...}}` (production has it
   already), the image `mux:0.1` by the quadlet, the voice ports and
   `sfu.<domain>` as "Group rooms (MUX)" says; `make dns MUX=1` for the
   records, the certificate naming `mux.<domain>`. The quadlet's command
   gives `-anonymous-users '^guest-[0-9a-f]+$|^[0-9]{16,}$'`, as
   compose.mux.yaml does: the 0.1 image's default knows the digits alone,
   so without it a guest that does not say `<guest/>` would be taken for
   an account there (the image after mux c5bbf54 defaults to both). It
   also gives `-web https://web.another.im/` (or `MUX_WEB=` in its
   environment, which an image without the option ignores): the web app
   whose guest page takes the rooms' guests, announced in the policy form
   (mux c102ecc); clients offer a room's browser guest link,
   `https://web.another.im/m/ROOM/TOKEN`, only where the room's service
   names one, and the page signs the guest in on another.im, the room's
   own server. `make env MUX=1` writes `MUX_WEB=https://web.<domain>/` into
   mux/env (the environment's `MUX_WEB` wins, empty for none).

## Tests

```sh
make test           # the modules' tests, in the image build
make test-login     # live: tokens, the password rule, the configuration
make test-guests    # live: anonymous logins with MUX=1: proof of work (SASL and SASL2), fence, rate, sweep, nothing left
make test-acme      # live: the compose deployment with CERTS=acme, against step-ca
make test-push      # live: a push end to end on the compose deployment
make test-push-dead # live: pushes to phones whose connection went quiet, and to an apushd away
make test-push-public  # live: other servers' accounts pushed through push.<domain> (also a rig)
make test-up-gateway   # live: the UnifiedPush gateway, a distributor and pushes POSTed to its endpoint
make test-schedule  # live: scheduled messages, a restart in between
make test-module-deb  # the module .debs beside ProcessOne's ejabberd .deb
make test-cluster   # live: mod_schedule on two nodes joined as one cluster
make test-client-access  # live: XEP-0494, ann's clients listed and revoked
make test-tombstones     # live: a deleted username refused, freed by hand, expired
make test-pep-quota      # live: the PEP quota to the byte
make test-admin-api      # live: the admin API takes the admin's OAuth token alone
make test-matrix    # live: Matrix federation with a Synapse, both ways
make test-matrix-deb   # the Matrix gateway's .deb on ProcessOne's release
make test-megolm    # live: MUX channels in Megolm mode with libtacky's device
make test-deltagram # make env and make dns DELTAGRAM=1, compose config, no image needed
make test-mux      # make env and make dns MUX=1, compose config, no image needed
```

- **`make test`.** The modules' eunit suites run against the release while
  the image builds (upstream's master with `ejabberd/patches-master/`), and
  fail the build below 99 % of any module's lines covered; `make
  module-deb` runs the same suites against ProcessOne's 26.09-1 with the
  26.09 set before it packs a beam.
  - `mod_apush_tests` checks the rules, then every path on a running
    ejabberd.
  - `mod_component_iq_tests` shows the patched mod_privilege alone letting
    the gateway's create on `pubsub.<domain>` through (the release's
    dropped it), then the module letting it, a slot request to
    `upload.<domain>` and a disco of the domain through unchanged while a
    wrapped privileged iq is still mod_privilege's.
  - `mod_privilege_tests` (`ejabberd/patches/test/`): the patched hook lets
    payload-less results and errors and plain iqs (to a service that is no
    host, from a component granted nothing) go as they are, forwards a
    privileged iq in a granted namespace and drops one in another.
  - `mod_schedule_tests` (Mnesia, the default) and `mod_schedule_sql_tests`
    (`db_type: sql` on SQLite), the same cases on each backend, with
    carbons, MAM, blocking and offline storage: the claim raced by twenty
    processes (one wins; a releasing item taken again only once stale), disco, every request and refusal, the release (bare JID,
    carbons to every resource, the archive, the silent marker kept), rooms
    (MUC/Sub subscribers only, released into the room's archive and its
    subscribers' events, a room left meanwhile failing the item), a guest
    (the `access` rule `accounts`) refused a submit, a change and a send
    now, and an item of a guest's name failed `forbidden` at its time,
    never sent, errors
    coming back making an item failed (and others' not), a blocked
    recipient, an item due while the module was stopped, the timer set
    again by a submit, many due at once in order, a stored stanza that
    cannot be read, an account removed.
  - `mod_client_access_tests` plays c2s processes against ejabberd_sm,
    mod_auth_fast's and mod_push's stores: a SASL2 client online,
    hibernated and resumed (one client throughout), FAST tokens of a known
    agent and of one never seen, push registrations of a client and a
    stray one, the revoke of a hibernated, a live and the asking session
    (answered first) with their tokens and registrations, strays revoked,
    the refusals, the owner only, what is remembered and for how long, a
    host remembering nothing, the caps node.
  - `mod_asip_tests`: the gateway's options and setup errors, its
    registrar over real TCP and UDP SIP listeners (the PBX's digest, HMAC
    nonces and stale ones, bindings, expiry, flows and their keepalive),
    disco and caps of the numbers, `jabber:iq:gateway`, presence, bounces
    and the access rule.
  - `mod_asip_call_tests`: calls both ways between devices with
    ejabberd_sm sessions and a PBX speaking SIP over TCP, TLS and IPv6
    listeners with FreeSWITCH's descriptions: answered, busy, declined,
    cancelled, timed out (ring, setup, Timer B and C, the 2xx never
    ACKed), forks, in-dialog requests, refused INVITEs and descriptions,
    dropped connections.
  - `mod_asip_sdp_tests` and `mod_asip_jingle_tests`: the translators, ports
    of tackysip's and libtacky's tests.
  - `mod_matrix_gw_tests` checks the Matrix gateway fork's own files
    (discovery, TLS options, the translations, the store; 90 % of their
    lines, upstream's bulk being the rig's), then its answers and a room
    brought back on a running ejabberd.
  - `ejabberd_captcha_pow_tests` runs the patched `ejabberd_captcha` with
    `captcha_pow` and no `captcha_cmd`: the feature available, a room's
    challenge with the SHA-256 field bound to the occupant JID and no image
    or URL, a solved answer calling the room back once, a wrong one (a
    proof for another prefix) failing it, the registration form unchanged.
    No coverage line: it is ejabberd's module, not ours.
  - `ejabberd_captcha_web_tests`, the same with `captcha_url` set and
    `mod_register_web`: the challenge names its page (body and OOB), the
    page carries the binding, the label and the one script its
    Content-Security-Policy allows by hash; the page's counter calls the
    room (or `mod_block_strangers`' callback) back once, a replay, a wrong
    counter and an expired challenge are refused; `mod_register_web`
    asks for the proof of work, registers with the counter and refuses
    none, a wrong one, a replay and a challenge used up by mismatched
    passwords.
  - `invite_preauth_captcha_tests`, with `captcha_pow`, `mod_register`'s
    `captcha_protected` and `mod_invites`, the stream the hooks of an
    unauthenticated iq: without a token the form asks for the proof of
    work and a plain submit is refused; with a valid one the form is the
    plain `<username/>` and `<password/>` (an invitation's name filled
    in) and the plain submit, or a data form's, registers; the used token
    is then item-not-found; a token used or expired between the
    `<preauth/>` and the submit is refused there, and a failed CAPTCHA on
    it answered, not crashed.
  - `mod_guests_tests`: the fence (a guest's message to itself, the domain,
    a room and its occupants passes; to another user, another server, the
    Matrix gateway, a gateway or the directory, a subscription, a push
    enable and a scheduled message (either namespace, to the domain or to
    itself) are refused not-allowed; of the domain only disco, ping, time,
    version, last, its vCard and a roster invitation pass, TURN, an
    account's invitation, another command, registration, the archive there
    and an unknown namespace do not; an error or a result dropped silently;
    an account is not fenced), no account of a guest's name by
    `ejabberd_auth:try_register` (a 15-digit one, and any on a host without
    anonymous logins, registers), the proof of work (offered with a fresh
    prefix, solved, accepted; wrong, missing, another stream's, used again
    or late refused, over SASL and SASL2; none asked, none offered, a
    trace ignored), the rate per address (an IPv6 /64 as one) and its
    window, the cap, and the sweep on Mnesia and on mod_last's SQLite
    store (a crashed guest's rows removed, `guest-<hex>` and digits; an
    account of digits, another name's leftovers and a live guest kept).
    The names refused: with `anonymous_username` `guest-`, any starting
    with it (`guest-carol` too, `guestbook` not) and 16 digits or more;
    with an empty prefix, exactly its hex characters; unset, the digits.
  - `sasl_anonymous_tests` (`ejabberd/patches/test/`): sessions of a SASL
    ANONYMOUS user (`auth_module` `anonymous`) make it exist, and its last
    one's end removes its roster and private storage and leaves no last
    activity; a registered user's logout keeps both and stores its last
    activity; no password change from an anonymous session; without
    `anonymous_username` a SASL ANONYMOUS login's name is digits alone.
  - `anonymous_username_tests` (`ejabberd/patches/test/`, with
    `anonymous_username: {prefix: guest-, hex: 16}`): the option as set
    and handed to the xmpp library (`xmpp_config`), fifty SASL ANONYMOUS
    logins (`xmpp_sasl`, as ejabberd_c2s runs it) each `guest-` and 16
    lower-case hex characters and all different, the validation (16 when
    only the prefix is given, 8 and 64 taken, 7, 0 and 65 refused, the
    prefix nodeprep'd, `a@b` and an unknown key refused), a reload with
    `hex: 7` refused and the running option kept, a reload to `visitor-`
    and 8 renaming the next login, one without the option giving digits
    again.
  - `mod_tombstones_tests` (Mnesia, the default) and
    `mod_tombstones_sql_tests` (`db_type: sql` on SQLite), the same cases
    on each backend: a removed account's name refused (nodeprep'd, per
    host) and others not, removals with and without the password and of a
    name never registered, mod_register's in-band answer made the conflict
    (and an invitation's internal-server-error), nothing else the stream
    sends touched, `expire` (the expired listed no more and dropped), the
    two commands directly and as ejabberdctl runs them, no start without
    SQLite or PostgreSQL, and the store failing (a registration refused,
    the commands' errors), and `access`: a name the rule denies (a guest's
    digits) gets no tombstone.
  - `mod_pep_quota_tests` (PEP on Mnesia) and `mod_pep_quota_sql_tests`
    (PEP on SQL, SQLite), the same cases: publishes routed as a client's
    iqs through `filter_packet` to `mod_pubsub`; the ledger after a
    publish, a replace, a retract, a node deleted, a purge (no hook: found
    by the refusal's rebuild), a removed account; the refusal at the exact
    byte with the items there still readable; a full account replacing
    with no more; the rebuild after a start and its pause; an item evicted
    by `max_items` (a node of one, of three) counted as freed; a node that
    keeps no item, one that keeps its last; `max_items_node: unlimited`;
    an account the access rule leaves free; no `mod_pubsub`; the SQL store
    failing under the rebuild.
  - `muc_captcha_grace_tests` (processone/ejabberd#4659's own): the grace
    period's waiver and bookkeeping in the patched `mod_muc_room`.
  - `muc_captcha_room_tests` runs a captcha-protected room of the patched
    `mod_muc_room` (the users on a domain the test is the route for): a
    stranger's MUC/Sub subscribe challenged, solved, answered, the solve
    noted for the grace period and the room alive; another resource of
    that user joining unchallenged, a stranger still challenged; an
    occupant's subscribe answered with no challenge; the default
    `captcha_grace_period` an hour.
- **`make test-sip`** (tests/sip/) runs mod_asip for real: libtacky's
  ejabberd 26.09 rig with this tree's mod_asip beams and an `ejabberd_sip`
  TLS listener, a real FreeSWITCH 1.11.3 (`tests/sip/freeswitch.xml`)
  registering with it over TLS as `pbx@`, and scripted XMPP devices on
  libtacky's `dist/tackyd` (`LIBTACKY`, default `../libtacky`). Calls out
  answered, hung up either side, busy, a feature code declined, cancelled
  while ringing; calls in ringing both devices, taken by one, answered, hung
  up either side, rejected, timed out, cancelled, to nobody; one call per
  user both ways; presence, disco, caps and `jabber:iq:gateway` of the
  numbers. Both servers' SIP is read off their logs: the descriptions
  arrive byte for byte, FreeSWITCH's in-dialog requests come down the
  registered connection. One FreeSWITCH lane at a time per machine (the lock
  `/tmp/tackysip-fs.lock`); about three minutes.
- **`make test-matrix`** and **`make test-matrix-deb`**: the Matrix
  gateway's federation rig against Synapse and its Debian package on the
  release, both described in ejabberd/modules/mod_matrix_gw/README.md.
  `make test-matrix MATRIX_ONLY=rtc` is the MatrixRTC block, run only when
  named: a LiveKit SFU and lk-jwt-service behind TLS, a headless Element
  Call participant (tests/matrix/mxrtc.py, writing and reading the call
  keys and memberships as Element Call 0.29.0 does) and real libtacky
  megolm/0 devices with and without MatrixRTC (RTC_TACKY_SRC, a tree built
  with the webrtc media backend; its _build/ext may sit on another disk),
  through the scenarios of tests/matrix/rtc.sh.
  `make test-matrix MATRIX_ONLY=element` is Element Web (a pinned release
  in headless Chromium under Playwright, tests/matrix/element.mjs) against
  libtacky's real device: encrypted rooms on synapse.test and hosted by
  us, both ways, a second Element session; tests/matrix/element.sh.
- **`make test-megolm`** (Megolm channels: the real-client rig): the
  Matrix rig with MUX beside the server, run against images given, not
  built (`IMAGE`, `MUX_IMAGE`, `TACKY_SRC` with a built libtacky,
  default `../libtacky`, its native extensions `TACKY_EXT`, default
  `$TACKY_SRC/_build/ext`, checked before the rig starts: tests/megolm.sh,
  tests/matrix.sh). The Element block and `make test-matrix-deb` run the
  same device and take the same two knobs. MUX channels in Megolm mode
  (libtacky's megolm-0 §5.2, mux feat/megolm-0-rc9 e935abf or later: the
  events at the channel itself, no gateway in the way), used by libtacky's
  device (dora, erin, frank, then a second device of dora's): a text
  channel and a voice channel's chat both ways encrypted, one-time keys
  claimed through mod_megolm, the archive for a later device, a new
  session after a member leaves, a late joiner reading nothing older, no
  plaintext in mux's store or ejabberd's log and database, a plain body
  refused, mux and ejabberd restarted; and the gateway off in the image's
  configuration, on in the rig by `MATRIX_GW=1`;
  tests/matrix/megolm-channels.sh.
- **`make test-login`** checks:
  - a password login gets a FAST token, and the token logs in;
  - the token's session may not change the password, and a password
    session may;
  - afterwards only the new password works, and not the old token;
  - the domain reached the services: MUC and upload in disco, the STUN/TURN
    hosts, the admin's commands;
  - an upload slot's URLs are under `UPLOAD_URL`; the file is put through
    the upload listener (5445), a PUT of another size refused, and read
    back there and through 5443's `/files`, with CORS for any origin;
  - `proxy.<domain>` in the domain's disco#items with the identity
    proxy/bytestreams, its streamhost the deployment's `IP` (made a
    TEST-NET address here, not the container's) and port 7777, refused
    `forbidden` to a component of another domain; and two clients, ann and
    bob, connect to it as SOCKS5, ann activates the stream and bob receives
    what she sends through it;
  - the component `telegram.<domain>` gets the gateway's privileges
    (roster both, message outgoing, presence roster, iq both on
    `urn:xmpp:blocking` and `http://jabber.org/protocol/pubsub`),
    `delta.<domain>` the same but the blocking one, and another component
    name gets none;
  - when the directory's image is there (`make directory-image`), the
    directory beside the server with the env `make env DIRECTORY=1`
    writes: `people.<domain>` in disco as a directory, ann lists herself,
    bob finds her by name, by phone without its country code and by code
    (her address only), a one-letter name is refused `not-acceptable`,
    bob's listing with her code `conflict`, a search from another domain
    `forbidden`; then, after `make env DIRECTORY_LOCAL_ONLY=0
    DIRECTORY_SELF_CODE=0` and a restart on the same store, that search
    finds her and bob's own code is refused `not-allowed`; once she
    unlists nobody finds her. Without the image it says `skip`.
- **`make test-guests`** runs the image with `make env`'s environment for
  `guests.test`, without and then with `MUX=1`, and the MUX component
  beside it when its image is there (`MUX_IMAGE`, else that check says
  `skip`). Without: the auth method is mnesia alone and no ANONYMOUS is
  offered. With: ANONYMOUS beside SCRAM and the proof of work in the
  features (1 digit: `POW_DIFFICULTY=1`'s); a login without the
  answer or with a wrong one refused `not-authorized` "proof of work
  required", with it accepted; a guest gets a user `guest-<16 hex>` on
  the domain, keeps a roster item, PEP, private storage and a vCard, writes
  a note to itself (archived), joins a room of `conference.<domain>` and a
  channel of `mux.<domain>` and its messages come back; the fence refuses
  it `not-allowed` a message and a subscription to ann, a message to
  `victim@example.org` (no s2s connection in the log), one to the Matrix
  gateway, iqs to `telegram.`, `delta.` and `people.<domain>` and a push
  enable, and ann's archive holds nothing of it; it is refused an
  account's invitation, a password change, a scheduled message to ann or
  to `victim@example.org` (both namespaces), an upload slot, a node on
  `pubsub.<domain>` and a room on `conference.<domain>`. While it is
  connected mnesia's dump and the SQLite archive hold its rows and its
  roster invitation; once it has left, none, and its user does not exist.
  Then a guest's server killed under it (SIGKILL): its rows stay, and the
  next start's sweep removes them and logs it, ann kept. Over SASL2 with
  Bind 2 (before that kill): a stream that names no user is offered
  ANONYMOUS alone, the proof of work beside it, and no FAST or SCRAM
  upgrade; without the proof or with a wrong one refused as over SASL;
  with it a guest `guest-<16 hex>` bound inline that asked for a FAST
  token and a SCRAM upgrade and got neither, and a SASL2 guest that joins
  the room, meets the same fence and leaves nothing behind; a stream that
  names ann is offered her SCRAM as before, ann logs in over SASL2 on a
  stream that names no user (as Gajim does) and a wrong password is refused
  there, and one that names nobody crashes no hook. Then bob's
  password login, FAST token and password change as `make test-login`
  checks them, and in-band registration with the proof of work: carol
  registers, `guest-7fa598d93c1e04b2` and `guest-carol` are refused
  `forbidden` and `ejabberdctl register` refuses `guest-0123456789abcdef`
  and `guest-dave`, a 16-digit name is refused both ways, `guestbook` and
  a 15-digit one register. Last,
  25 anonymous logins from one address: 20 accepted, then
  `temporary-auth-failure`.
- **`make test-deltagram`** writes the deployment with `DELTAGRAM=1` for
  `deltagram.test` and checks it without running it: the gateway's env,
  its two keys made once (owner and mode as the container sees them),
  `LEGACY_MX` and `SMARTHOST` kept, replaced and refused, `make dns`'s mail
  records, and `compose config` with the file (ejabberd's ports all kept
  plus 25, also with `CERTS=acme`). Without `DELTAGRAM_IMAGE` it builds a
  stand-in image whose `postimeesd` is a shell script making dummy keys.
- **`make test-mux`** writes the deployment with `MUX=1` for
  `muxrig.test` and checks it without running it: the component's env
  (its domain, the server's, the component secret, kept by a second
  `make env`), `compose.env`'s file and image and their absence without
  `MUX`, `make dns`'s A, AAAA and SRV for `mux` (from `compose.env` or
  given), the self-signed certificate naming it, and `compose config` with
  the file (the component in ejabberd's network namespace with its env and
  volume, ejabberd's ports unchanged).
- **`make test-acme`** runs the compose deployment with `CERTS=acme`
  through `make up`, against smallstep's step-ca as the ACME server (with
  challtestsrv as its DNS) and no ports published. step-ca validates over
  HTTP-01 on ejabberd's own listener and issues for a week and a minute.
  Pebble, Let's Encrypt's test server, cannot stand in: it refuses
  ejabberd's ACME client, which sends no User-Agent, and the client
  refuses Pebble's `charset` media types and its `data:` terms of service;
  Let's Encrypt itself does neither. It checks:
  - `make up` asks for the certificate, and ejabberd holds it for the
    domain and `conference`;
  - ejabberd serves it for both names without a restart;
  - a second `make up` asks for nothing;
  - apushd connects;
  - a minute later ejabberd has renewed it by itself and serves the new
    one.
- **`make test-push`** runs the compose deployment as `make env` writes it,
  with a made-up Firebase key given as `FCM_KEY` (apushd loads it, nothing
  calls Google), apushd's demo module added beside the Web Push one and no
  ports published. Before it starts, `make env` must refuse a key that is
  not a service account's, keep the copied key when `FCM_KEY` is left out,
  and list `anotherimAndroid` in apushd's settings. ann puts bob in her roster as "Bob" and enables push with a
  device key, then goes offline, and bob writes to her. It checks:
  - the component port listens on 127.0.0.1 only, and apushd connects with
    the deployment's secret;
  - apushd's Web Push key and its FCM module's name reach a client through
    its disco (an apushd with `https://ns.another.im/push/webpush/0` and
    `https://ns.another.im/push/fcm/0`);
  - the envelope apushd receives opens with ann's key to a summary naming
    Bob as her roster does, for ann, counting one, without the text;
  - the push window (5 seconds here): three messages at once are one push
    counting two and one more at the window's end counting four;
  - a mentions-only room ann is subscribed to (MucSub), her occupant id
    from its self-presence: bob's plain message there is no push, his
    XEP-0513 mention of her occupant id is one, its summary saying
    `"mention": true`.
  - other clients' registrations, at a stand-in App Server (a component,
    p2.<domain>): one with a `secret` only, as Conversations enables, and
    one with no form; bob's call and his message each reach both as
    `mod_push` makes the push, the publish-options as sent and nothing of
    `mod_apush`'s, while ann's apush registration gets the message alone,
    sealed as before;
  - the read push: ann's registration asks for it (`apushRead`), bob's
    message is pushed, ann answers him from another device, and the
    registration gets one push of kind `read` for bob's chat, its sealed
    summary the chat and the account only; her second answer none.

- **`make test-push-public`** runs the deployment with `PUBLIC_PUSH=1`
  beside two servers that know nothing of ours, on one compose network
  (`tests/compose.push-public.yaml`): `foreign-ej.test`, ProcessOne's
  ejabberd 26.09 image with the stock `mod_push`, and `foreign-pr.test`,
  Prosody 13 with its `mod_cloud_notify`, both as they come. A test CA
  made by the run signs the three servers' certificates and is the only
  one each trusts, so federation checks every name. It checks: an account
  on each runs the command at `push.<domain>` over federation and gets a
  secret; enabled with it and offline, a message to it is one push of
  kind message with nothing sealed in it; hibernated, a receipt alone is a
  wake; a made-up secret and a secret replayed from the other server are
  refused and pushed nothing (ejabberd drops the registration at once,
  Prosody after its 16 errors); a server in `PUBLIC_PUSH_DENY` is refused
  the command and its pushes; at a rate of 3 a minute a burst is cut with
  `wait`, the registration kept; apushd logs no text. `tests/push-public.sh
  up` leaves the three running as a rig for libtacky's and apushd's own
  tests: the clients' ports on the host's loopback (`SX_PORT_BASE`, 56000:
  +122/+123, +222/+223, +322/+323), the test CA and the accounts in
  `state/home.test/rig/rig.env`; `tests/push-public.sh down` ends it.
- **`make test-up-gateway`** (tests/up-gateway.sh, ~40 s with the images
  built) checks `make env UP_GATEWAY=1` (the gateway in apushd's settings,
  `up.key` made once and kept, `UP_GATEWAY_OPEN`/`UP_GATEWAY_DENY` written
  and kept, bad values refused), `make dns`'s `up` records and compose's
  port and volume, then runs it: a distributor in `tests/xmpp-client.py`
  (`updist`, Conversations' side of the protocol) registers two instances
  at `up.<domain>`; a POST of 300 binary bytes reaches it as one push iq
  with exactly those bytes, 4097 bytes are 413, a changed token 404, the
  instance it answers `item-not-found` for 410 and still 410 after apushd
  restarts, past the rate 429; apushd's log names no account or token.
  `APUSHD_IMAGE` must be an apushd with the gateway.
- **`make test-push-dead`** runs the same deployment. Six phones log in
  with stream management, five enable push; all but one then go quiet
  without a goodbye (they stop reading and writing, as a backgrounded
  Android app's socket does), and bob writes to each; each push's delay
  is printed. It checks: the answering phone's message is acknowledged
  and never pushed; a quiet phone's is pushed 5 seconds after it came
  (mod_apush's `unacked_message`), the session still online, with or
  without XEP-0352 `<inactive/>`, and not again when the session is held
  later; a message 170 seconds after going quiet is pushed at once
  (mod_ping's `<r/>` and `ack_timeout` held the session by then); without
  stream management a message into the dead socket is not pushed, and the
  next one, after mod_ping ended the session, at once; a session that never
  enabled push, its account's registration made by a session that has
  ended, is pushed at once, once. Then apushd is stopped: a push meanwhile
  drops no registration, and the next push after apushd is back arrives.
  With `MEASURE=1 WAIT=100` it only prints the timings, for an older image
  (master 819f3b7's: 60 seconds for a quiet phone's message, the
  dead-socket messages and the push while apushd was away lost with the
  registration).
- **`make test-schedule`** runs the image as `make env` writes it, ann and
  bob registered, bob offline. It checks:
  - the domain advertises `https://ns.another.im/schedule/0` with its limits;
  - ann schedules six messages, five to bob; one for
    `telegram.<domain>` is redirected to the gateway (the configuration's
    `@DOMAIN@` reached `pass_through`), one past a year is `too-far`;
  - bob's chat lists the five in time order as from ann's bare JID, the
    silent one silent; a change of time and text, a cancel and a send now
    are answered, and every change reaches her as a `<changed/>` headline;
  - each release reaches her as a sent carbon from her bare JID (the
    silent one with its marker, the edited one with the new text) and her
    archive keeps the four; one to an account that does not exist comes
    back `failed` with `service-unavailable` and stays listed;
  - bob, catching up from his archive, has the four from ann's bare JID
    and not the cancelled one;
  - a message due while the server is stopped goes when it starts again,
    into both archives;
  - a groupchat message to a room ann is a MUC/Sub subscriber of is
    released into it (the room's archive, her device's MucSub event), and
    one to a room she is not subscribed to is refused `not-allowed` at
    once.

- **`make test-module-deb`** builds the module packages and the patch
  package (`make module-deb`: ejabberd-mod-apush,
  ejabberd-mod-component-iq, ejabberd-mod-schedule,
  ejabberd-mod-client-access, ejabberd-mod-asip, ejabberd-mod-matrix-gw
  and ejabberd-patch-captcha-pow, for a server on ProcessOne's own
  ejabberd 26.09-1 .deb) and installs all but the Matrix gateway's (make
  test-matrix-deb has that one) beside that .deb, installed with apt on Debian
  trixie, then adds what their READMEs ask to the package's default
  configuration (no database to set up). It checks each installs and
  depends on exactly 26.09-1, each version is
  `0~YYYYMMDD.HHMMSS.<hash>+ejabberd26.09` (its module's last commit's
  date and time, so two builds of one day upgrade in order),
  ejabberd starts and each module is loaded,
  and mod_schedule works there on Mnesia (the feature, a message
  released, the carbon, bob's archive, the Telegram redirect through
  `@HOST@`), and mod_client_access there (with `mod_auth_fast` added, as
  its README says): the hibernated phone with its token listed, revoked
  (no token, no resumption), a live session's stream ended, bob refused;
  and mod_asip's registrar (passwords stored SCRAM'ed): the PBX's REGISTER
  over SIP/TCP challenged for the domain's realm and accepted with the
  digest of `peer_password`, a wrong password 401, ann's account 403, the
  release's mod_sip not loaded; and the guests (`auth_method: [mnesia,
  anonymous]`, `anonymous_username: {prefix: guest-, hex: 16}`): a guest
  solving its proof of work gets `guest-<16 hex>`, over SASL2 too (none
  without the proof; bound by Bind 2, no FAST token), a SASL2 stream naming
  no account crashes no hook (`mod_scram_upgrade` loaded), and `ejabberdctl
  register guest-dave` is refused.
  For the patch package (with `captcha_pow: 1` and no `captcha_cmd`): the
  release's twenty-seven beams, `mod_muc_room.hrl` and the xmpp library's
  four beams diverted (thirty-two files),
  ejabberd-mod-apush depending on it, both keyed on the header's change
  (production's pair passes it), the patched ones surviving a reinstall of
  ejabberd 26.09-1, ann making a captcha-protected room and bob's join
  challenged with the proof of work alone, solved, accepted by the room
  and bob in, a MUC/Sub subscribe challenged, solved and answered with
  the room alive after (`xmpp-client.py powroom`), bob back on a new
  resource after his stream ended and rejoining with no new challenge
  (`captcha_grace_period`), his subscribe as an occupant unchallenged and
  answered, the subscriber joining unchallenged, the room alive after them
  and `mod_muc_admin` reading it; the web proof of work at production's
  difficulty (`captcha_pow: 6`, on ProcessOne's own 5443 listener with
  `/captcha` and `/register: mod_register_web` added), Playwright's
  Chromium (`tests/captcha/`, the page's own script its only solver):
  dave's join of a captcha-protected room named the page in body, OOB and
  the form's instructions, solved on a phone's browser (a secure context
  with WebCrypto, no policy violation) and sent from the page, dave in, the
  counter refused when sent again (404); gina's answer, shown on the page,
  pasted into the form and answered in band, gina in; a wrong counter
  refused (401) and carl's join with it `not-authorized`, the page gone
  after (`xmpp-client.py webroom`); hank's in-band registration form naming
  the page in its instructions, the page showing the answer with no Send,
  the answer pasted and hank registered (`webregister`); erin2 registered through
  `mod_register_web`'s page, its form sent once solved, and a POST without
  the proof registering nobody; with `mod_block_strangers` (`captcha:
  true`, `allow_local_users: false`) frank's subscription to ann challenged
  with the page and delivered to ann once solved (`xmpp-client.py
  websub`); with `mod_invites` added, an invitation from `ejabberdctl
  generate_invite` registering ivan the way Conversations 2.21.5 does
  (`xmpp-client.py invitereg`: the `urn:xmpp:ibr-token:0` stream feature,
  the `<preauth/>`, the plain form, its plain submit) at the same
  difficulty, the used token then refused, the form without a token still
  the proof of work, and an invitation for a name (`nina`) filled in and
  registered; then, ejabberd restarted with
  `mod_privilege` and no `mod_component_iq` (as production runs), a
  component's two payload-less results crashing no hook and its plain iqs
  to `conference.<domain>` and the domain answered (`xmpp-client.py
  privcomp`); and the release's files back after `dpkg -r` of the patch
  package with ejabberd-mod-apush (not without); an older patch package
  that also diverts `mod_ping`, then this one over it: the release's
  `mod_ping` back, not diverted, the others still diverted, and nothing
  diverted once it is removed. With
  `FROM_DEBS=<directory>` (production's pair of patch package and
  ejabberd-mod-apush; since 2026-11-23 the a2d824a pair in
  `/data/another-releases/server-2026-11-23/`), the upgrade from it each
  way (the pair first installed with as many diversions as files it
  carries): the new patch package
  alone by `apt install` and by `dpkg -i`, both by one `apt install`, by
  one `dpkg -i`, and by two `dpkg -i` in either order, each ending with
  everything configured and thirty-two diversions (a pair that diverted
  `xmpp_sasl_scram`, before 2026-11-30: the release's file back and no
  diversion left for it). ejabberd-mod-guests and
  ejabberd-mod-tombstones install beside them and `mod_guests` and
  `mod_tombstones` load with the others; carol, unregistered, may not be
  registered again, `list_tombstones` lists her, `remove_tombstone` frees
  the name.
- **`make test-tombstones`** runs the image as `make env` writes it, the
  clients registering in band behind the proof of work. It checks:
  - ann registers, removes her account (XEP-0077) and is refused the name
    again with the conflict saying why;
  - bob, unregistered by ejabberdctl, is refused in band and by
    `ejabberdctl register`;
  - carol, removed, is refused through an invitation, which still serves
    dave;
  - `list_tombstones` lists the three with their times; `remove_tombstone`
    frees bob, who registers again, and a second one says there is none;
  - with `expire` made three seconds (`reload_config`), ann's name is free
    once they are past, and nothing expired is listed.
- **`make test-pep-quota`** runs the image as `make env` writes it, real
  stanzas from `tests/xmpp-client.py`: the admin's PEP (no shaper slows
  it) takes 52 items of 200000 bytes and refuses the 53rd
  (`resource-constraint`, `wait`); an item to the very byte of 10 MiB is
  taken, one more refused; the items there read back; a replace one byte
  larger is refused, smaller and back to the limit taken; a retract makes
  room for one item and no more; a node of one item takes a new id in the
  old one's place, not a bigger one.
- **`make test-admin-api`** runs the image as `make env` writes it and
  calls the API from the server's own loopback, where the sidecars are. No
  credentials (registered_users, status, change_password) and the admin's
  right password by Basic auth are refused; the admin's token with the
  scope `ejabberd:admin` is answered; bob's token, the admin's with
  another scope, a made-up one and a revoked one are refused; ejabberdctl
  still answers.
- **`make test-client-access`** runs the image as `make env` writes it,
  ann's devices each a SASL2 user agent naming its device. It checks:
  - her account's disco#info lists `urn:xmpp:cam:0` to her;
  - her laptop lists four clients: the phone hibernated (its connection
    lost under XEP-0198) and still connected, with a FAST token; the
    tablet not connected, with a token; the desk and the laptop online,
    the laptop with its push registration; live sessions with address
    and resource;
  - revoking the phone ends its token (refused) and its hibernation (a
    password login asking to resume it is told `failed`); revoking the
    tablet its token; revoking the desk ends its stream with a
    `policy-violation` stream error; an unknown id is `item-not-found`;
  - the list after holds the laptop and the phone's new password login;
  - bob may neither list nor revoke her clients; the laptop's own token
    still works.
- **`make test-cluster`** runs two containers of the image as the nodes
  `ejabberd@node-a` and `ejabberd@node-b` on one network, B joined to A
  with `ejabberdctl join_cluster`. It checks the schedule table has a disc
  copy on both; an item submitted on A is listed on B; with A stopped
  before its time, B sends it; with both up an item goes once; and an item
  due while the whole cluster was down goes once when both start again at
  the same moment. Once is counted in bob's offline store (Mnesia, the
  cluster's) and in ann's archives (each node's own SQLite here: a double
  send would show twice).

`tests/xmpp-client.py` is the live tests' client, written with Python's
standard library only.
