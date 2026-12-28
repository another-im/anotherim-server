# mod_apush for Prosody

Push for another.im's apps on a Prosody server, as anotherim-server's
ejabberd module gives them. Prosody's own mod_cloud_notify pushes for every
stanza a sleeping phone misses: receipts, typing, room chatter, OMEMO
signals, edits. Each push wakes the phone and says only "New message".
With this module beside mod_cloud_notify, an another.im registration gets:

- no push for receipts, chat states, markers, corrections, reactions,
  retractions, OMEMO 2 signals without a body, or a room's subject;
- nothing from a muted chat, and from a room on "mentions only" its
  mentions alone (XEP-0372 reference, XEP-0461 reply, XEP-0513 mention by
  JID, occupant id or `#channel`), flagged `mention`;
- a room's message for a member with no session in the room, as the group
  rooms (MUX) send it: in a MUC/Sub wrapper, or, when it mentions the
  member, as a XEP-0452 notification (`urn:xmpp:mmn:0`), which is a mention
  for a room on the lists or in the bookmarks;
- a room's message while another device of the account is online, in the room
  or, for a group room, outside it: for the phones whose session is over it is
  decided as if it had come for them alone, once (mod_cloud_notify tells them
  of archived messages alone, and those are not). A desktop that is used holds
  or drops it as in any chat; one that merely stands there does not. Never for
  the account's own lines, whichever device sent them, for old lines a room
  sends at a join, or, by a device in the room, for a room that is neither in
  the bookmarks nor on the registration's lists;
- for an app that asks for it (`apushSealed`), a silent wake for encrypted
  messages in a room on "mentions only", whose mentions the server cannot
  read (below);
- the summary sealed to the device's key (X25519, HKDF-SHA256, AES-256-GCM,
  "apush-v2"): the chat, the sender's name from the roster, the XEP-0172 nick
  or the room's bookmark, the room nick, how many messages since the user
  last read the chat, the message and archive ids. The push service carries
  it without being able to read it;
- one push per message, never one per delivery path, and per chat the first
  message at once, then one more 20 s later with the count;
- a call (XEP-0353 `<propose/>`) as a call push, its retract or an answer on
  another device as a call-end push;
