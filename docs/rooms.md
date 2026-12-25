# Rooms

`conference.<domain>` has ordinary XMPP rooms (XEP-0045) that every client
knows. [MUX](https://dev.another.im/another-im/mux) adds group rooms: text,
voice and feed channels in one room, members, roles and invite links. An
ordinary client joins a text channel as it joins any room.

In an encrypted private room Psi 2.1 reads what Conversations and Dino write,
but cannot write there itself: in rooms it encrypts only by OMEMO's newer form,
which those two do not have. That is Psi's own limit, on any server.

| choice | `conference.<domain>` | `mux.<domain>` |
|---|---|---|
| nothing (`ROOMS=muc`) | the server's own rooms | none |
| `MUX=1` | the server's own rooms | MUX |
| `ROOMS=mux` | MUX | none |

**`ROOMS` is fixed once the deployment has started.** The rooms, their members
and history stay where they were made; no release converts them yet.

The MUX of this release is 0.4.0-rc2, **a pre-release**. A deployment that has an
older one keeps it until you give the newer name: back up the volume `mux`, then
`make env ... MUX_IMAGE=dev.another.im/another-im/mux:0.4.0-rc2` and `make up`.

## Turning MUX on beside the server's rooms

```sh
make env DOMAIN=<domain> IP=<address> MUX=1
make dns DOMAIN=<domain> IP=<address>      # mux. and sfu.: enter them
make up  DOMAIN=<domain>                   # the server restarts: half a minute away
```

1. The certificate must name `mux.<domain>`. With `CERTS=acme` `make up` asks
   for it.
2. Open UDP 50000-50200 and 3479, TCP 7881 and 5349: voice.
3. Voice also needs a TLS proxy for `sfu.<domain>`, with a certificate of its
   own. With nginx:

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

4. `make logs` says `connected as mux.<domain>`. Until the certificate is
   there it says "cannot read /run/tls/cert.pem" and tries again.

`make env ... MUX=0` and `make up` turn it off. The rooms are kept in the
volume `mux`, and are there when it is on again. **Back that volume up.** It is
SQLite and not encrypted.

With MUX on, people without an account can enter a room by its link:
[guests.md](guests.md).

## MUX in place of the server's rooms

```sh
make env DOMAIN=<domain> IP=<address> ROOMS=mux      # before the first make up
```

- It needs MUX 0.4. An older one lets no ordinary client make a room.
- On a new deployment a client makes a room by joining an address nobody uses,
  as usual (`ROOMS_BY_JOIN=1`).
- On a deployment that had rooms of its own, `ROOMS=mux CONVERTED=1` leaves
  them behind and sets `ROOMS_BY_JOIN=0`. Otherwise the first person whose app
  still has an old room bookmarked would own a new, empty room by its name.
  When the rooms that matter are moved, set `ROOMS_BY_JOIN=1`.
- In a room's further channels an ordinary client needs OMEMO turned on, unless
  the channel was made unencrypted.
- Moderators see members' real addresses only with MUX's right `view-jids`.
- Rooms behind a CAPTCHA and `ejabberdctl`'s room commands do not exist there.
- More domains: [federation-domains.md](federation-domains.md).

## A room behind a proof of work

The owner of a public room can keep robots out: "Make room CAPTCHA protected" in
the room's settings (`captcha_protected`). It is off in a new room.

- Who is no member then has to solve a proof of work before they are in. Our
  apps do it by themselves, in some seconds. Other clients show a message with a
  link; its page solves it and lets the person in. There are 120 seconds.
- Members, admins and owners are not asked, nor is anybody in a room with a
  password: that is asked for instead.
- Who was in the room within the last hour comes back without it. After a kick
  they are asked again, and after a restart of the server.
- It is as hard as the registration's (`POW_DIFFICULTY`). Past 6 digits our apps
  do not solve it by themselves.
- It guards the way in, not the history: a room that is not for members only
  gives its archive to anybody who asks for it. On Prosody only who is in the
  room or has a rank there gets it.
- Prosody and Openfire have no list of exceptions as ejabberd has
  (`captcha_whitelist`): make those people members.
- On Openfire our plugin does this: while it is unloaded such a room is open.

## Who is rung

| | rung for a room's messages |
|---|---|
| a member who joined MUX its own way, as our apps do | always, signed in or not |
| who joined MUX with an ordinary client | while their session lives or is held, not after signing out |
| the server's own rooms on ejabberd | our apps always, unless the room's owner forbids subscriptions; others while their session lives or is held |
| the server's own rooms on Prosody | while the session lives or is held, or another device of theirs is in the room ([servers.md](servers.md)) |
| the server's own rooms on Openfire | the same, and after it for rooms bookmarked to be entered by itself |

On ejabberd and Prosody, a member who joined MUX its own way and asked for
mentions only is rung when a message names them, also after signing out.

On all three servers a desktop left on silences no phone: only one that is used
does. A phone whose app is closed rings for a room, also one of the server's own,
while a desktop stands in it; typing or reading there holds it for two minutes, and
what was read does not ring. The phone's app must know the room: a topic set to
every message that is in no bookmark stays silent while a desktop stands in it.

## Options of MUX

`make env` knows `MUX_WEB`, the web app whose page takes guests
(`https://web.<domain>/`; empty for none). The web client of this release does
not take them yet ([web.md](web.md)). Other options, such as
administrators or who may create rooms (by default this server's users), are
options of its command. A compose override replaces the whole command, so copy
the one in `compose.mux.yaml` and add to it:

```yaml
# mux-options.yaml
services:
  mux:
    command: [..., the options of compose.mux.yaml's command, ..., -admins, admin@chat.example.org]
```

```sh
COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' state/<domain>/compose.env):mux-options.yaml \
    make up DOMAIN=<domain>
```

`make up` alone does not know your file and would take the option away again, so
give it `COMPOSE_FILE` like this from then on. MUX's own README and the
head of its `component/main.tcl` list the options.

**Run one MUX for a name, never two**: the server would split the messages
between them. MUX can run a waiting second one with a lease; how is written at
the head of `compose.mux.yaml`, and `make env` does not set it up. In a cluster
too MUX is one instance ([cluster.md](cluster.md)).

## MUX beside an ejabberd of your own

```sh
podman run -d --name mux --network host --restart unless-stopped \
    --env-file /etc/mux/env -v mux:/var/lib/mux dev.another.im/another-im/mux:0.4.0-rc2 \
    -data /var/lib/mux -public-ip <the host's address> -turn off -voice-turn-udp 3479
```

1. `/etc/mux/env` (0600) has `MUX_DOMAIN=mux.<domain>`, `MUX_SERVER=<domain>`,
   `MUX_PORT=5348` and `COMPONENT_SECRET=<mux's secret>`.
2. `ejabberd.yml` gets a listener for MUX alone, since a listener's components
   may speak as each other:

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

3. The certificate in `certfiles` names `mux.<domain>`, and the DNS has its A
   and SRV records (`make dns ... MUX=1` prints them).
4. The voice ports, the proxy for `sfu.<domain>` to `127.0.0.1:7880`, and
   `-tls-cert` and `-tls-key` for TURN over TLS are yours to set. `-turn off` is
   right only where ejabberd's TURN is on 3478.

MUX's repository has the same as a Podman quadlet, `deploy/mux.container`.
