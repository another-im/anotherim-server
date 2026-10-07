# anotherim-server: the XMPP server, ready to start

ejabberd 26.09 (ProcessOne's own release, the Debian package) with the two
modules of ours it needs compiled in and one configuration for every
deployment, and a Makefile that builds the image, writes a deployment's
environment and DNS zone, and starts the container.
This is the server the AnotherIM clients (libtacky's hosts) are written
against: registration in band behind a proof of work, the modern login
stack and nothing older, push that knows about calls, STUN/TURN for them.

The repository is `dev.another.im/another-im/anotherim-server`. It was cut
from `another-xmpp-server` (the rig that runs three deployments, the SSO
broker and the gateways) on 2026-10-05, taking only what one plain server
needs. Push is the release's own `mod_push` with our plugin `mod_apush`;
the App Server it publishes to is `apushd` (`dev.another.im/another-im/apushd`).

```
anotherim-server/
  Makefile                       image, tests, env, dns, certs-selfsigned, up/down/logs/status
  ejabberd/
    Dockerfile                   ejabberd 26.09-1 on Debian trixie, the modules compiled with the
                                 release's erl, their eunit suites run in the build
    ejabberd.yml                 the configuration, in the image; what differs per deployment is
                                 macros from the environment
    build-modules.sh             compiles the modules and runs their suites (the Dockerfile's build stage)
    test_runner.erl              runs the suites under cover; starts the ejabberd they test on
  ejabberd_modules/
    mod_apush/                   a plugin for mod_push: what a device is woken for, sealed to its key
    mod_s3_upload/               XEP-0363 into an S3 bucket: presigned PUTs, no bytes through ejabberd
  tests/                         live tests of the image: push.sh, login.sh, and their client
  state/<domain>/                settings.env, secrets.env, dns.zone, certificates (not in git)
```

## What is in the server, and what is not

| | |
|---|---|
| **registration** | XEP-0077 in band, only behind an XEP-0158 SHA-256 hashcash: the release's `mod_register` with `captcha_protected` and the top-level `captcha_pow` (the proof of work we upstreamed, processone/ejabberd#4594, in 26.09; `another-xmpp-server`'s `mod_register_pow` fork is not needed any more). Plus invitations, `mod_invites` (XEP-0401, XEP-0445): a link from a user or the admin registers an account with no proof. `registration_timeout` limits one registration per IP per 600 s. No web form, no image CAPTCHA, no mail. |
| **login** | SASL2 (XEP-0388) with Bind 2 and FAST (XEP-0484, `mod_auth_fast`), SCRAM-SHA-256 and SCRAM-SHA-512 with channel binding as the only password mechanisms (`disable_sasl_mechanisms` drops PLAIN, DIGEST-MD5, SCRAM-SHA-1), passwords stored as those two hashes only, `mod_scram_upgrade` (XEP-0480). The first credential of an account is the random secret the client makes at registration; every session after that is a FAST token per device. A session that logged in with a token may not change the password (`mod_register` refuses it, `not-allowed`), and a password change ends every token, so a device's token is never enough to take the account and the password takes it back from a lost device (below). |
| **push** | The release's `mod_push` and `mod_push_keepalive` do XEP-0357; `mod_apush` hooks into them: a device is woken for an incoming message or call only, the summary (with the contact's or room's name from the user's roster and bookmarks) is sealed to the device's key, calls go to the registrations that take them, muted chats and mentions-only rooms are held, and a grace period holds the other devices while the user is active on one (`ejabberd_modules/mod_apush/README.md`). The App Server is `apushd`, an XEP-0114 component on 127.0.0.1:5347 (the loopback only) as `push.<domain>` with the `COMPONENT_SECRET` from `state/<domain>/secrets.env`. |
| **uploads** | XEP-0363 on `upload.<domain>`, `mod_s3_upload`: a slot is a PUT URL presigned for exactly the size asked and the GET URL, into an S3 bucket run elsewhere (below); 100 MiB at most, local users only. |
| **calls** | ejabberd's own STUN/TURN on 3478 (udp and tcp, relay 49160-49199 udp), `mod_stun_disco` (XEP-0215) handing every client temporary TURN credentials. |
| **carbons** | The release's `mod_carboncopy`, as it is. A note to oneself reaches one's other devices twice (directly and as a `<sent/>` carbon); libtacky folds the two into one, under OMEMO too. Until 2026-10-07 a module of ours, `mod_carboncopy_self`, kept that copy (and announcements' carbons) from being made. |
| **the rest** | stock: MAM on SQLite in the database volume (mnesia is not for an archive; PostgreSQL is a four-option change), MUC on `conference.<domain>`, PEP and bookmarks, avatars, blocking, stream management, client state, ping, vCard (no directory search), host-meta and the WebSocket on 5443, the admin API on the loopback's 5280. |
| **not here, by decision** | FoundationDB, the Matrix, Telegram, mail and SIP gateways, billing, MUC3, the SSO broker and Keycloak (below), the upload store itself and another-xmpp-server's upload module (below), PostgreSQL (the archive's SQLite becomes it past a few thousand users). |

