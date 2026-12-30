# Rooms

`conference.<domain>` is the rooms' address. What serves it is your choice, one of
the two and never both, made **before the first `make up`**:

| `WITH_MUX` | what you have | what you give up |
|---|---|---|
| `no` (the default) | the server's own rooms (XEP-0045), which every client knows | channels, voice and invite links; guests |
| `yes` | [MUX](https://dev.another.im/another-im/mux): text and voice channels in one room, members, roles, invite links, [guests](guests.md) | see below |

With either, an ordinary client joins rooms, talks in them and makes new ones.

**MUX 0.4-rc9 is a pre-release.** Its rooms were tried with our own client and by our tests' protocol,
not yet with the real Dino, Conversations, Gajim or Monal.

In an encrypted private room Psi 2.1 reads what Conversations and Dino write,
but cannot write there itself: in rooms it encrypts only by OMEMO's newer form,
which those two do not have. That is Psi's own limit, on any server.

## MUX as the rooms

```sh
make env DOMAIN=<domain> IP=<address> WITH_MUX=yes      # before the first make up
make dns DOMAIN=<domain> IP=<address>                # one name more: sfu., for voice
```

What you do not have with it:

- Rooms behind a proof of work (CAPTCHA), and `ejabberdctl`'s room commands.
- Rooms on more than the first domain when it is a cluster. On one host each domain can
  have its own ([federation-domains.md](federation-domains.md)).
- In a room's further channels an ordinary client needs OMEMO turned on, unless
  the channel was made unencrypted.
- Moderators see members' real addresses only with MUX's right `view-jids`.
- From MUX 0.4-rc5 on members who are no moderators pin nothing, and guests send no files and no polls, unless an owner allows
  it: [MUX's page on upgrades](https://dev.another.im/another-im/mux/src/branch/main/docs/upgrades.md) says how.

What to set up for voice:

1. Open UDP 50000-50200 and 3479, TCP 7881 and 5349.
2. A TLS proxy for `sfu.<domain>`, with a certificate of its own. With nginx:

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

The media server for it is in MUX's image. `WITH_LIVEKIT=yes` runs it apart from MUX:
[livekit.md](livekit.md).

`make logs` says `connected as conference.<domain>`. Until the certificate is
there it says "cannot read /run/tls/cert.pem" and tries again.

The rooms are in the volume `mux`. **Back it up.** It is SQLite and not encrypted.

**Who may make rooms:** this server's own accounts, in any client, by joining an
address nobody uses (`ENABLE_ROOMS_BY_JOIN=no` leaves it to our apps). Guests and people of
other servers cannot. One person makes at most 10 rooms; one they delete counts for
30 days more. At most 5 may be begun and not yet set up.

An older MUX is kept by a deployment until you give the newer name: read
[what changes](https://dev.another.im/another-im/mux/src/branch/main/docs/upgrades.md) from yours on, back up the
volume `mux`, then
`make env ... MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc9` and `make up`.

## A deployment that runs already

**Nothing moves a room between the server and MUX**: not its members, not its
history. Going over means that the rooms there are lost to everybody.
`make env` therefore refuses another `WITH_MUX` once the deployment has started.

- To take MUX all the same: `WITH_MUX=yes CONVERTED=yes`. Every room people have now is
  gone from their apps' reach, and so is its history. Tell them before. `ENABLE_ROOMS_BY_JOIN`
  is 0 then: otherwise the first person whose app still has an old room bookmarked would
  own a new, empty room by its name. Set it to 1 when that no longer matters.
- **202612.1 could run both**, with `MUX=1` at `mux.<domain>`. `make env` and
  `make up` stop there and change nothing until you choose: `make env ... WITH_MUX=no` keeps
  the server's rooms, and MUX stops with all of its rooms (the volume `mux` stays, nothing
  reads it); or stay on 202612.1.

## A room behind a CAPTCHA

The owner of a public room can keep robots out: "Make room CAPTCHA protected" in
the room's settings (`captcha_protected`). It is off in a new room.

- Who is no member then has to solve the server's CAPTCHA before they are in
  ([accounts.md](accounts.md#the-captcha)): a proof of work, or with `CAPTCHA_TYPE=image` the
  text of a picture. Our apps do a proof of work by themselves, in some seconds, and show a picture. Other
  clients show a message with a link; its page solves the proof, or shows the picture and takes the text, and
  lets the person in. There are 120 seconds, for a picture five minutes.
- Members, admins and owners are not asked, nor is anybody in a room with a
  password: that is asked for instead.
- Who was in the room within the last hour comes back without it. After a kick
  they are asked again, and after a restart of the server.
- The proof of work is as hard as the registration's (`CAPTCHA_DIFFICULTY`). Past 6 digits our apps
  do not solve it by themselves.
- It guards the way in, not the history: a room that is not for members only
  gives its archive to anybody who asks for it. On Prosody only who is in the
  room or has a rank there gets it.
- Prosody and Openfire have no list of exceptions as ejabberd has
  (`captcha_whitelist`): make those people members.
- On Openfire our plugin does this: while it is unloaded such a room is open.
- Only the server's own rooms have it, not MUX's.

## Who is rung

| | rung for a room's messages |
|---|---|
| a member who joined MUX its own way, as our apps do | always, signed in or not |
| who joined MUX with an ordinary client | while their session lives or is held, not after signing out |
| the server's own rooms | our apps always, for they [follow](#following-a-room) the room; others while their session lives or is held |

On ejabberd and Prosody, a member who joined MUX its own way and asked for
mentions only is rung when a message names them, also after signing out.

On all three servers a desktop left on silences no phone: only one that is used
does. A phone whose app is closed rings for a room, also one of the server's own,
while a desktop stands in it; typing or reading there holds it for two minutes, and
what was read does not ring. The phone's app must know the room: a topic set to
every message that is in no bookmark stays silent while a desktop stands in it.

## Following a room

An account can follow a room (ejabberd's
[MUC/Sub](https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/)):
the server sends it the room's messages while none of its devices is in the room,
also when all are signed out. Our apps follow by themselves every room they enter;
"Room notifications while the app is closed" in their settings turns that off.

- **It takes space.** Each such message is kept in the person's own archive too and
  counts in their limit of messages, if there is one (`QUOTA_MESSAGES`). Past it the
  oldest messages go first, whatever chat they are from: a loud room can push out older private chats. The
  room's own archive loses nothing. More for one account:
  [accounts.md](accounts.md#the-quotas).
- Who may not enter may not follow. A ban, the end of a membership in a
  members-only room and, for who is no member, a new password end it. On Prosody
  and Openfire so does a moderator's kick; on ejabberd the app ends it itself.
- People of other servers can follow too. On Prosody and Openfire a room has at most
  1000 followers who are not members, 100 of them from one other server; an account
  whose server has refused everything for a week follows no more.
- No two people follow a room under one nickname, nor under that of somebody else who is in
  it. The second is refused, and the room does not ring them until they take another.
- Who has read or received what is not sent to followers on Prosody and Openfire.
- In a large room a line reaches the last followers some seconds later: the server does
  other things between. On Prosody lines are passed over once 32 MB of them wait for one
  room, some 3000 lines to 200 followers, on Openfire once 5000 lines or 16 MB wait for one of
  its four threads. The log says how many; the room's archive has them.
- Measured on Prosody, on a SATA SSD that other work used too: 200 followers signed out and
  a line a second for five minutes; every line reached every archive, the last within 11 s.
- On Prosody these copies do not wait for the disk. After a power cut those of the last
  second can be missing, and after a crash of Prosody those it had still to send; the
  room's archive has them. All other messages wait for the disk as before.
- On ejabberd a room's owner can forbid it (`allow_subscription`).

## Options of MUX

`make env` knows `GUESTS_WEB`, the web app whose page takes guests with `ENABLE_GUESTS=yes`
(`https://web.<domain>/`; empty for none). The web client of this release does
not take them yet ([web.md](web.md)). Other options, such as
administrators or who may create rooms (by default this server's users), are
options of its command. A compose override replaces the whole command, so copy
the one in `compose/mux.yaml` and add to it:

```yaml
# mux-options.yaml
services:
  mux:
    command: [..., the options of compose/mux.yaml's command, ..., -admins, admin@chat.example.org]
```

```sh
COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' state/<domain>/compose.env):mux-options.yaml \
    make up DOMAIN=<domain>
```

`make up` alone does not know your file and would take the option away again, so
give it `COMPOSE_FILE` like this from then on. MUX's
[docs/operations.md](https://dev.another.im/another-im/mux/src/branch/main/docs/operations.md) lists the options.

**Run one MUX for a name, never two**: the server would split the messages
between them. MUX can run a waiting second one with a lease; how is written at
the head of `compose/mux.yaml`, and `make env` does not set it up. In a cluster
too MUX is one instance ([cluster.md](cluster.md)).

## MUX with an ejabberd of your own

```sh
podman run -d --name mux --network host --restart unless-stopped \
    --env-file /etc/mux/env -v mux:/var/lib/mux dev.another.im/another-im/mux:0.4-rc9 \
    -data /var/lib/mux -public-ip <the host's address> -turn off -voice-turn-udp 3479
```

1. `/etc/mux/env` (0600) has `MUX_DOMAIN=conference.<domain>`, `MUX_SERVER=<domain>`,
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
         conference.chat.example.org:
           password: "<mux's secret>"
   ```

   `mod_muc` must be out of `ejabberd.yml`: it has the same name.
3. The certificate in `certfiles` names `conference.<domain>`, and the DNS has its A
   and SRV records (`make dns ... WITH_MUX=yes` prints them).
4. The voice ports, the proxy for `sfu.<domain>` to `127.0.0.1:7880`, and
   `-tls-cert` and `-tls-key` for TURN over TLS are yours to set. `-turn off` is
   right only where ejabberd's TURN is on 3478.

MUX's repository has the same as a Podman quadlet, `deploy/mux.container`.
