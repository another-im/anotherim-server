# ntfy: pushes for Android without Google

Android phones without Google's services get their pushes through a
[UnifiedPush](https://unifiedpush.org) app. The best known is
[ntfy](https://ntfy.sh), and it needs a server. `NTFY=1` runs one for your
people, beside any of the three servers. It is off by default. Without it they
can use any other ntfy server, or let our app stay connected.

## Turning it on

```sh
make env   DOMAIN=<domain> IP=<address> NTFY=1
make dns   DOMAIN=<domain> IP=<address>       # ntfy.<domain>: enter it
make up    DOMAIN=<domain>
make check DOMAIN=<domain>
```

It listens on the host's loopback, port 5451. Put your TLS proxy in front, as
for [uploads](uploads.md), with a certificate for `ntfy.<domain>`. With nginx:

```nginx
server {
    listen 443 ssl;
    server_name ntfy.chat.example.org;
    ssl_certificate     /etc/letsencrypt/live/ntfy.chat.example.org/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/ntfy.chat.example.org/privkey.pem;
    location / {
        proxy_pass http://127.0.0.1:5451;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;   # the limits go by it
        proxy_set_header Upgrade $http_upgrade;          # WebSocket
        proxy_set_header Connection "upgrade";
        proxy_buffering off;                             # a push goes out at once
        proxy_read_timeout 3m;                           # the phones stay connected
    }
}
```

Another proxy must do the same: WebSocket, no buffering, and the client's real
address last in `X-Forwarded-For`. Without the address all phones share one
limit.

**An account for each person.** Nobody receives anything without one:

```sh
dc() { docker compose --env-file state/<domain>/compose.env "$@"; }
dc exec ntfy ntfy user add ann              # asks for a password
dc exec ntfy ntfy access ann 'up*' read-write
```

`ntfy user del ann` in place of `ntfy user add ann` takes it away.

| setting of `make env` | what it does | default |
|---|---|---|
| `NTFY` | 1 or 0, at any time | 0 |
| `NTFY_PORT` | its port on the host's loopback | 5451 |
| `NTFY_ACCOUNTS` | 0: no accounts, and strangers can use it too (below) | 1 |
| `NTFY_IMAGE` | another image | ntfy's own, 2.39.0 by digest |

## On the phone

1. Install ntfy from F-Droid. In its settings set the default server to
   `https://ntfy.<domain>`, and under "Manage users" add that server with the
   name and password you were given. Let it run in the background.
2. In our app: Settings, Notifications, "Push through": ntfy. If ntfy is the
   only such app and the phone has no Google services, it is chosen by itself.
3. Do this before other apps register: an app keeps the server it registered
   with.

## The server must reach it too

Our push service sends to `https://ntfy.<domain>/` like everybody else. It
refuses private addresses, so that nobody can point it into your network. On a
rented server this just works. Behind a home router, the router must lead its
own public address back in ("hairpin NAT").

From apushd 0.6-rc3 on, `ntfy.<domain>` may have a private address, for this one
name and port 443. That is what a network without the internet needs. `make
env` already writes the setting, `privateHost`; restart apushd once after
`NTFY=1`. **The apushd of this release,
0.6.0-rc2, does not know it: with a private address no push arrives.**

The proxy's certificate must be from a public authority: apushd knows no other.

Our app gets no push through it with `PUSH_SERVICE=fpush` or empty: it needs our
[push service](push.md#which-push-service), apushd.

## What strangers can do

ntfy is a message board for anybody by default. This one takes pushes alone.

- Nothing can be written but to topics that begin with `up`, which UnifiedPush
  uses. No sign-up, web page, files, mail or calls.
- Anybody may write to such a topic: push services have no account there. Only
  your people can read, so strangers cannot pass anything to each other. Who
  knew a person's topic could send junk there, which the app throws away.
- An account reads every such topic. The names are random, and only the phone
  and its push services know them.
- `NTFY_ACCOUNTS=0` spares people the name and password. Then strangers can use
  your ntfy for their own phones, and pass each other short texts.
- ntfy asks nobody outside for anything.

## What it sees and keeps

ntfy sees each push, the phone's address, the sender's address and when.
**Pushes of our app are sealed, and ntfy cannot read them; what other apps and
services send may be plain, and then it can.**

- A push for a phone that is offline waits 12 hours, then it is gone. The
  messages themselves are on your server and come when the app opens.
- **A phone that was off for more than four days** gets no pushes of new
  messages after it is on again, until our app is opened once. ntfy ended the
  registration, and the app registers again each time it signs in.
- All this and the accounts are in the volume `ntfy`.
  [The backup](update-backup.md) takes it along.
- `NTFY=0` stops it, and the volume stays. The phones' registrations point at
  it, so the people have to choose another way in the app.

In a cluster it runs once, on the host with `PARTS_HERE=1`; the proxy must lead
there.

## Not tried

- The ntfy app itself on a phone. The tests use a stand-in that listens as the
  app does, by WebSocket and by its JSON stream.
- Proxies other than nginx.

The image is Philipp Heckel's own (Apache-2.0 or GPL-2.0), unchanged.