## Build, configure, start

```sh
make image                                            # localhost/anotherim-server:ejabberd; the eunit suites run inside, a red one fails the build
make env DOMAIN=chat.example.org IP=203.0.113.7       # state/chat.example.org/settings.env, and secrets.env the first time
make dns DOMAIN=chat.example.org IP=203.0.113.7 IP6=2001:db8::7   # state/chat.example.org/dns.zone, the records to publish
make certs-selfsigned DOMAIN=chat.example.org         # a rehearsal certificate; a deployment puts certbot's fullchain+privkey at state/<domain>/certs/server.pem
make up DOMAIN=chat.example.org IP=203.0.113.7        # make env, then the container on the host's 5222, 5223, 5269, 5443, 3478 and the relay range
make status DOMAIN=chat.example.org
```

The configuration is `ejabberd/ejabberd.yml`, the same in every
deployment and carried by the image. A deployment is its environment,
ejabberd's `EJABBERD_MACRO_<NAME>` variables in two files the container
gets as `--env-file`:

- `settings.env`, which `make env` rewrites every time:
  - the domain (`DOMAIN`);
  - the TURN relay's public IPv4 address (`IP`);
  - `POW_DIFFICULTY`: hex digits of the hashcash, 6 by default, some 16
    million digests and seconds for a client with the native solver;
  - `REGISTRATION_TIMEOUT`: seconds per IP, or `infinity` for a rehearsal
    that registers several accounts in a row;
  - `UPLOAD_URL`: the upload bucket, `https://upload.<domain>/files/` by
    default.
- `secrets.env` (0600), made once with the component and STUN secrets. The
  upload store's key is added to it by hand (below).

Inside the configuration the domain is a macro where a whole value is the
domain, and the keyword `@DOMAIN@` inside module options such as
`conference.@DOMAIN@`. ejabberd expands neither inside a listener's
`hosts`, so the component listener takes its secret for any component
name; it listens on the loopback only.

`make dns` writes the zone the domain needs:
- A (and AAAA with `IP6`) for the domain and `conference`;
- SRV for clients (`_xmpp-client._tcp` 5222, `_xmpps-client._tcp` 5223);
- SRV for servers (`_xmpp-server._tcp` 5269, for `conference` too);
- SRV for calls (`_stun`/`_turn`, udp and tcp, 3478).

The upload host is the store's, wherever that runs.

The admin account is `admin@<domain>`; `ejabberdctl register admin <domain>
<secret>` inside the container makes it.

The push daemon is `apushd` (its `make image`). Run it in the container's
network namespace (`--network container:anotherim-server-<domain>`) with:
- `push.<domain>` as its component JID;
- 127.0.0.1 and 5347 as the server;
- `EJABBERD_MACRO_COMPONENT_SECRET`'s value from `state/<domain>/secrets.env`
  as the secret.

A reverse proxy on 443 for the WebSocket and the `.well-known` documents is
the deployment's business.

`make test` builds to the test stage only.

## Uploads (XEP-0363)

`mod_s3_upload` (`ejabberd_modules/mod_s3_upload`) answers a slot request
with two URLs and never sees the file: a PUT URL presigned with AWS
Signature Version 4 for exactly the size asked (`Content-Length` is a
signed header, so the store refuses any other size), good for 10 minutes,
and the GET URL the object will have. The key is 128 random bits and the
file's name; nothing in it names the uploader. It is ejabberd-contrib's
module of the same name, fixed: against a real store the original's
signatures failed for an endpoint with a port and for a content type with
a space, its size limit was the client's word, and its keys carried a hash
of the uploader's JID (the module's header lists the differences).

