# anotherim-server

The XMPP server for the AnotherIM clients: ejabberd 26.09 (ProcessOne's
release) with two modules of ours, one configuration for every deployment,
and a Makefile that builds the image, writes a deployment's environment and
DNS zone, and starts the container.

```
anotherim-server/
  Makefile                 image, tests, env, dns, certs-selfsigned, up/down/logs/status
  ejabberd/
    Dockerfile             ejabberd 26.09-1 on Debian trixie; the modules compiled with the
                           release's erl, their tests run in the build
    ejabberd.yml           the configuration, carried by the image
    build-modules.sh       compiles the modules and runs their tests
    test_runner.erl        runs the tests under cover; starts the ejabberd they test on
  ejabberd_modules/
    mod_apush/             what a device is woken for, sealed to its key (a mod_push plugin)
    mod_s3_upload/         file upload into an S3 bucket
  tests/                   live tests of the image and their client
  state/<domain>/          a deployment's settings, secrets, zone and certificate (not in git)
```

## What the server does

| | |
|---|---|
| **registration** | In band (XEP-0077) behind a proof of work: an XEP-0158 SHA-256 hashcash, `captcha_pow` with `mod_register`. Invitations (XEP-0401, XEP-0445) register without one. One registration per IP per `REGISTRATION_TIMEOUT`. |
| **login** | SASL2 (XEP-0388) with Bind 2 and FAST tokens (XEP-0484); SCRAM-SHA-256 and -512, with channel binding, are the only password mechanisms, and passwords are stored only as those hashes. See "Login" below. |
| **push** | XEP-0357 by `mod_push`, with `mod_apush` deciding each push: an incoming message or call only, the summary sealed to the device's key and naming the contact or room as the user's roster and bookmarks do; muted chats, mentions-only rooms and a grace period while the user is active elsewhere are held. The App Server is [apushd](https://dev.another.im/another-im/apushd). Details: `ejabberd_modules/mod_apush/README.md`. |
| **uploads** | XEP-0363 on `upload.<domain>` by `mod_s3_upload`, into an S3 bucket run elsewhere. See "Uploads" below. |
| **calls** | STUN and TURN on 3478 (udp and tcp, relay ports 49160-49199 udp); `mod_stun_disco` (XEP-0215) gives every client temporary TURN credentials. |
| **the rest** | Message archive (MAM) in SQLite, MUC on `conference.<domain>`, PEP and bookmarks, carbons, avatars, blocking, stream management, client state, vCard, the WebSocket and host-meta on 5443, the admin API on the loopback's 5280. |

Everything but the archive is in mnesia. Past a few thousand users the
archive moves to PostgreSQL: `sql_type: pgsql` and its connection options.

## Running a server

```sh
make image                                                       # localhost/anotherim-server:ejabberd
make env  DOMAIN=chat.example.org IP=203.0.113.7                 # state/<domain>/settings.env, and secrets.env once
make dns  DOMAIN=chat.example.org IP=203.0.113.7 IP6=2001:db8::7 # state/<domain>/dns.zone
make up   DOMAIN=chat.example.org IP=203.0.113.7                 # the container
make status DOMAIN=chat.example.org
```

`IP` is the server's public IPv4 address: the TURN relay's, and the zone's.
Put the domain's certificate (certbot's fullchain and private key in one
file) at `state/<domain>/certs/server.pem`; `make certs-selfsigned` makes a
throwaway one for trying things out.

### Configuration

`ejabberd/ejabberd.yml` is the same everywhere. A deployment is ejabberd's
`EJABBERD_MACRO_<NAME>` variables in two files the container gets:

- `settings.env`, rewritten by every `make env`:

  | variable | | default |
  |---|---|---|
  | `DOMAIN` | the XMPP domain | required |
  | `IP` | the TURN relay's address | required |
  | `POW_DIFFICULTY` | hashcash hex digits; 6 is a few seconds for a client | 6 |
  | `REGISTRATION_TIMEOUT` | seconds between registrations per IP, or `infinity` | 600 |
  | `UPLOAD_URL` | the upload bucket, path style | `https://upload.<domain>/files/` |

