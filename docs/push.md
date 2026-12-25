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

**Encrypted rooms on "mentions only"**, on all three servers. The server cannot
read whom a message mentions, so it wakes the phone without a sound, and the app
rings if the person is named. This needs an app that asks for it, and apushd 0.6.
A deployment made before 202612.1 keeps the apushd it names: `make env` says
how to take the newer one.

- Our newer apps say with each message whether it mentions anybody, never
  whom. Those that do wake the phone at once, the others never.
- A message from any other app wakes the phone at once, then at most once a
  minute, and less often in a long talk, down to once in ten minutes.
- Anyone in the room can say "somebody is mentioned" falsely. No phone rings
  for it. But after ten such wakes a phone gets one in six minutes, so one
  person can make a real mention that much late.
- It is turned off by `sealed_window: 0` under `mod_apush` in `ejabberd.yml`,
  `apush_sealed_window = 0` in `prosody.cfg.lua`, or 0 in Openfire's property
  `plugin.anotherim.push.sealedWindow`.

**A desktop left on in a room** does not silence the phone. Only one that is
used does: writing, typing or reading there holds the push for two
minutes. A topic set to every message that is in no bookmark stays silent while
a desktop stands in it.

**A room of this server's own** rings a sleeping phone for as long as the server
holds its session: a day, or five minutes from the first notice when the app does
not connect; on Openfire five minutes always. Whom a room rings after that:
[rooms.md](rooms.md#who-is-rung).

Other clients (Conversations, Monal) use their own push services through the
server's stock XEP-0357 push. **Not tried: a real push to a phone with somebody
else's client**, on any server.

Rooms and push differ between the servers: [servers.md](servers.md). Every rule
and option is in the modules' own pages:
[ejabberd](../ejabberd/modules/mod_apush/README.md),
[Prosody](../prosody/mod_apush/README.md),
[Openfire](../openfire/plugin/README.md).

## Which push service

A deployment has one push service or none, `push.<domain>`:

| `PUSH_SERVICE=` | | for whom |
|---|---|---|
| `apushd` (the default) | ours | another.im's apps, this server's accounts |
| empty | none, or one of your own choice | |

`push.<domain>` is for this server's accounts alone, always: it is closed to other
servers. A public push service, for accounts on any server, is not part of a
deployment; [apushd](https://dev.another.im/another-im/apushd#other-servers) can be run as one by hand.

With each of them, a client that names its own push service on another server is
pushed there, over federation: Monal's and Conversations' users need nothing
here.

```sh
make env DOMAIN=<domain> IP=<address> PUSH_SERVICE=
make up  DOMAIN=<domain>
```

`none` and `off` mean the same as empty; not given, it stays as it is. You can
change it at any time, and back: apushd's keys and every phone's registration
stay. With none:

- **another.im's apps get no push** through your `push.<domain>` and ring only
  while they are open. With `PUSH_SERVICE=apushd` again they are pushed as before.
- Our push module steps back and the server's stock push remains: it says that
  there is a "New message", with no sender and no count. There are no muted chats,
  no ringing call, nothing withdrawn.
- A message that comes during the change is delivered, but its notice is not sent
  later.

### fpush, Monal's push service, as `push.<domain>`

[fpush](https://github.com/monal-im/fpush) (MIT) is for an app of your own that you
publish yourself, with its own keys: Apple's certificate as a `.p12` file (not the
`.p8` key apushd takes), Google's `fcm.json`, or both. For now you run it yourself;
`PUSH_SERVICE=fpush` comes with the next release. Never beside apushd: both would
be `push.<domain>`. `make env` and `make check` do not see your container.

1. `PUSH_SERVICE=` as above.
2. Write fpush's `settings.json`. The secret is the word after `password:` in the
   line `EJABBERD_MACRO_PUSH_COMPONENT` of `state/<domain>/secrets.env`, whichever
   server you run, and `<server>` is `ejabberd`, `prosody` or `openfire`:

   ```json
   {
     "component": {"componentHostname": "push.<domain>", "componentKey": "<secret>",
                   "serverHostname": "<server>", "serverPort": 5347},
     "pushModules": {
       "myApp": {"type": "apple", "is_default_module": true,
                 "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "<password>", "topic": "<bundle id>"}},
       "myAndroidApp": {"type": "google", "fcm": {"fcmSecretPath": "/etc/fpush/fcm.json"}}
     }
   }
   ```

3. Run fpush in a container on the deployment's network,
   `anotherim-<domain, its dots as dashes>_default`: the component port is
   published nowhere. After a restart of the server it connects again by itself.
4. Before you go back to `PUSH_SERVICE=apushd`, stop it.

Your app enables push at `push.<domain>` with its token as the node and
`pushModule` as the first field of the publish-options, at most five in all.

- fpush cannot tell a message from a receipt or a call: whatever the server
  publishes is shown as "New Message".
- One push in 20 seconds for a phone, one more waits, the rest are dropped.
- fpush says the same `bad-request` when Apple or Google fails for a moment and
  when Apple refuses a token as wrong. The server keeps the registration at it, so
  such a phone is pushed to until its app registers again.
- After a time on apushd, the apps of fpush register again when they connect.
