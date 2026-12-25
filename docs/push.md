# Push

A phone whose app sleeps is woken through
[apushd](https://dev.another.im/another-im/apushd). It runs beside the server
in every deployment, and nothing outside can reach it.

## Which phones are rung

| service | for | what you do |
|---|---|---|
| Web Push | the web app, Android with UnifiedPush | nothing |
| APNs | iPhones, with calls | put Apple's key at `state/<domain>/apushd/apns.p8`, then `make env ... APNS_KEY_ID= APNS_TEAM_ID= IOS_BUNDLE=`. Give the three at every later `make env` too |
| FCM | Android with Google | `make env ... FCM_KEY=/path/to/key.json` once |

apushd reads its settings when it starts, and `make up` does not restart it for
a new key. After `make env` on a running deployment:

```sh
docker compose --env-file state/<domain>/compose.env restart apushd
```

The keys belong to the app that is pushed to: APNs and FCM need an app you
publish yourself.

- Firebase's console gives the FCM key: Project settings, Service accounts,
  Generate new private key. It is copied to `apushd/fcm.json`. To turn FCM off,
  delete that file and run `make env`. An Android app then stays connected
  instead.
- Every file in `apushd/` is a secret. `make env` lets only the owner and
  apushd read them.

## What people get

With another.im's apps the notice says who wrote and how many messages, sealed
so that only the phone can read it. Only messages and calls ring, not receipts
or typing. Muted chats stay quiet, and rooms on "mentions only" ring for
mentions. A burst is one notice at once and one with the count after 20
seconds. While the person is active on another device pushes wait up to two
minutes. A chat read on one device withdraws its notice on the others. A call
answered or given up stops ringing everywhere.

**Encrypted rooms on "mentions only"** (ejabberd and Prosody). The server cannot read
whom a message mentions, so it wakes the phone without a sound, and the app
rings if the person is named. This needs an app that asks for it.

- Our newer apps say with each message whether it mentions anybody, never
  whom. Those that do wake the phone at once, the others never.
- A message from any other app wakes the phone at once, then at most once a
  minute, and less often in a long talk, down to once in ten minutes.
- Anyone in the room can say "somebody is mentioned" falsely. No phone rings
  for it. But after ten such wakes a phone gets one in six minutes, so one
  person can make a real mention that much late.
- It is turned off by `sealed_window: 0` under `mod_apush` in `ejabberd.yml`, or
  `apush_sealed_window = 0` in `prosody.cfg.lua`.

**A desktop left on in a room** does not silence the phone (ejabberd). Only one
that is used does: writing, typing or reading there holds the push for two
minutes. A topic set to every message that is in no bookmark stays silent while
a desktop stands in it.

Other clients (Conversations, Monal) use their own push services through the
server's stock XEP-0357 push. **Not tried: a real push to a phone with somebody
else's client**, on any server.

Rooms that ring for mentions while they are encrypted need apushd 0.6.

Rooms and push differ between the servers: [servers.md](servers.md). Every rule
and option is in the modules' own pages:
[ejabberd](../ejabberd/modules/mod_apush/README.md),
[Prosody](../prosody/mod_apush/README.md),
[Openfire](../openfire/plugin/README.md).

## Without our push service

```sh
make env DOMAIN=<domain> IP=<address> APUSHD=0
make up  DOMAIN=<domain>
```

apushd is not run then, and our push module decides nothing. The server's stock
push goes on: it tells whatever push service a client names that there is a "New
message". Nothing more is lost by it: apushd's keys and every phone's
registration stay, and `APUSHD=1` finds them again. Until then another.im's apps
get no push at all through your `push.<domain>`, and ring only while they are
open, unless they register at another push service.

- `PUBLIC_PUSH=1` cannot stand beside it.
- A push service of your own choice can take the name `push.<domain>`.
- It works with ejabberd and Openfire. With Prosody `make env` says that it does not yet.

With apushd running, a client that names a push service elsewhere is pushed
there too, as on any server.

### fpush, Monal's push service, as `push.<domain>`

Monal's own users need none of this: their client names Monal's push service, and
it is reached over federation, beside apushd or without it.

[fpush](https://github.com/monal-im/fpush) (MIT) takes apushd's place for an app
you publish yourself. It speaks to Apple with a certificate (a `.p12` file, not
the `.p8` key apushd takes) and to Google with the same `fcm.json`.

1. `make env ... APUSHD=0` and `make up`, as above.
2. Write fpush's `settings.json`. The secret is the word after `password:` in the
   line `EJABBERD_MACRO_PUSH_COMPONENT` of `state/<domain>/secrets.env`:

   ```json
   {
     "component": {"componentHostname": "push.<domain>", "componentKey": "<secret>",
                   "serverHostname": "ejabberd", "serverPort": 5347},
     "pushModules": {
       "myApp": {"type": "apple", "is_default_module": true,
                 "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "<password>", "topic": "<bundle id>"}}
     }
   }
   ```

3. Run fpush in a container on the deployment's network,
   `anotherim-<domain, its dots as dashes>_default`: the component port is
   published nowhere. After a restart of the server it connects again by itself.

The app enables push at `push.<domain>` with its token as the node and
`pushModule` as the first field of the publish-options, at most five in all.

- The phone shows "New Message", with no sender and no count. A receipt and a
  call look the same: fpush cannot tell them from a message.
- One push in 20 seconds for a phone, one more waits, the rest are dropped.
- On ejabberd a short failure at Apple or Google costs a phone its registration:
  one push fails, and the phone stays silent until its app enables push again.

## Pushes for other servers

`PUBLIC_PUSH=1` lets accounts on any XMPP server use your `push.<domain>`, as
Conversations' users use `p2.siacs.eu`:

```sh
make env DOMAIN=<domain> IP=<address> PUBLIC_PUSH=1
make dns DOMAIN=<domain> IP=<address>       # push. gets an address and an SRV record: enter them
make up  DOMAIN=<domain>
docker compose --env-file state/<domain>/compose.env restart apushd
make check DOMAIN=<domain>
```

- The certificate must name `push.<domain>`, and `FEDERATION` must be `on`.
- Such a phone learns that something came, not from whom, and a call does not
  ring as a call. If the other server runs our `mod_apush`, its users get the
  sealed notice and ringing calls too.
- Each account gets a secret of its own. A push without it is refused, and
  more than 600 a minute from one server have to wait.
- `PUBLIC_PUSH_DENY="spam.example other.example"` refuses servers and their
  subdomains. `PUBLIC_PUSH=0` turns it all off. Restart apushd after either.
- To change the signing key:

  ```sh
  head -c 32 /dev/urandom | base64 > state/<domain>/apushd/register-2.key
  make env DOMAIN=<domain> IP=<address>
  docker compose --env-file state/<domain>/compose.env restart apushd
  ```

  The highest number signs, the others are still accepted. Delete
  `register-1.key` after 30 days and run both lines again.
