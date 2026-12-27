# The Matrix gateway

**It is not in this release.** `make env` answers `WITH_MATRIX=yes` with "not
available yet", unless you name an image of your own (`MATRIGRAM_IMAGE=`). This page
is for who tries that; the gateway is to come with the next release.

[matrigram](https://dev.another.im/another-im/matrigram) lets the people of your
domain talk to Matrix users in their XMPP app: chats, rooms, files, voice calls
between two. It is no server for Matrix apps: nobody logs in to it with Element.

**XMPP and Matrix have one domain**, the deployment's `DOMAIN`:

| who | in XMPP | on Matrix |
|---|---|---|
| ann, of yours | `ann@example.org` | `@ann:example.org` |
| bob, of another Matrix server | `bob%example.com@matrix.example.org` | `@bob:example.com` |
| a room there | `#garden%example.com@matrix.example.org` | `#garden:example.com` |

`matrix.example.org` is an address inside XMPP, for the people and rooms of other
Matrix servers. None of yours has it in an address, on either side.

In Dino and Conversations people have to turn OMEMO off for such a chat, or nothing is sent.

**There is no encryption between the two sides yet.** Messages of an encrypted
Matrix chat cannot be read here, and what your users write to Matrix goes there
unencrypted. What else is missing: matrigram's `docs/release-0.1.md`.

## Turning it on

1. A domain that has a Matrix server already cannot use it: a domain has one.
2. ```sh
   make env DOMAIN=<domain> IP=<address> WITH_MATRIX=yes
   make up  DOMAIN=<domain>
   ```
3. Open TCP 8448. Other Matrix servers look for `<domain>:8448` by themselves, and
   your users' apps fetch Matrix files from it. Nothing else is needed: no DNS
   record beside the domain's own, no page on your web site. If
   `https://<domain>/.well-known/matrix/server` is there, it must say
   `{"m.server": "<domain>:8448"}`, and on one host an SRV record `_matrix-fed._tcp` or
   `_matrix._tcp` must go: they are asked first.
4. The certificate must name `<domain>` itself, not only `*.<domain>`.
5. **Back up the volume `matrigram`.** It holds the signing key: without it the
   domain is a stranger to every Matrix server, for good. It also holds the text
   of the messages, unencrypted, as the server's own database does.

`make logs` says `the XMPP server is there`. `make env ... WITH_MATRIX=no` and
`make up` turn it off; the volume stays.

**Every account can be found from Matrix** by who guesses its address. With
`MATRIX_ACCOUNTS=known` at `make env` only accounts that have used the gateway are
there. One person hides by removing the registration with `matrix.<domain>` in the
app.

## Before you rely on it

- **Tried only in a network of our own**, with a certificate authority of our own, against Synapse and Element Web. Never
  tried: a public certificate, being found over the internet, any other Matrix server, large public rooms.
- A Matrix server that means ill can hold up a room it knows, for up to 100 seconds a minute; the messages then arrive. The
  log names that server: block its address at the firewall.
- With **rootless** Podman or Docker the gateway sees every server at one address. Then one stranger can take all its
  connections, and other Matrix servers do not get through. `make env` warns.
- It listens on IPv4. A Matrix server that has only IPv6 does not reach it.

## Files

A link to the server's own uploads (`UPLOAD_URL`) becomes a file in Matrix, so
the uploads must work ([uploads.md](uploads.md)); every other link stays a text.
Matrix files are links to `https://<domain>:8448/...`, good for 30 days, for
whoever has them. The gateway keeps no file.

## The rest

- It talks to every Matrix server; `ENABLE_FEDERATION=no` or a list is refused beside
  it unless `ENABLE_MATRIX_FEDERATION=yes` says that this is meant.
- With `DOMAINS` it serves the first one; the others have none.
- **In a [cluster](cluster.md)** one gateway runs for all nodes, on the host with `ENABLE_CLUSTER_PARTS=yes`; when its node dies it
  connects to another. `<domain>` is every node there, so that host has the name `matrix.<domain>` in DNS, and SRV records
  send Matrix servers to it, `_matrix-fed._tcp` and for older ones `_matrix._tcp`: `make dns` on that host prints them.
  Matrix servers check the certificate for `<domain>`; your users' apps, which fetch files there, for `matrix.<domain>`: it
  names both. A `/.well-known/matrix/server` on your web site, if there is one, says `matrix.<domain>:8448` then. People stay
  `@ann:<domain>`.
- `state/<domain>/matrigram/config.json` is written anew by every `make env`.
- A new certificate is handed over within the hour, and taken without a new start.
- The older gateway inside ejabberd (`MATRIX_GW=1`) is gone, and nothing of it is taken over: matrigram is a new server
  with a new key and an empty store, so rooms on other servers do not know your users any more. `make env` says once that a
  deployment had it. Its key in `secrets.env` (`MATRIX_KEY`) and its table `matrix_gw` are left alone.
