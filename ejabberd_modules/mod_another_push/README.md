# mod_another_push

## Per-device encrypted summaries

An XEP-0357 registration may include `fpushEncryptionPublicKey`, a base64
X25519 public key (32 bytes), in its publish-options data form. When present,
`mod_another_push` encrypts the normal-message summary independently for that
registration and publishes a base64 `fpushEncrypted` value to the daemon
(`../daemon`, another-fpush).

Envelope version 1 is:

```
version (1 byte) || ephemeral X25519 public key (32) || nonce (12) ||
AES-256-GCM tag (16) || ciphertext
```

The shared AES key is derived with HKDF-SHA256, using
`anotherim-fpush-encrypted-v1` as info and associated data. fpush only copies
the opaque value to APNs; the app decrypts it with its X25519 private key.

`mod_another_push` is an AnotherIM fork of ejabberd 26.07 `mod_push`. It is a
drop-in replacement for XEP-0357 registration and notification delivery. It
uses the existing `push_session` Mnesia/SQL storage, preserving registrations
when replacing `mod_push`.

Install the generated package, remove `mod_push` and `mod_push_keepalive` from
`ejabberd.yml`, and enable `mod_another_push` and `mod_another_push_keepalive` using
[`conf/mod_another_push.yml`](conf/mod_another_push.yml).

For calls, registrations in `voip_push_modules` receive only JMI
`<propose xmlns='urn:xmpp:jingle-message:0'/>` events. This is for iOS, where
the main app and PushKit have different tokens. Android FCM has one token per
app instance, so put its module in `shared_push_modules`: it receives normal
events and proposes; a propose includes the non-secret `fpushKind=voip` marker
so fpush sends only that FCM message at Android high priority.

## What wakes a device

Exactly two things, whatever `notify_on` says:

| stanza (after unwrapping a carbon or a MucSub event) | push |
|---|---|
| incoming message with a `<body/>` (chat, normal, groupchat) | yes: `normal`, `kind=message` with its count (below) |
| incoming message with an OMEMO `<encrypted/>` carrying a `<payload/>` (`eu.siacs.conversations.axolotl` or `urn:xmpp:omemo:2`) and no body | yes: as a body |
| incoming JMI `<propose xmlns='urn:xmpp:jingle-message:0'/>` | yes: `voip`, `kind=call`, and `fpushKind=voip` in the clear for fpush |
| a received carbon of either of the above | as above |
| a sent carbon, a message archived as sent, the account's own message to itself | no |
| receipts, chat markers, chat states, a reaction or retraction without a body, an OMEMO key transport (no `<payload/>`), JMI `<retract/>`/`<accept/>`/`<proceed/>`/`<reject/>`, `type='error'` | no |
| presence, IQs, a MUC subject change without a body | no |
| `mod_another_push_keepalive`'s wake-up shortly before the session times out (no stanza) | yes, as before: no summary |

`notify_on` is still accepted, so a configuration written for `mod_push`
loads, and has no effect: `all` no longer pushes for every stanza, and
`messages` does not hold calls back. A session that goes pending pushes only
when its queue holds a message or a call; the offline and archive hooks
apply the same rule. A JMI `<retract/>` (the caller hung up) is not pushed:
none of the apps dismisses a ringing notice on a push, so it would only be a
second notice about a call that is over. Group chats behave as before: a
groupchat message with a body pushes, the room's JID as the sender, and a
room reflects our own groupchat messages back with the room's JID as the
sender, which this module cannot tell from anyone else's.

### The grace period

While the user is busy on one device, the account's other devices are not
woken for messages, as Conversations does (`grace_period`, seconds,
default `120`, `0` for none). Busy means the account sent, from any of its
resources, a `chat` or `groupchat` message with a body or an OMEMO payload,
a XEP-0333 `<displayed/>` marker, or a XEP-0490 read position (an IQ
publishing to `urn:xmpp:mds:displayed:0`; reading counts as much as writing);
the module notes it in the `user_send_packet` hook: when, which resource,
and that session's push registration if it has one. For `grace_period`
after it, a message push (the pending session, the archive, offline
storage alike) goes only to the registration of the session that was
busy last, which is online anyway or has just gone to sleep; a desktop
client has no registration, so while the user writes there no phone is
woken. Another session that goes pending in the period pushes nothing for
the messages in its queue. What does not change:

- a call (`voip`, a JMI `<propose/>`) always rings, also out of a pending
  session's queue;
