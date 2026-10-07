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
    mod_carboncopy_self/         a plugin for mod_carboncopy: no carbon of a note to self or an announcement
  state/<domain>/                rendered configuration, secrets, certificates (not in git)
```

## What is in the server, and what is not

| | |
|---|---|
| **registration** | XEP-0077 in band, only behind an XEP-0158 SHA-256 hashcash: the release's `mod_register` with `captcha_protected` and the top-level `captcha_pow` (the proof of work we upstreamed, processone/ejabberd#4594, in 26.09; `another-xmpp-server`'s `mod_register_pow` fork is not needed any more). Plus invitations, `mod_invites` (XEP-0401, XEP-0445): a link from a user or the admin registers an account with no proof. `registration_timeout` limits one registration per IP per 600 s. No web form, no image CAPTCHA, no mail. |
| **login** | SASL2 (XEP-0388) with Bind 2 and FAST (XEP-0484, `mod_auth_fast`), SCRAM-SHA-256 and SCRAM-SHA-512 with channel binding as the only password mechanisms (`disable_sasl_mechanisms` drops PLAIN, DIGEST-MD5, SCRAM-SHA-1), passwords stored as those two hashes only, `mod_scram_upgrade` (XEP-0480). The first credential of an account is the random secret the client makes at registration and keeps in its keychain; every session after that is a FAST token per device. "No jid+password" cannot be literal (FAST needs a first credential, and RFC 6120 SASL1 cannot be switched off in ejabberd), but no human-typed password is ever needed or accepted in plain. |
| **push** | The release's `mod_push` and `mod_push_keepalive` do XEP-0357; `mod_apush` hooks into them: a device is woken for an incoming message or call only, the summary (with the contact's or room's name from the user's roster and bookmarks) is sealed to the device's key, calls go to the registrations that take them, muted chats and mentions-only rooms are held, and a grace period holds the other devices while the user is active on one (`ejabberd_modules/mod_apush/README.md`). The App Server is `apushd`, an XEP-0114 component on 127.0.0.1:5347 (the loopback only) as `push.<domain>` with the `COMPONENT_SECRET` from `state/<domain>/ejabberd.env`. |
| **calls** | ejabberd's own STUN/TURN on 3478 (udp and tcp, relay 49160-49199 udp), `mod_stun_disco` (XEP-0215) handing every client temporary TURN credentials. |
| **carbons** | The release's `mod_carboncopy` does XEP-0280; `mod_carboncopy_self` hooks into it so that a message to one's own bare JID (the Dino-under-OMEMO duplicate) and an announcement from the server get no carbons (its README). |
| **the rest** | stock: MAM on SQLite in the database volume (mnesia is not for an archive; PostgreSQL is a four-option change), MUC on `conference.<domain>`, PEP and bookmarks, avatars, blocking, stream management, client state, ping, vCard (no directory search), host-meta and the WebSocket on 5443, the admin API on the loopback's 5280. |
| **not here, by decision** | FoundationDB, the Matrix, Telegram, mail and SIP gateways, billing, MUC3, the SSO broker and Keycloak (below), another-xmpp-server's upload module (below), PostgreSQL (the archive's SQLite becomes it past a few thousand users). |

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
registers several accounts in a row) and `TURN_IP` (the relay's address,
the default route's source address by default). The admin account is `admin@<domain>`;
`ejabberdctl register admin <domain> <secret>` inside the container makes
it.

The push daemon is `apushd` (its `make image`); run it in the container's
network namespace (`--network container:anotherim-server-<domain>`) with
`push.<domain>` as its component JID, 127.0.0.1 and 5347 as the server and
`EJABBERD_MACRO_COMPONENT_SECRET`'s value from `state/<domain>/ejabberd.env`
as the secret. A reverse proxy on 443 for the WebSocket and the
`.well-known` documents is the deployment's business, as is the DNS: A/AAAA
for the domain and `conference.`, SRV `_xmpp-client._tcp` and
`_xmpps-client._tcp` (5222, 5223), `_xmpp-server._tcp` (5269), `_stun._udp`
and `_turn._udp` (3478).

`make test` builds to the test stage only.

## Open: uploads (XEP-0363)

Not in this first cut. The ask is "proxy HTTP uploads and downloads to an
S3-like local store, no quotas, no self/not-self". ejabberd-contrib's
`mod_s3_upload` is exactly that shape with no code of ours: one S3
endpoint, access key and bucket, a max size, presigned PUT URLs with a
TTL, the object URL as the GET; no byte passes through ejabberd, and the
bucket (RustFS or MinIO behind nginx on an upload subdomain) is the store.
It is installed into the release with `ejabberdctl module_install
mod_s3_upload`, which the Dockerfile can do at build time. The alternative
is `another-xmpp-server`'s `mod_cloud_upload` (730 lines), whose slots are
one call to the `another-cloud-storage` front -- the component that would
have to come along, with its quotas and classes, which is what the ask
removes. Recommendation: `mod_s3_upload`; decide, and it is one Dockerfile
step and one `modules:` block.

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
calls, grace, a pending queue, the keepalive) and `mod_carboncopy_self_tests`
(the rules, then the hook folds on an ejabberd with the release's
`mod_carboncopy` and `mod_mam`: which sessions get which carbons, and that
the marker never reaches a client or the archive); the build fails below
99 % of either module's lines covered. `render.sh` checks a rendered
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
