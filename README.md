# anotherim-server: the XMPP server, ready to start

ejabberd 26.09 (ProcessOne's own release, the Debian package) with the two
modules of ours it needs compiled in, one configuration template rendered
per domain, and a Makefile that builds the image and starts the container.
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
  Makefile                       image, test, render, certs-selfsigned, up/down/logs/status
  ejabberd/
    Dockerfile                   ejabberd 26.09-1 on Debian trixie, the modules compiled with the
                                 release's erl, their eunit suites run in the build
    ejabberd.yml.in              the configuration template (@DOMAIN@ and three more placeholders,
                                 two secrets as macros from the environment)
    render.sh                    the template -> state/<domain>/ejabberd.yml, + ejabberd.env once
    build-modules.sh             compiles the modules and runs their suites (the Dockerfile's build stage)
    test_runner.erl              runs the suites under cover; starts the ejabberd they test on
  ejabberd_modules/
    mod_apush/                   a plugin for mod_push: what a device is woken for, sealed to its key
    mod_s3_upload/               XEP-0363 into an S3 bucket: presigned PUTs, no bytes through ejabberd
  state/<domain>/                rendered configuration, secrets, certificates (not in git)
```

## What is in the server, and what is not

| | |
|---|---|
| **registration** | XEP-0077 in band, only behind an XEP-0158 SHA-256 hashcash: the release's `mod_register` with `captcha_protected` and the top-level `captcha_pow` (the proof of work we upstreamed, processone/ejabberd#4594, in 26.09; `another-xmpp-server`'s `mod_register_pow` fork is not needed any more). Plus invitations, `mod_invites` (XEP-0401, XEP-0445): a link from a user or the admin registers an account with no proof. `registration_timeout` limits one registration per IP per 600 s. No web form, no image CAPTCHA, no mail. |
| **login** | SASL2 (XEP-0388) with Bind 2 and FAST (XEP-0484, `mod_auth_fast`), SCRAM-SHA-256 and SCRAM-SHA-512 with channel binding as the only password mechanisms (`disable_sasl_mechanisms` drops PLAIN, DIGEST-MD5, SCRAM-SHA-1), passwords stored as those two hashes only, `mod_scram_upgrade` (XEP-0480). The first credential of an account is the random secret the client makes at registration and keeps in its keychain; every session after that is a FAST token per device. "No jid+password" cannot be literal (FAST needs a first credential, and RFC 6120 SASL1 cannot be switched off in ejabberd), but no human-typed password is ever needed or accepted in plain. |
| **push** | The release's `mod_push` and `mod_push_keepalive` do XEP-0357; `mod_apush` hooks into them: a device is woken for an incoming message or call only, the summary (with the contact's or room's name from the user's roster and bookmarks) is sealed to the device's key, calls go to the registrations that take them, muted chats and mentions-only rooms are held, and a grace period holds the other devices while the user is active on one (`ejabberd_modules/mod_apush/README.md`). The App Server is `apushd`, an XEP-0114 component on 127.0.0.1:5347 (the loopback only) as `push.<domain>` with the `COMPONENT_SECRET` from `state/<domain>/ejabberd.env`. |
| **uploads** | XEP-0363 on `upload.<domain>`, `mod_s3_upload`: a slot is a PUT URL presigned for exactly the size asked and the GET URL, into an S3 bucket run elsewhere (below); 100 MiB at most, local users only. |
| **calls** | ejabberd's own STUN/TURN on 3478 (udp and tcp, relay 49160-49199 udp), `mod_stun_disco` (XEP-0215) handing every client temporary TURN credentials. |
| **carbons** | The release's `mod_carboncopy`, as it is. A note to oneself reaches one's other devices twice (directly and as a `<sent/>` carbon); libtacky folds the two into one, under OMEMO too. Until 2026-10-07 a module of ours, `mod_carboncopy_self`, kept that copy (and announcements' carbons) from being made. |
| **the rest** | stock: MAM on SQLite in the database volume (mnesia is not for an archive; PostgreSQL is a four-option change), MUC on `conference.<domain>`, PEP and bookmarks, avatars, blocking, stream management, client state, ping, vCard (no directory search), host-meta and the WebSocket on 5443, the admin API on the loopback's 5280. |
| **not here, by decision** | FoundationDB, the Matrix, Telegram, mail and SIP gateways, billing, MUC3, the SSO broker and Keycloak (below), the upload store itself and another-xmpp-server's upload module (below), PostgreSQL (the archive's SQLite becomes it past a few thousand users). |

## Build, render, start

```sh
make image                              # localhost/anotherim-server:ejabberd; the eunit suites run inside, a red one fails the build
make render DOMAIN=chat.example.org     # state/chat.example.org/ejabberd.yml and, once, ejabberd.env with the two secrets
make certs-selfsigned DOMAIN=chat.example.org   # a rehearsal certificate; a deployment puts certbot's fullchain+privkey at state/<domain>/certs/server.pem
make up DOMAIN=chat.example.org         # the container, on the host's 5222, 5223, 5269, 5443, 3478 and the relay range
make status DOMAIN=chat.example.org
```

`render` takes `POW_DIFFICULTY` (hex digits of the hashcash, 6 by default:
some 16 million digests, seconds for a client with the native solver),
`REGISTRATION_TIMEOUT` (seconds per IP, or `infinity` for a rehearsal that
registers several accounts in a row), `TURN_IP` (the relay's address,
the default route's source address by default) and `UPLOAD_URL` (the
upload bucket, `https://upload.<domain>/files/` by default). The admin account is `admin@<domain>`;
`ejabberdctl register admin <domain> <secret>` inside the container makes
it.

The push daemon is `apushd` (its `make image`); run it in the container's
network namespace (`--network container:anotherim-server-<domain>`) with
`push.<domain>` as its component JID, 127.0.0.1 and 5347 as the server and
`EJABBERD_MACRO_COMPONENT_SECRET`'s value from `state/<domain>/ejabberd.env`
as the secret. A reverse proxy on 443 for the WebSocket and the
`.well-known` documents is the deployment's business, as is the DNS: A/AAAA
for the domain, `conference.` and the upload store's host, SRV `_xmpp-client._tcp` and
`_xmpps-client._tcp` (5222, 5223), `_xmpp-server._tcp` (5269), `_stun._udp`
and `_turn._udp` (3478).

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
1.0.1 and Garage 2.1) with a bucket at `UPLOAD_URL` (`make render
UPLOAD_URL=...`, path style and ending in `/`; by default
`https://upload.<domain>/files/`), reached by the clients over HTTPS with
the `Host` header passed through unchanged (it is signed). The bucket
needs, from whoever runs it:

- a key for the server, as `EJABBERD_MACRO_S3_ACCESS_KEY` and
  `EJABBERD_MACRO_S3_SECRET` in `state/<domain>/ejabberd.env` (render.sh
  does not invent these; until they are there uploads fail and the rest
  works);
- anonymous `s3:GetObject` (the URL is the secret, and OMEMO files are
  encrypted anyway);
- a CORS rule allowing GET, PUT and HEAD from any origin, for the web
  client;
- a lifecycle rule if files should expire; the module keeps nothing.

## Open: SSO

Not in the default server. ejabberd has no OIDC SASL mechanism and no
OAUTHBEARER; `X-OAUTH2` takes ejabberd's own tokens only. The broker-less
option is `auth_method: jwt` (a Keycloak-issued JWT as the PLAIN password,
then FAST), which needs PLAIN back on and accounts provisioned by hand. The
brokered option is `another-xmpp-server`'s `sso-broker` deployment kind,
which exists. Either is a second kind of deployment, not this one; the
default stays proof of work + random secret + FAST.

## Tests

The modules' eunit suites run in the image build against ejabberd 26.09-1
(`make test`): `mod_apush_tests` (the rules on their own, then every path
on an ejabberd started in the test node: enable, messages, names, rooms,
calls, grace, a pending queue, the keepalive) and `mod_s3_upload_tests`
(the signature against AWS's own published example, keys and names, then
disco, slots, limits and access on a running ejabberd); the build fails
below 99 % of either module's lines covered. `render.sh` checks a rendered
configuration for unsubstituted placeholders and for every macro having a
value.

Checked by hand on 2026-10-05 with a rendered `smoke.test` (difficulty 4,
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
