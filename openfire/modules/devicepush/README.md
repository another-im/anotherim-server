# devicepush

Push notifications (XEP-0357) for Openfire 5.1.2 and later: phones, browsers
and desktops are woken for messages and calls their app did not get. One jar,
MPL 2.0, nothing bundled; PostgreSQL, MySQL, MariaDB or the embedded database.

## Install

Copy `devicepush.jar` into Openfire's `plugins/`, or upload it under Plugins in
the console. No restart. It cannot run beside `pushnotification`: remove that
first. To remove it, delete it in the console; its table `ofAnotherimPush`
and its properties stay for when it comes back.

The log then says "Push is on". These settings of Openfire matter, and the log
names each that is otherwise. In the console, under System Properties:

- `stream.management.requestFrequency` = 1: a phone frozen by its system is
  noticed in seconds. Else it is pushed once its connection ends.
- `route.all-resources` = true: a message reaches all of a person's devices.
- `xmpp.component.idle` = -1, with an App Server connected here: one with
  nothing to push says nothing, and would be disconnected.

Which messages a client has not acknowledged no released Openfire tells a plugin:
there the plugin reads the queue itself, by reflection (5.1.2). Where that fails it
goes without, and the log says so.

`build.sh [OUT]` builds it, with its tests, against the released Openfire.

## Who is pushed

**Any client** (Conversations, Monal and others), through its own App Server:
one push for each message its session did not take, with no session, one held
for resumption, or one that does not acknowledge. A message with a text, or an encrypted
one, says "New Message" and a count of 1; a call and anything else say
nothing. Never who, nor what.

**An app with an apush App Server** ([apushd](https://dev.another.im/another-im/apushd)),
at `push.<domain>` or elsewhere, gets a summary sealed to the device's key. The
rules and the format are [mod_apush's](../../../ejabberd/modules/mod_apush/DESIGN.md):
muted chats and rooms on "mentions only", one push at once and one more after
20 s with the count, quiet while the person is active on another device, a push
that ends a call's ringing or takes a read message's notice away.

**Rooms**: a device hears of a room through a session that is in it. Rooms that
write to an account themselves (MUC/Sub), and mentions sent to it by rooms
elsewhere (XEP-0452), are pushed too.

A registration goes when the App Server refuses it for good, when the same
install enables a new token, after 30 days without an enable, with the account,
and past 20 of one account.

## Properties

`plugin.devicepush.*`, times in seconds, read as they are now.

| | default | |
|---|---|---|
| `plain` | false | `push.<domain>` is another App Server than apushd, for any client |
| `unackedMessage`, `unackedCall` | 5, 2 | wait for an acknowledgement; 0 off |
| `hold` | 86400 | how long a session with push is held for resumption |
| `staleAfter` | 30 | days a registration lasts without an enable; 0 for ever |
| `maxRegistrations` | 20 | of one account |
| `grace` | 120 | quiet while another device is used; 0 off |
| `window` | 20 | a chat's second push waits so long; 0 off |
| `sealedWindow` | 60 | the same for an encrypted room on "mentions only"; 0 no such pushes |
| `deferredMax` | 120 | a held message older than this is dropped |
| `readPush` | true | take back the notice of what was read elsewhere |

## Limits

- One node: in a cluster each would count for itself.
- Counts and what is held are in memory; a restart starts them over.
- After a restart it knows who a person is in a room elsewhere from their app's
  registration alone, until the room is entered again.
- A session that sleeps and is not in its rooms again hears nothing of a room
  elsewhere while another device stands in it.
- A read position is compared by the order of the pushes.
- Messages have their archive's id in the summary with the Monitoring plugin
  alone.

For other plugins: `registrations(username)` and `drop(username, id)` of
`DevicePushPlugin`, plain types, to be found by name.
