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
  withdraws its notification;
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
apushd beside it: nothing to do there. On any other Prosody
of Debian's, the package of `make modules SERVER=prosody` has it
(`prosody/MODULES.md`); by hand:

Prosody 13.0 or later on Lua 5.3 or 5.4 (the Debian and Docker packages
use 5.4); on Lua 5.2 the module does not load and says so in the log.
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
apush_grace_period = 120     -- s: no push for a chat the user is in on another device; 0 off
apush_push_window = 20       -- s: per chat, one push now and one at the end; 0 off
apush_deferred_max = 120     -- s: a held push older than this is dropped
apush_unacked_message = 5    -- s: push a message the session has not acknowledged; 0 off
apush_unacked_call = 2       -- s: the same for a call
apush_read_push = true       -- read pushes on a read elsewhere
```

mod_cloud_notify's own options keep their meaning for other apps.

## What it keeps

In memory, per host: counts, read times, windows, calls of the last two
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

A name or nick in the summary is cut to 128 characters, and a message,
archive or call id over 128 bytes left out: past 3072 characters the push
service passes no summary on. A summary still too long (a JID of kilobytes)
goes without its name, nick and ids, or as a bare wake.

A registration the push service refuses for good (a dead token, a secret
that is not valid) is dropped at the first such answer, through
mod_cloud_notify's own disable: 13.0's mod_cloud_notify never drops one for
an error, whatever its `push_max_errors`, as its error handler fails. One
without a device key gets contentless pushes, and no read or call-end push.
Every publish that is not a message names its kind in the clear
(`apushKind`: `voip`, `wake`, `read`, `callend`), with a key or without:
apushd from 0.6 takes a publish with no field of ours for a stock
module's.

## What it does not do (that the ejabberd module does)

- An iPhone's calls through PushKit, at an apushd that is not the server's
  own: the public path never sends to PushKit (`push.another.im`), and a
  call reaches the iPhone as a message. With an apushd of its own
  (`push.<domain>` as a component, as anotherim-server's Prosody has it) a
  closed iPhone rings: its second registration, for calls alone, is kept
  beside the session's.
- Subscription request pushes, and the Matrix gateway's call invites.
- A stale XEP-0490 read position (one behind the newest message pushed) is
  still a read: Prosody's archive ids are not ordered.
- The legacy nick-in-text mention does not check longer nicks of the
  room's occupants (`ann` in `Ann Bee`); it stops at `.` and `-`.
- Replacing the same install's old token: mod_cloud_notify's
  `push_max_devices` (5) drops the oldest instead.
- Prosody's own rooms for a phone whose session has ended: a room writes
  to its occupants alone, and the module never sees such a message.

## Tests

`test/test_seal.lua` checks the box against RFC 7748, NIST GCM and Python's
`cryptography`, and `test/test_module.lua` the module against Prosody's own
libraries with the server a stub (`lua5.4 test/test_seal.lua .` in the
Prosody image).
`tests/prosody-apush.sh` (`make test-prosody-apush`) runs the module in a
Prosody 13 container beside apushd and checks every case above with a
device's key.