- a read push when the user reads or writes the chat on another device (a
  `<displayed/>` marker, a XEP-0490 position, a message), so the phone
  withdraws its notification; what a gateway sends in the user's name
  (XEP-0356: written or read in the other network's own app) counts too,
  but starts no grace period;
- no push for a chat the user is in on another device (the grace period;
  held, sent at its end if the chat stayed unread);
- where the push service is a component of the same server (apushd as
  `push.<domain>`): a push made while it is not connected is held and sent
  when it is back, the latest message of each chat for `apush_deferred_max`
  and a call for a minute, unless it was read or ended meanwhile, or the app
  was opened; a thousand at most, sent some ten a second. Read pushes,
  call ends and wake-ups are not held;
- a push within 5 s for a message to a session that stopped acknowledging
  (a phone's app frozen with its socket open), which Prosody 13's
  mod_smacks reports once per 30 s ack request only.

Every other registration (Conversations', Monal's, Siskin's) is
mod_cloud_notify's, untouched. The apps send our fields only when the
account's disco#info lists `https://ns.another.im/push/apush/0`, which this
module adds.

## Install

anotherim-server's own Prosody (`make env SERVER=prosody`, officially
supported beside its ejabberd) has the module in its image, enabled, and an
apushd beside it: nothing to do there. On any other Prosody:

Prosody 13.0 or later on Lua 5.4, as our image and Debian 13 have it. On
Lua 5.2 the module does not load. 5.3 should do; we have not run it there.
Nothing else to install.

1. Copy this directory, `mod_apush/` with `mod_apush.lua` and
   `apush_seal.lib.lua`, into a directory of `plugin_paths`:

   ```lua
   plugin_paths = { "/usr/local/lib/prosody/modules" }
   ```

2. Enable it beside `cloud_notify` (13.0 ships it; it must be loaded):

   ```lua
   modules_enabled = {
       -- ...
       "smacks"; "cloud_notify"; "apush";
   }
   ```

3. Restart Prosody (a reload does not load a module newly named). The log says
   `apush: ready (grace 120s, window 20s, ...)`.

The apps register at `push.another.im` themselves, over s2s: the server
must federate with it (s2s on, `push.another.im` not blocked).

Options, with their defaults:

```lua
apush_enabled = true         -- false: push is mod_cloud_notify's alone (below)
apush_grace_period = 120     -- s: no push for a chat the user is in on another device; 0 off
apush_push_window = 20       -- s: per chat, one push now and one at the end; 0 off
apush_sealed_window = 60     -- s: at most one sealed wake for messages that say nothing of a mention; 0 turns the sealed wake off
apush_deferred_max = 120     -- s: a held push older than this is dropped
apush_unacked_message = 5    -- s: push a message the session has not acknowledged; 0 off
apush_unacked_call = 2       -- s: the same for a call
apush_read_push = true       -- read pushes on a read elsewhere
```

mod_cloud_notify's own options keep their meaning for other apps.

## Off

`apush_enabled = false` (anotherim-server: `APUSHD=0`) leaves push to
mod_cloud_notify, for an App Server that is not apushd at `push.<domain>`. No
push is decided, sealed or announced; everybody gets "New message". The module
stays loaded because the registrations are kept:

- a registration of our apps at this server's own `push.<domain>` is pushed
  nothing there, since another App Server would not know it; at any other App
  Server it is pushed as every client's;
- its `apush*` fields are stored and not sent to the App Server, on or off, but
  for `apushTag`, which an apushd elsewhere needs;
- a push for a component that is not connected is not sent.

Switched on again, the module finds them all.

## The sealed wake

As the [ejabberd module's](../../../ejabberd/modules/mod_apush/README.md), with
the same rules and the same names. The app sends `apushSealed` `1` with its
key and has the room on `apushMentionsOnly`; the account's disco#info names
`https://ns.another.im/push/sealed/0`.

| the encrypted message (OMEMO 0.3 with a payload, OMEMO 2 or Megolm with a body) | the phone |
|---|---|
| its sender says somebody is mentioned: `<mention xmlns='https://ns.another.im/hints/0' any='1'/>`, also on a correction or a caption | woken at once |
| nobody: `any='0'` | not woken |
| no word of it | woken at once, then once per `apush_sealed_window` for all such rooms together; after ten wakes in a row once in ten minutes, until a window ends empty or the app is in use |

A phone gets ten such wakes, of both kinds together, and one more every six
minutes; those with no word of a mention leave the last five to the others.
At an App Server that is not this server's own `push.<domain>` it is five, one
more every twelve minutes, and the last three. What is over it is held and
goes later as one wake: apushd would drop it without a word.

What is held is dropped when the room was read, the phone has connected or its
session is active; for a user who is in the room on another device it waits.
Such a room holds back no other room's line.
A session that goes to sleep with several messages queued gets one wake at
most, and none beside a push the user hears of there and then. A sealed wake does not start
the end of a held session, as another push does.

The publish says `apushKind` `wake` and `apushSealed` `any` or `1`; the sealed
summary `{"v":2,"kind":"sealed","account":...,"any":true,"id":...,"t":...}`,
with `chat` and `name` for a signed message alone. Spaces after the JSON make
every one 1024 bytes long inside the seal, or its length would tell the push
service that somebody was mentioned; a long `name` is cut to fit. A plain
wake-up is as it was. An apushd that does not know `apushSealed` (0.5.3) takes
it for one: one per 15 seconds and phone, and none for UnifiedPush.

Anyone in the room can write `any='1'`. No phone rings for it, but it can use
up the wakes, and a real mention then waits up to six minutes (twelve at
another App Server).

## What it keeps

In memory, per host: counts, read times, windows, the sealed wakes' rows (ten thousand at most), calls of the last two
minutes, which messages were decided already; a restart, and a reload of
the module, starts them over: a push held by the window, the grace period or for
its push service then is lost, and a message still queued may be pushed again. In storage:
the registrations as mod_cloud_notify keeps them, with the apush fields
beside (the device key, the mute lists, the user's nick in a room on
mentions only), which never go to the push service, and a random 32-byte secret for the collapse tags
(`apush_state`). The box key made for a device (an ephemeral X25519 key
pair and the AES key agreed with it) is kept 10 minutes, each push under a
nonce of its own: making it takes 30 to 50 ms in Lua, a seal with it a
fraction of a millisecond.

The summary's `name` is the roster's for the contact, else the sender's bare
address; the name a sender gives themselves (XEP-0172) is `claimed`, as in
the ejabberd module.

A name or nick in the summary is cut to 128 characters, and a message,
archive or call id over 128 bytes left out: past 3072 characters the push
service passes no summary on. A summary still too long (a JID of kilobytes)
goes without its claimed name, name, nick and ids, or as a bare wake.

A registration the push service refuses for good (a dead token, a secret
that is not valid) is dropped at the first such answer, through
mod_cloud_notify's own disable: 13.0's mod_cloud_notify never drops one for
an error, whatever its `push_max_errors`, as its error handler fails. One
without a device key gets contentless pushes, and no read or call-end push.
Every publish that is not a message names its kind in the clear
(`apushKind`: `voip`, `wake`, `read`, `callend`), with a key or without:
apushd from 0.6 takes a publish with no field of ours for a stock
module's.

A new password ends the account's other sessions (Prosody does that), and this
module drops their registrations with them, a stock client's too: a lost phone
rings no more. What the client that changed it registered stays; when an
administrator sets the password, or a link does, all go. A registration without a
`node` takes that push service's others along.

## What it does not do (that the ejabberd module does)

- An iPhone's calls through PushKit, at an apushd that is not the server's
  own: the public path never sends to PushKit (`push.another.im`), and a
  call reaches the iPhone as a message. With an apushd of its own
  (`push.<domain>` as a component, as anotherim-server's Prosody has it) a
  closed iPhone rings: its second registration, for calls alone, is kept
  beside the session's.
- Subscription request pushes.
- A stale XEP-0490 read position (one behind the newest message pushed) is
  still a read: Prosody's archive ids are not ordered.
- The legacy nick-in-text mention does not check longer nicks of the
  room's occupants (`ann` in `Ann Bee`); it stops at `.` and `-`.
- Replacing the same install's old token: mod_cloud_notify's
  `push_max_devices` (5) drops the oldest instead.
- Prosody's own rooms for a phone whose session has ended, where the rooms'
  component does not have [mod_muc_sub](../mod_muc_sub) (anotherim-server's
  has) or the account does not follow the room, unless another device of it is
  in the room: a room writes to its occupants alone.
- In a room on "mentions only", with a desktop in it: a mention of a role or a
  hat ("@moderators") rings no phone whose session is over. MUX tells of it
  outside the room alone; the module sees names, addresses and "everybody".

A push sealed to a key not used for ten minutes costs Prosody 25 to 60
milliseconds of standstill. Many at once, a line in a large room, go one after
the other, with 50 milliseconds for its other work between them:
for 1,000 phones the last rings one to two minutes later. The next lines
within ten minutes go at once. A call never waits.

## Tests

`test/test_seal.lua` checks the box against RFC 7748, NIST GCM and Python's
`cryptography`, and `test/test_module.lua` the module against Prosody's own
libraries with the server a stub (`lua5.4 test/test_seal.lua .` in the
Prosody image).
`tests/prosody.sh` (`make test-prosody`) opens a push with a device's key;
`tests/prosody-combos.sh` has a frozen phone and other clients' registrations beside
ours.
