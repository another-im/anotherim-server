# The Telegram gateway

[tackygram](https://dev.another.im/another-im/tackygram) lets the people of
your domain use their Telegram account in their XMPP app: chats, groups, files,
stickers, voice calls. Users of other servers cannot use it.

## Turning it on

1. ```sh
   make env DOMAIN=<domain> IP=<address> WITH_TELEGRAM=yes
   make up  DOMAIN=<domain>
   ```
2. Open TCP 5444 (files) and UDP 50300-50399 (calls).
3. The certificate must name `<domain>` itself, not only `*.<domain>`.
4. **Back up `state/<domain>/tackygram/key`, apart from the volume
   `tackygram`.** The volume holds the users' Telegram sessions, sealed with
   that key. Without it everybody links again. With rootless Podman it reads as
   `podman unshare cat state/<domain>/tackygram/key`.

`make logs` says `connected as telegram.<domain>`. People link their account
in the app, by QR code or phone number; other clients use the commands of
`telegram.<domain>`. No DNS record is needed.

`make env ... WITH_TELEGRAM=no` and `make up` turn it off. The links are kept.

**Login codes** are asked of Telegram sparingly, since each one texts or calls a phone, perhaps a stranger's: 6 a day for one
account, 4 a day for one phone number, 30 an hour and 100 a day in all. A line `TACKYGRAM_LOGIN_CODES=6,4,30,100` in
`state/<domain>/tackygram/env` changes that; `0` is no bound.

## The API id

Telegram wants every program to name itself by an API id and hash. Without
`TELEGRAM_API_ID` and `TELEGRAM_API_HASH` the gateway uses ours, which all such
servers share. Telegram counts and limits by that id, so what one server does
can touch the others: **a large server should have its own**.

Make one at https://my.telegram.org, "API development tools"; a phone number can
have one. Then give both; they are kept:

```sh
make env DOMAIN=<domain> IP=<address> WITH_TELEGRAM=yes TELEGRAM_API_ID=<id> TELEGRAM_API_HASH=<hash>
make up  DOMAIN=<domain>
```

`make show DOMAIN=<domain>` says whether the deployment runs on ours or on your
own. Back to ours: take the lines `TG_API_ID` and `TG_API_HASH` out of
`state/<domain>/tackygram/env`, then `make env` and `make up`.

The gateway itself asks nobody to link again when the id changes. Whether Telegram
keeps sessions made under another id is not documented and was not tried: change
it early, or at a time when people can link again.

## The version

The gateway of this release is tackygram 0.7. A deployment
that has 0.6 keeps it until you give the newer name: back up the volume
`tackygram` and its key, then
`make env ... TACKYGRAM_IMAGE=dev.another.im/another-im/tackygram:0.7` and
`make up`. From 0.7-rc3 on no setting has changed.

Its own pages: [what is bridged and what is not](https://dev.another.im/another-im/tackygram/src/tag/v0.7/docs/features.md),
[running it](https://dev.another.im/another-im/tackygram/src/tag/v0.7/docs/running.md) with all its settings.

## What it may do

The server gives the name `telegram.<domain>`, and no other, rights over your
users' accounts (XEP-0356): it puts Telegram contacts into their contact list,
adds messages they wrote in Telegram's own apps, keeps the two block lists the
same, and adds their groups as bookmarks. Where another app made the bookmarks
keep too few, it may make them keep more. It may also upload files. Of a user's
other personal data on the server, the OMEMO device list for one, it can change
nothing.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| groups | appear by themselves | appear by themselves | appear by themselves; with tackygram 0.6 as invitations, each to be accepted |

On Openfire `make env` tells the version by the image's tag. A tag that says
none, such as `latest`, is taken for 0.6: a newer gateway then sends
invitations. An image given by its digest alone, or one of this machine
(`localhost/...`), is taken for 0.7 or newer: give 0.6 by its tag, or its
groups are lost without a word.

On Prosody with tackygram 0.6, somebody whom a user has refused as a contact can
see that user online again after the gateway's next change to the contact list.
0.7 mends it.

On a server that does not give these rights, a stock Prosody for one: messages
from your other Telegram devices do not arrive, contacts appear when you write
to them, groups come as invitations, and the block lists are apart.

## Files

The gateway serves Telegram's files itself, at
`https://<domain>:5444/tg/...`, and stores none on the server.
`TELEGRAM_HTTPS_PORT` changes the port. The service `tackygram-tls` hands it
the server's certificate and looks for a new one every hour. When its log says
"no certificate for <domain> with its key yet", the gateway copies files into
the uploads instead.

**A link is the only key to its file, and is good for a year.** No log of yours
should hold such links. ejabberd writes them only at `loglevel: debug`.

## Calls

| setting of `make env` | what it does | default |
|---|---|---|
| `TELEGRAM_CALL_PORTS=min-max` | the UDP ports. A call takes one or two, so they bound the calls at once | `50300-50399` |
| `TELEGRAM_CALL_IP` | the public address the calls announce, or several by commas. Give it at every `make env` | `IP` |
| `TELEGRAM_CALL_STUN` | the STUN server; empty for none | `stun:<domain>:3478` |
| `ENABLE_TELEGRAM_TEST=yes` | Telegram's test servers, for test accounts; empty turns it off | off |

`make env` refuses ports that something else uses. Telegram's side of a call
needs nothing opened. Calls between different networks were never tried.

Any other setting of tackygram goes as a `KEY=value` line into
`state/<domain>/tackygram/env`; `make env` keeps it.

## Behind nginx, beside an ejabberd of your own

There the gateway is started by hand, with `-http-listen 127.0.0.1:5380` and
`-proxy-url https://<host>/tg/`. In the server block of that host:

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

Keep every line. Without `X-Real-IP` all users share one limit, and a client
may name any address. Without `access_log off` nginx writes the links into its
log. The others let long transfers through in one piece.

## Trying it without Telegram

The gateway has a fake Telegram inside. With a file `fake.yaml`:

```yaml
# fake.yaml
services:
  tackygram:
    # -host is the server's name; with Openfire the port is "5347"
    command: [-data, /var/lib/tackygram, -host, ejabberd, -port, "5350", -engine-args, -fake]
```

```sh
COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' state/<domain>/compose.env):fake.yaml \
    make up DOMAIN=<domain>   # the deployment's own files, and yours last
```

Link by QR code, or by the phone `+15550000000` with the code `12345`. The
contact `@alice` answers with an echo.