The store is not part of this repository: any S3 store (checked with RustFS
1.0.1 and Garage 2.1) with a bucket at `UPLOAD_URL` (`make env
UPLOAD_URL=...`, path style; by default
`https://upload.<domain>/files/`), reached by the clients over HTTPS with
the `Host` header passed through unchanged (it is signed). The bucket
needs, from whoever runs it:

- a key for the server, as `EJABBERD_MACRO_S3_ACCESS_KEY=` and
  `EJABBERD_MACRO_S3_SECRET=` lines in `state/<domain>/secrets.env`, added
  by hand (ejabberd refuses an empty macro, so `make env` writes neither;
  until they are there uploads fail and the rest works);
- anonymous `s3:GetObject` (the URL is the secret, and OMEMO files are
  encrypted anyway);
- a CORS rule allowing GET, PUT and HEAD from any origin, for the web
  client;
- a lifecycle rule if files should expire; the module keeps nothing.

## Login: no typed passwords

A person never types a JID and a password:

- **registration** is the proof of work. The client makes a long random
  password and keeps it.
- **sessions** run on FAST tokens: each device has its own token from its
  first login.
- **the password** is needed for two things only. It changes the password,
  since a token's session may not. And it takes the account back: a
  password change ends every token, as `make test-login` checks.

Planned, not built yet:
- **QR pairing.** A new device shows a QR code with a one-time key. A
  device already logged in scans it and has a module of ours mint a FAST
  token for the new device (`mod_auth_fast_mnesia:set_token/6` is the
  release's), sealed to that key. The new device collects the token over
  HTTP and logs in with it. The password never leaves the first device.
- **Recovery.** The password itself, shown once at registration as a code
  to write down, so a device need not keep it after pairing.

A Keycloak/OIDC single sign-on (`another-xmpp-server`'s SSO broker) is not
this server's: it would need PLAIN back on.

## Tests

The modules' eunit suites run in the image build against ejabberd 26.09-1
(`make test`): `mod_apush_tests` (the rules on their own, then every path
on an ejabberd started in the test node: enable, messages, names, rooms,
calls, grace, a pending queue, the keepalive) and `mod_s3_upload_tests`
(the signature against AWS's own published example, keys and names, then
disco, slots, limits and access on a running ejabberd); the build fails
below 99 % of either module's lines covered.

Live tests of the image, each in containers of its own:

- `make test-push` (`tests/push.sh`, with apushd):
  - the component port listens on the loopback only;
  - an offline user's push arrives sealed and opens to the sender's name
    from her roster.
- `make test-login` (`tests/login.sh`):
  - a SCRAM login over SASL2 gets a FAST token, and the token logs in;
  - the token's session may not change the password, a password session
    may;
  - after the change only the new password works, and the token no more;
  - the domain reached the services (MUC and upload in disco, the STUN/TURN
    hosts, the admin's commands).

Both use `tests/xmpp-client.py`, a client with nothing but the standard
library.

Checked by hand on 2026-10-05 with a `smoke.test` (difficulty 4,
a self-signed certificate) and another-xmpp-server's `rig/xmpp-probe.py`
against the container's 5223: the node starts and `ejabberdctl register`
makes the admin; `register` solves the hashcash and the account is created
(`registered 9e8c 11281`), a wrong proof is refused (`not-allowed`); the
stream offers SCRAM-SHA-256, SCRAM-SHA-256-PLUS, SCRAM-SHA-512,
SCRAM-SHA-512-PLUS and X-OAUTH2 and no PLAIN (a PLAIN login is refused),
and SASL2 adds HT-SHA-256-ENDP, -EXPR and -NONE with Bind 2, FAST, channel
binding (tls-exporter, tls-server-end-point), stream management and
pre-auth registration inline. The start log's remaining warnings are the
self-signed certificate, `mod_bosh` being recommended beside `mod_host_meta`
(no BOSH here on purpose) and `captcha_cmd` being unset (the image CAPTCHA,
which the proof of work replaces).