- `mod_another_push_keepalive`'s wake-up before a session times out (no
  stanza) goes as before;
- another user's messages, and the account's receipts, chat states, OMEMO
  key transports, presence and errors, start nothing.

A message held back is not counted: `message-count` is the messages the
device was told about, and those that arrived while the user was busy on
another device were read there (the app learns the real unread state from
its own history when it wakes). Its first push after the period counts
from there.

The activity is kept in memory (an `ets_cache` table) on each node apart,
not across a cluster: a push sent from another node than the busy
session's does not see it and goes as before. A restart forgets it.

## What a push says

Never the message's text. The summary (XEP-0357's `urn:xmpp:push:summary`
form) has no `last-message-body`, sealed or not: not the text, not a
static text, not "(encrypted)", not "Incoming call". `include_body` is
accepted so old configurations load, has no effect, and a value other than
`false` is logged once as ignored. What it carries:

| field | sealed (the registration has `fpushEncryptionPublicKey`) | not sealed |
|---|---|---|
| `message-count` | messages from this sender (a message only) | messages from anyone (a message only) |
| `last-message-sender` | the sender's bare JID (the caller's, a room's) if `include_sender` (default `true`) | never |
| `kind` | `message` or `call` | `message` or `call` |

The sender is metadata the apps show ("3 new messages from alice"), and
the device's own key keeps it from the app server and the push services
behind it (Google, Apple, a browser vendor). A summary in the clear is
read by the app server, so a registration without a key gets the count
and the kind only. (another-fpush forwards only `fpushEncrypted` and
`fpushKind` to the push services anyway.) A call has no count; its
`fpushKind=voip` marker stays outside the seal, as before.

The count is the module's own, per device (one registration: the server,
the app server's JID and the node) and sender: how many messages from that
sender were pushed to the device since it last had a live session. A
session that goes pending starts the device's counts from the messages in
its unacked queue; each message push, from that session, the archive or
offline storage, adds one; enabling or disabling push, a resumed session
and the registration's removal start over from zero. A pending session's
stream management queue is the only place the module can read pending
messages cheaply (`mod_offline` counts per user, not per sender, and MAM
not at all), so the module counts what it pushes rather than what is
stored. A missed call (a JMI `<retract/>` before the device woke) is not
pushed, as before.

### Where the counts are kept

Cluster-wide, in the module's `db_type`, so a push from any node counts
with the others and one node's restart loses nothing:

- `mnesia`: the table `fpush_count`, `ram_copies` on every node (each node
  adds its copy when the module starts there, as ejabberd does for its
  other tables when a node joins the cluster). Not on disc: the counts are
  transient, and a restart of the whole cluster starts them over. An
  increment is a Mnesia transaction holding the device's write lock, so
  two nodes pushing for one device at once both count.
- `sql`: the table `fpush_count` (`server_host`, `service`, `node`,
  `sender`, `messages`, `updated` in microseconds; unique on the first
  four), created by ejabberd's schema update (`update_sql_schema`, the
  default) under its own version key `mod_another_push_counts`. An
  increment is `UPDATE ... SET messages=messages+1` in a transaction, an
  INSERT the first time; two nodes inserting the first row at once collide
  on the unique index and the transaction is retried. With
  `update_sql_schema: false`, create it yourself (PostgreSQL; the
  single-host schema drops `server_host`):

  ```sql
  CREATE TABLE fpush_count (
      server_host text NOT NULL, service text NOT NULL, node text NOT NULL,
      sender text NOT NULL, messages bigint NOT NULL, updated bigint NOT NULL);
  CREATE UNIQUE INDEX i_fpush_count_sh_service_node_sender
      ON fpush_count (server_host, service, node, sender);
  ```

Counts expire with the sessions: `ejabberdctl delete_old_fpush_sessions
DAYS` deletes the counts not touched in DAYS too, so a device that never
comes back leaves nothing behind for long. A backend that fails to count
does not hold the push: it goes with a count of 1.

Which registrations a push goes to is the module lists' business: a
`voip` push goes to `voip_push_modules` and `shared_push_modules` only, a
`normal` one to every registration not in `voip_push_modules`. A module in
neither list (with the defaults, every module) never gets a call.

## Muted chats

A registration can tell the server which chats the user muted, so that a
muted chat does not wake the device at all (no sound, no vibration, no
wake-up). Two more fields in the XEP-0357 `<enable/>` publish-options form,
beside `pushModule` and `fpushEncryptionPublicKey`, both optional:

| field | type | each value | meaning |
|---|---|---|---|
| `fpushMuted` | `list-multi` | `<bare-jid>` or `<bare-jid> <unix-until-seconds>` | a chat (a contact or a room) muted entirely, for good or until that time |
| `fpushMentionsOnly` | `list-multi` | `<room-bare-jid> <our-nick>` | a room where only a message mentioning the nick wakes the device (the nick is everything after the first space, spaces included) |

```xml
<iq type='set' id='e1'>
  <enable xmlns='urn:xmpp:push:0' jid='push.example.com' node='n1'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>
      <field var='pushModule'><value>anotherimAndroid</value></field>
      <field var='fpushEncryptionPublicKey'><value>...</value></field>
      <field var='fpushMuted' type='list-multi'>
        <value>bob@example.org</value>
        <value>chat@conference.example.org 1790000000</value>
      </field>
      <field var='fpushMentionsOnly' type='list-multi'>
        <value>team@conference.example.org Ann Smith</value>
      </field>
    </x>
  </enable>
</iq>
```

The client re-sends `<enable/>` with the current lists whenever they
change; the latest enable for a push node replaces the registration, lists
included (and, as any enable, starts the device's message counts over).
Leaving a field out means an empty list: a registration without either
field pushes exactly as before.

For a stanza that would wake the device (above), per registration:

- **A call is never held back**: a JMI `<propose/>` from a muted contact
  or room rings as before.
- **Muted**: a message whose sender's bare JID (after unwrapping a carbon
  or a MucSub event: the room's for a groupchat message, the contact's for
  a 1:1) is in `fpushMuted` with no until, or an until still in the
  future, sends no push and is not counted. An expired entry counts for
  nothing.
- **A room's private messages are their own chat**: a message that is not
  a groupchat one, from an occupant (`room@service/nick`), carrying the
  `<x xmlns='http://jabber.org/protocol/muc#user'/>` the room adds to it,
  is not held by the room's entry in either list, as libtacky keeps such a
  chat apart from the room (its chat key is `room@service/nick`, which
  never goes in the lists) and alerts on it by its own policy. One without
  that `<x/>` cannot be told from the room's own message and is held with
  the room.
- **Mentions only**: a `type='groupchat'` message from a room in
  `fpushMentionsOnly` (and not muted) pushes only when it mentions the
  nick: its `<body/>` contains the nick in any case, not inside a word
  (neither preceded nor followed by a letter, a digit or `_`: `ann: hi`,
  `hey Ann,`, `@ann` but not `annabel`), or it has a XEP-0372
  `<reference xmlns='urn:xmpp:reference:0' type='mention'/>` whose `uri` is
  `room@service/nick` or `xmpp:room@service/nick` (percent-encoded or
  not), or `xmpp:` and the account's own bare JID, as libtacky counts a
  mention. A message from the nick itself (our own message's echo) is no
  mention. Otherwise the message sends no push and is not counted.
- **Encrypted, in a mentions-only room: held.** The server cannot read an
  OMEMO `<encrypted/>` or an OpenPGP message, so it cannot see a mention
  in one; its fallback `<body/>` is not what was said and is not read.
  Such a message is held like any unmentioned one, unless a mention
  `<reference/>` outside the encryption names us. Pushing them all would
  make a mentions-only room in which everyone uses OMEMO the same as an
  unmuted one; what is held is not lost, only fetched (and, if it does
  mention us, alerted on by the client) at the device's next wake: another
  chat's push, a call, `mod_another_push_keepalive`'s wake-up before the
  session times out, or the user opening the app. In a muted chat an
  encrypted message is held like any other.
- The session's pending queue and `mod_another_push_keepalive` see it
  the same way: a queue holding only muted messages is not pushed, and
  the keepalive keeps the session's long timeout and its wake-up.
- **With the grace period** (above): a message push is held when either
  says so, the mute lists or the grace period, and a call by neither.
  What either holds is not counted, so `message-count` stays what the
  device was told about.

The server keeps the lists bounded, in normal form, when the enable is
stored: at most 1000 values per list, each at most 3071 bytes, and at most
128 KiB per list; JIDs lower-cased (stringprep), an internationalised
domain as its A-label (`xn--...`, so `münchen.de` and `xn--mnchen-3ya.de`
are one), the nick resourceprep'd. A malformed value (not a bare JID, an
until that is not a non-negative integer, a mentions entry without a nick)
or one over the limits is dropped; only the number dropped is logged, at
debug. No message text is ever logged.