- `secrets.env` (0600), made once with the component and STUN secrets. The
  upload store's key is added to it by hand (see "Uploads").

In the configuration the domain is the macro `XMPP_DOMAIN` where a whole
value is the domain, and the keyword `@DOMAIN@` inside module options. A
listener's `hosts` takes neither, so the component listener accepts its
secret for any component name. It listens on 127.0.0.1 only.

### DNS

`make dns` writes the records the domain needs:

- A, and AAAA with `IP6`, for the domain and `conference`;
- SRV for clients (`_xmpp-client._tcp` 5222, `_xmpps-client._tcp` 5223);
- SRV for servers (`_xmpp-server._tcp` 5269, also for `conference`);
- SRV for calls (`_stun` and `_turn`, udp and tcp, 3478).

The upload host points at the store.

### Ports

`make up` publishes these on the host:

- 5222 and 5223 for clients (STARTTLS and direct TLS);
- 5269 for other servers;
- 5443 for the WebSocket and the `.well-known` documents;
- 3478 udp and tcp for STUN and TURN, with the relay range 49160-49199 udp.

The component port 5347 and the admin API on 5280 stay inside the container.
A reverse proxy on 443 is the deployment's choice.

### Push

Run apushd in the server container's network namespace
(`--network container:anotherim-server-<domain>`) with:

- `push.<domain>` as its component JID;
- 127.0.0.1:5347 as the server;
- `EJABBERD_MACRO_COMPONENT_SECRET` from `state/<domain>/secrets.env` as the
  secret.

### The admin

`admin@<domain>` is the admin. To create the account, run
`ejabberdctl register admin <domain> <password>` in the container.

## Login

Nobody types a JID and a password.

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

A client asks `upload.<domain>` for a slot and gets two URLs:

- **PUT:** signed with AWS Signature Version 4 for exactly the size asked
  (`Content-Length` is signed, so the store refuses any other size) and good
  for 10 minutes;
- **GET:** where the file will be.

The file never passes through ejabberd. Its key is 128 random bits followed
by the file's name; nothing in it names the uploader. The limit is 100 MiB,
for local users.

The store is any S3 service with a bucket at `UPLOAD_URL`, reached over
HTTPS with the `Host` header passed through unchanged, since it is signed.
It has been tried with RustFS and Garage. The bucket needs:

- **A key for the server.** Add `EJABBERD_MACRO_S3_ACCESS_KEY=` and
  `EJABBERD_MACRO_S3_SECRET=` lines to `state/<domain>/secrets.env`. Until
  they are there, uploads fail and everything else works; ejabberd refuses
  an empty value, so `make env` leaves them out.
- **Anonymous `s3:GetObject`.** The URL is the secret, and OMEMO files are
  encrypted.
- **A CORS rule** allowing GET, PUT and HEAD from any origin, for the web
  client.
- **A lifecycle rule,** if files should expire.

## Tests

```sh
make test         # the modules' tests, in the image build
make test-push    # live: a push end to end, with apushd's image
make test-login   # live: tokens, the password rule, the configuration
```

- **`make test`.** The modules' eunit suites run against the release while
  the image builds, and fail the build below 99 % of either module's lines
  covered.
  - `mod_apush_tests` checks the rules, then every path on a running
    ejabberd.
  - `mod_s3_upload_tests` checks the signature against AWS's published
    example, keys and names, then disco, slots, limits and access.
- **`make test-push`** starts the image with apushd beside it. It checks
  that the component port is on the loopback only. Then an offline user's
  push must arrive sealed and open, with her key, to the sender's name as
  her roster has it, and without the message's text.
- **`make test-login`** checks:
  - a password login gets a FAST token, and the token logs in;
  - the token's session may not change the password, and a password
    session may;
  - afterwards only the new password works, and not the old token;
  - the domain reached the services: MUC and upload in disco, the STUN/TURN
    hosts, the admin's commands.

The live tests use `tests/xmpp-client.py`, a client written with Python's
standard library only.