The lists stay on the server: the publish-options sent to the app server
with each push are the registration's without `fpushMuted` and
`fpushMentionsOnly` (another-fpush would refuse more than five options
anyway, and the app server has no business knowing what is muted).

## Coming from mod_fpush

This is `mod_fpush` (`ejabberd-mod-fpush`, last 0.4.x), renamed `mod_another_fpush`
when it joined the daemon in the `another-fpush` repository (0.5 and 0.6), and
`mod_another_push` since it moved here, to anotherim-server (0.6.1): every module is
`mod_another_push*` now, so the configuration keys are `mod_another_push`
and `mod_another_push_keepalive` (the options are the same). What is on the
wire and on disk is not renamed: registrations stay in `push_session`
(Mnesia or SQL) and are kept, and `fpushEncryptionPublicKey`,
`fpushEncrypted` and `fpushKind` are what the apps and the daemon read. The
package `ejabberd-mod-another-push` conflicts with and replaces
`ejabberd-mod-fpush`, so installing it removes the old beams.

## Tests

`test/mod_another_push_tests.erl` (47 cases) covers the pure parts: the
domain rule of the enable and disable IQs, the sealed envelope opened with
the recipient's own key (X25519 + HKDF-SHA256 + AES-256-GCM, a fresh key and
nonce each time), `maybe_encrypt_summary/2`'s refusals of a key that is not
32 bytes or not base64, and the table above through `notification_form/4`
(the form one registration is sent, or `skip`) and `is_incoming_chat_msg/1`,
that no form ever has a body whatever `include_body` says, that the sender
is only sealed, a queue's messages counted by sender, and the mute lists
(what an enable keeps of them and their limits; muted contacts and rooms,
until a time or for good; mentions in a body or a XEP-0372 reference, an
encrypted message pushed; calls never held back; no lists, no change; the
lists never forwarded; a room's private messages pushed; an encrypted
message in a mentions-only room held unless a clear reference names us;
our own echo and the account's JID in a reference). The storage
cases start the release's own ejabberd (`test/ejabberd_test.yml`) with the
module on a Mnesia host and an SQLite host: a device's counts seeded,
bumped and reset in each; concurrent pushes for one device all counted;
the expiry; a removed registration's counts gone; and two Mnesia nodes
(a second node of the same release started with `peer`) pushing at once
for one device, the second node stopping and coming back, and this node
losing its own copy of the table, the counts kept throughout; a muted
message sends nothing and is not counted while another is sent and
counted with the publish-options less the lists, and a session's
registration looked up for its pending queue and the keepalive. The grace
period's cases run in the same ejabberd (with a third host,
`nograce.example`, at `grace_period: 0`), the account's stanzas handed to
the `user_send_packet` hook as a c2s process would and the pushes caught by
a `push_send_notification` hook: a message held after an own sent message,
counted neither then nor later, while a call and the keepalive's wake-up
go; the period running out; the busy device's own registration kept and
the last busy session winning; an own displayed marker (chat and room), an own
XEP-0490 read position and an own groupchat message starting it (a publish
to another node or a get not); another user's message, an own
receipt, chat state, key transport, error, headline or presence, and an
incoming push not starting it; `grace_period: 0`; and a session going
pending in the period, its queued messages held and not seeded, a queued
call rung, and the same queue pushed and counted without the activity.
The two together: a message held by the lists or by the period, neither
counted, a muted contact's call rung through both; and a pending queue of
muted and unmuted messages, only its call rung while the user is busy, and
otherwise its first unmuted message pushed and only the unmuted counted.
`make test` compiles the module and the suite with ejabberd 26.07's own
`erl` (the same pinned package the `.deb` is built against) and runs it.

## Building

Build the Debian package with podman (or docker) for one exact ejabberd
package, which it is compiled against and depends on (`ejabberd (= ...)`):

```sh
make deb EJABBERD_VERSION=26.07-1 MOD_ANOTHER_PUSH_VERSION=0.6.1   # -> dist/ejabberd-mod-another-push_0.6.1+ejabberd26.07-1_amd64.deb
```

ProcessOne's apt repository keeps only its newest ejabberd, so the
Dockerfile takes the ejabberd package from the GitHub release and checks it
against `EJABBERD_DEB_SHA256` (the default is 26.07-1's; pass another
version's with `EJABBERD_DEB_SHA256=`). `DIST=` puts the package elsewhere.
Install it beside that ejabberd with `apt install ./<the .deb>` and restart
ejabberd.
