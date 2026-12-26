# mod_apush

What another.im's devices are woken for, and what they are told. A plugin
for ejabberd's own `mod_push`: `mod_push` does XEP-0357 (enable, disable,
storing registrations, publishing to the App Server, dropping a
registration the App Server refuses), and `mod_apush` decides each push.
The App Server is `apushd`.

Only apush registrations are its: an enable whose publish-options carry
`apushEncryptionPublicKey`, `apushCalls`, `apushMuted`,
`apushMentionsOnly` or `apushQuiet`, fields only another.im's clients set (each sends a
key or `apushCalls`). Every other registration -- Conversations' with a
`secret` only, Monal's with its own `pushModule`, one with no form at all
-- is `mod_push`'s alone: stored as the client sent it, and every push to
it (a call, a message, a receipt, the keepalive's wake-up) goes out as
`mod_push` makes it, with none of the rules below, no rewrite, no grace
period and no window. `pushModule` alone makes no registration apush.
Except at this server's own push service (`push.<domain>`, apushd), which
takes apush registrations only: an enable there without apush fields (an
app from before them) is refused with `bad-request`, and one stored
before that is pushed nothing. apushd could only wake such a device for
every stanza, receipts and all, with nothing to show.

```yaml
modules:
  mod_push: {}              # its defaults: notify_on all (a call has no body;
                            # mod_apush decides), include_body "New message",
                            # a stand-in and never the text, no sender
  mod_push_keepalive: {}
  mod_apush:
    enabled: true           # false: push is mod_push's alone, no registration lost by it (below)
    grace_period: 120       # seconds, per chat; 0 turns it off
    deferred_max: 120       # seconds: an older deferred push is dropped
    push_window: 20         # seconds; 0 turns it off
    sealed_window: 60       # seconds; 0 turns the sealed wake off
    unacked_message: 5      # seconds; 0 turns it off
    unacked_call: 2         # seconds; 0 turns it off
    stale_after: 30         # days; 0 turns it off
    read_push: true         # false turns it off
```

`enabled: false` is for a server whose App Server is another program (Monal's
fpush at `push.<host>`, say). Nothing is decided, sealed or announced then.
Two pushes are not sent, since each would cost its registration with a stock
`mod_push`: one to an App
Server under a host of this server that is not connected, and one of another.im's
own registrations at `push.<host>`. Such a registration at a foreign App Server
is pushed the stock way, less its `apush*` fields: the account, the key and the
muted chats are told to nobody. Turned on again, all of them are there.

`include_body` is for the other clients' registrations: `mod_push` then
says of each push whether a message made it, and an App Server such as
apushd's public path shows a notice for one and only wakes the app
otherwise; with `false` it cannot tell. An apush
registration's push is `mod_apush`'s own either way. `true` would send the
messages' text to the App Server.

## Another server's App Server

An app may register at a public App Server, another server's apushd
(`push.another.im`; apushd's README, "Other servers"), where this server
runs none. Nothing to configure but federation with it. The account's own
disco#info names `https://ns.another.im/push/apush/0`; libtacky (1.5 on)
then gives this server its key, calls and lists with that registration, and
without the feature a plain one. The App Server gets `pushModule`,
`secret` and `apushTag` as the client gave them (it signed the tag into the
secret), the sealed summary, `apushKind` and `apushCollapse` as our own
apushd does, and beside a message's summary, and a call's without a key,
`last-message-body` with the text `New message`. PushKit (an iPhone's calls
to a closed app) needs an apushd of the server's own. `prosody/modules/mod_apush`
does the same.

## What a client registers

The enable's publish-options form:

| field | |
|---|---|
| `pushModule` | for apushd: which push service |
| `apushEncryptionPublicKey` | the device's X25519 key, base64 (32 bytes); without it a push carries nothing but its kind |
| `apushCalls` | `only` (iOS PushKit: calls and nothing else), `also` (FCM, Web Push), or absent (messages only) |
| `apushMuted` | list: `<bare-jid>` or `<bare-jid> <unix-until>` |
| `apushMentionsOnly` | list: `<room-bare-jid> <our-nick>` |
| `apushQuiet` | list: `<bare-jid>`, or `<room-bare-jid> <our-nick>` for a room: chats pushed quietly (libtacky 1.3's quiet level) |
| `apushRead` | `1` (or `true`): the device withdraws a chat's notice on a read push, silently (below); the Android app sends it, a browser or a desktop does not |
| `apushSealed` | `1` (or `true`): the device is woken for encrypted messages in its mentions-only rooms (the sealed wake, below). For an app that can connect when woken and show nothing: Android. Not for a browser, which must show a notice for every push, nor yet for an iPhone |
| `apushNickMentions` | `1` (or `true`): our nick written in a room's body is a mention too, the legacy rule below (libtacky's `muc_legacy_mentions` setting); absent: only explicit mentions count |

At an apush enable the module adds `apushAccount` and `apushResource`, the
account and resource that sent it, overwriting anything the client put
there. A malformed key or `apushCalls` is refused with `bad-request`. The
lists are normalised (lower case, IDN domains as A-labels) and cut to 1000
values of at most 3071 bytes, 128 KiB per list. No `apush*` field but
`apushTag` reaches the App Server.

### Two registrations in one session

`mod_push` keeps one registration a session, stored under the session's
id: a pending session is pushed through it alone (from a cache, and a
lookup that fails on two), the archive's path leaves the session's out
while it is there, and an App Server's refusal or another enable of the
node deletes by that id. The iOS app registers two in one session, the
alert token's and PushKit's (libtacky enables a device's targets
together), so a second apush enable of another node with the same App
Server in a session that has one is kept by `mod_apush` (`db_type`,
`default_db`'s: the `apush_sibling` table in SQL, made at start, or in
Mnesia) and answered by it, never reaching
`mod_push`. Every push `mod_push` sends to the session's registration --
pending, archive, offline, the keepalive's wake-up -- goes to it too,
decided as a registration of its own (its calls, its window); a final
refusal (`item-not-found`, `policy-violation`, `forbidden`, `not-acceptable`)
drops it alone, as `mod_push` with our patch does its own. A disable of its node is answered here.
Enabling the session's own again keeps it; the next session's enables
make the pair again, in whichever order they come, and drop what the
session before left. `mod_client_access` does not list it. The daily
sweep drops a sibling of a session older than `stale_after` days, as it
does `mod_push`'s registrations. With SQL, a Mnesia `apush_sibling` table
from before is copied in at start and dropped.

## What wakes a device

- an incoming message with a body or an OMEMO 0.3 payload, or an album's
  body-less announcement (XEP-0447 `<file-sharing/>` without sources yet):
  a message (an OMEMO 2 message has its fallback body; below);
- an incoming XEP-0353 `<propose/>`: a call, to registrations with
  `apushCalls`;
- the keepalive's wake-up before a session times out: a wake-up, to every
  registration but PushKit's;
- the user reading or writing a chat on another device: a read push, to
  the registrations that asked for it (below);
- a call it was rung for answered or declined on another device, or
  given up by the caller: a call-end push (below);
- a new presence subscription request (someone asks to see the user's
  presence): a subscription request push (below).

- an encrypted message in a mentions-only room: a sealed wake, to the
  registrations that asked for it (below).

Nothing else: receipts, markers, chat states, key transports, errors,
anything the account sent itself (a sent carbon, a note to self). Nor what
is archived but is no new thing to see, one push per album, poll or
location, by its elements in the clear: an album's per-file source
attachment (`<sources xmlns='urn:xmpp:sfs:0'/>` with XEP-0367's
`<attach-to/>`), and a
XEP-0308 correction moving a live
location (`<live xmlns='https://ns.another.im/live-location/0'/>` or a `<geoloc/>`).
Nor what changes a message already there rather than bringing one, whose
body is a fallback or the same message again (the user, 2026-11-06: "dora ·
garden club -- 72 new messages", the room's last message not dora's):
any other XEP-0308 correction, a XEP-0424
retraction (`<retract/>` of `urn:xmpp:message-retract:1` or `:0`, also in
XEP-0422's `<apply-to/>`), a XEP-0425 moderation (`<moderated/>`, likewise)
and a XEP-0444 `<reactions/>`, with a body or none. None of them is pushed
or counts in the chat's `count`; libtacky alerts for none of them either.
A caption (`<attach-to/>` with XEP-0428's whole-body fallback for
`urn:xmpp:sfs:0`) is held like a muted chat's message unless it mentions
us: its album or file was pushed. What only an OMEMO payload carries
cannot be seen and is pushed as any message, unless the sender marks it:
a message with `<no-push xmlns='https://ns.another.im/hints/0'/>` as a direct
child (any `kind`; libtacky's `docs/protocol/hints-0.md`, put beside
an OMEMO envelope too) is never pushed nor counted, and is picked from a
pending queue only when no other message is there. A caption or a hinted
message still pushes when it mentions us or is a XEP-0461 reply to us (to
the account, or in a room to our nick there, which is known for
mentions-only rooms only).

Sealed signals (interop#9 S15). An OMEMO 2 envelope (`urn:xmpp:omemo:2`)
with no `<body/>` beside it is no message: never pushed, never counted,
and not the user reading or writing the chat when the user sends one. A
client's OMEMO 2 message carries XEP-0384's fallback body (libtacky's,
Kaidan's), a receipt, marker, reaction or chat state sealed in the
envelope none (Kaidan seals its receipts and chat states already). The
server's disco#info names `https://ns.another.im/hints/0#sealed-signals` for it, and
libtacky seals its receipts, markers and reactions in an OMEMO 2 chat
only when both servers of the chat name it. The user's own sealed
`<displayed/>` is invisible here; the XEP-0490 read position the same
read publishes starts the chat's count over. OMEMO 0.3 is as before: its
payload is a message, with a fallback body or without. When a
session goes pending, its queue is searched for a call first, then a
message (not one pushed already, below); a queue with neither wakes
nothing.

A message or call sent to a session with stream management that the
client has not acknowledged `unacked_message` seconds later (a call
`unacked_call`) is pushed, the session marked away first (until the
client acknowledges; what the user did there holds no other device in
the grace period meanwhile) and otherwise left as it is: a phone's app the
system froze or cut off keeps a connection that looks open until
stream management's `ack_timeout` or `mod_ping` end it, and `mod_push`
pushes only for a session held for resumption. A client that is fine
acknowledges at once; a push it gets anyway the app drops by the
summary's `id`. One check per session, due at the earliest stanza's
time and covering every stanza sent up to the newest; what it pushed is
not pushed again by a later check nor when the session goes pending. It
goes to the session's own registration when the session enabled push,
else to the account's registrations no online session made (except for a
chat message `mod_mam` archived: `mod_push`'s archive hook pushed those),
apush registrations only and under all the rules here. Not the account's
own messages, carbons either way, nor a room's echo of our message;
nothing for a session without stream management.

A push to a service under one of the server's hosts (`push.<domain>`)
that is not connected -- apushd restarting -- is not routed: ejabberd
would answer it with `remote-server-not-found` (`cancel`), and `mod_push`
deletes the registration for that, leaving the device without pushes until
its app enables them again. An apush registration's message is held
instead, as the grace period defers one: the latest per chat, until the
service is connected again (looked for every second), decided again then
(read meanwhile, muted, the app open: not sent), and dropped when older
than `deferred_max`. The held messages go some 200 a second (apushd takes
512 at once), calls without that wait. A call (XEP-0353) is held up to a
minute, and not sent if it was answered, declined or given up meanwhile. A
read push, a call-end push and a subscription request's push
are dropped, and so is any push of a registration that is not apush's. A
remote service, over s2s, is left alone.

A summary's name and nick are cut to 128 characters, and a message id,
archive id or call id longer than 128 bytes is left out: apushd drops an
envelope past 3072 characters and pushes without it, so a sender choosing
long values would otherwise turn the push contentless. A summary past the
limit still (a sender's address of a thousand characters) is not pushed.

A read position (XEP-0490) or a `<displayed/>` marker that names a message
pushed before the newest one pushed for the chat reads the chat up to that
message only: no read push, the count stays. Archive ids are compared as
numbers when both are (ejabberd's own); another server's room's ids, and a
marker's message id, by the order the messages were pushed (the last 16 a
chat).

A message from a chat on `apushQuiet` is pushed flagged `quiet` and
`silent` (below), unless it is a room's message that mentions us, which is
flagged `mention` as ever; `apushMuted` wins over it. A room's private
message is its own chat, never quiet with the room.

A message is held when its chat is muted, when it comes from a
mentions-only room and does not mention us, or during its chat's grace
period: for `grace_period` seconds after the user was in a chat on one
device (a message, a `<displayed/>` marker, a XEP-0490 read position,
typing -- XEP-0085 composing, paused or active --, a reaction, a
correction or a retraction there, or a XEP-0352 `<active/>` after
`<inactive/>` from a session whose last such chat it is), their other
devices are not woken for that chat's messages. The grace period is per
chat (the owner, 2026-12-14): a message of any other chat is pushed at
once, though it reached the busy device too, and an `<active/>` from a
session that has not been in a chat yet holds nothing -- as long as that device is still
there: a session online, not held for resumption and answering (not
marked away for want of an ack, below). Each resource keeps its own time,
so the phone's own app reading after a push does not end the laptop's.
What a client sends by itself is no activity: a receipt, `<inactive/>`,
`<gone/>`, any signal sealed in OMEMO 2 (libtacky seals the receipt of
each incoming message), and an `<active/>` said again after `<active/>`
or as a session's first word (libtacky says its CSI word again after
every resumption; the last word is kept in the session and carried over
to the resumed one). A call is never held.

A message held by the grace period is deferred, not dropped: the latest
per registration and chat is parked in the host's window process and
looked at again when the grace period ends, or at once when a session of
the account is marked away or closes. Then it goes out as a trailing push
does (counted when it was held), unless the user read or wrote the chat
meanwhile, the registration's own session is active again (its app has
the message), the message is older than `deferred_max` seconds by then
(dropped: no burst of stale pushes), or the user is still in the chat
elsewhere (deferred again). A
message push that goes for the same registration and chat meanwhile
takes its place.

A message push that goes late is not sent for a message the user read or
wrote the chat after it came, on any device: one a session did not
acknowledge (`unacked_message`), the one a session going pending picks
(it picks one not read since), one the grace period deferred. Its read
push, if any, went before it, so the notice it put up stayed (the owner,
2026-12-08: a reply read on the laptop at once, the phone, staying
connected but not answering, pushed it two minutes later at the grace
period's end). When the message came is the time the session's queue
noted, or now for a push that goes as it comes; the user's last read or
write per chat is kept in memory on this node for 25 hours.

A room's message mentions us when it says so explicitly (libtacky#55),
and we did not send it:

- a XEP-0372 `<reference type='mention'/>` whose `uri` is `room/our-nick`
  (a mentions-only room) or the account's bare JID;
- a XEP-0513 `<mention xmlns='urn:xmpp:mentions:0'/>` with `occupantid`
  our XEP-0421 occupant id in the room, `jid` the account's JID, or
  `mentions='urn:xmpp:mentions:0#channel'` (everyone). The occupant id is
  recomputed as `mod_muc` makes it, from the room's salt (read from the
  room's process by `mod_apush_muc`, a beam shipped beside `mod_apush`'s,
  and kept 10 minutes per room; 26.09's form, or upstream master's since
  b33f2cc64, which drops the room's JID and keeps the salt base64 in the
  stored room: the release's `#state{}` tells which), so it matches only in this
  server's own rooms; a room it cannot reach is no match. A push for an
  offline MucSub subscriber is decided in the room's own process, which
  cannot ask itself: there the salt is the one stored with the room, so
  in a temporary room such a subscriber's occupant id does not match.
  XEP-0513 0.1.1's form is read too: a `<mention/>` in a `<span/>` of
  XEP-0394's `<markup xmlns='urn:xmpp:markup:0'/>`, of `type`
  `urn:xmpp:mentions:0#occupant` with `target` our occupant id, or
  `urn:xmpp:mentions:0#channel`; one with `active='true'` never counts. A `<mention/>`
  with `<noping/>` never counts, nor one with `<active/>` (a push is for a
  user who is not active), nor the groups by role, affiliation, hats,
  space or server (`#moderators`, `#member`, `#hats`, `#space`,
  `#server`, ...);
- a XEP-0461 `<reply/>` whose `to` is `room/our-nick` or the account (a
  reply to our message), in every room.

Our nick in the body alone is no mention, unless the registration carries
`apushNickMentions` `1` (libtacky's `muc_legacy_mentions`, off by
default). Then the legacy rule adds our nick as a whole word anywhere in a
body the server can read, caseless, with or without a leading `@`, whether
or not the message marks its mentions (`Privet, Max`, `@max:` name `Max`;
`Maximum`, `Maxi` do not), never inside a link (`https://example.com/max-bridge`,
`www.`, `xmpp:`, `mailto:`) or a code span (`` `max` ``, a ```` ``` ```` block),
nor where a longer nick of the room's present occupants is written whole
(`Ann Bee`, `ann.bee`, `Ann-Marie` name those, not `ann`). The occupants
are read from the room's process (`mod_apush_muc`) for a room of this
server's `mod_muc`, only once our nick is found; for any other room
(another server's, a component's such as MUX), and for an offline MucSub
subscriber's push, which the room decides in its own process, our nick
ends at no `.` or `-` that a letter or digit follows (`ann.bee`,
`Ann-Marie` are not `ann`, `Ann Bee` still is). The module knows our nick
only in a mentions-only or a quiet room.

The mentions sit outside the body, so in an OMEMO room only the
references and `<mention/>`s can match. Our own message (one of our nicks
as sender, or our occupant id stamped on it by the room) is never a
mention. A mentions-only room pushes its mentions only; a room on every
message pushes all of them, the mentions flagged in the summary.

A room's message for a member with no session there is pushed from a
MUC/Sub wrapper of any room, `mod_muc`'s own or one that came as XML
(another server's over s2s, a component's such as MUX), and from a
XEP-0452 notification (`<mentions xmlns='urn:xmpp:mmn:0'/>` around a
`<forwarded/>` groupchat message). What came as XML is read only from a
room's JID, `room@service`, the service neither one of this server's hosts
(an account's PEP) nor one of its pubsub services (whose items any account
may write), and the message inside must be a groupchat message of that
room's. The notification is a mention when the user bookmarked the room or
lists it in `apushMentionsOnly`; from another room it is a room's message
like any other. A wrapper with the push hint of kind `own` is the sender's
own copy and no push. Only `mod_muc`'s own rooms are asked for a salt. A
carbon is opened only when it comes from the account's own bare JID
(ejabberd lets a forged one from anyone through).

**A desktop in the room.** A room gives a member no wrapper while any device
of his is an occupant, and one that comes while a desktop is online goes to
the desktop. So a room's line that reaches any session of the account, as an
occupant or in a wrapper, is decided for the account's registrations whose
device has no session too, as if it had come for that device alone. A desktop
that merely stands in the room silences nothing; one that is used there holds
the push by the grace period.

- One push per registration and line, whichever way and session comes first:
  by the room's own stanza-id, else by the sender and the message's id.
- Never the user's own line: known by the id one of their sessions sent, the
  real address in this server's rooms, or the nick or occupant id a session
  entered under. Not known: a device under another nick in another server's
  room that has no occupant ids.
- Never a room's history. Until the room has sent its subject any `<delay/>`
  is history, afterwards only the room's own.
  Nor a wrapper `mod_offline` had kept while nobody was online and hands to a
  client that signs in: its `<delay/>` is of this server.
- From an occupant's line only a room the phone's app knows: in the bookmarks
  (XEP-0402, looked up once a minute) or on one of the registration's lists.
  Else looking into a large room with another client would start the phone
  ringing. So a topic set to every message that is in no bookmark stays
  silent while a desktop stands in it.
- What it costs: a line to 1,000 occupants on one node took 6 to 24 ms for all
  their sessions together where nobody has a phone without a session, and up
  to 0.2 s where all have and 1,000 pushes were made (measured in the module's
  test node). An account's registrations come from `mod_push`'s cache; what is
  not in it is looked up beside the session, whose stream does not wait.

A burst is one push and at most one more: per registration and chat, the
first message push goes out at once and opens a window of `push_window`
seconds. The message pushes after it in the window are held; when the
window closes, if any was, the latest goes out with the count it has then,
and the window ends. Reading or writing the chat cancels that trailing
push and the window, and so does the grace period when it applies by the
time the window closes. Calls and wake-ups are never held and open no
window, and nor is a room's message that mentions us: it goes out at
once with its `mention` flag, opening the window or keeping the open one,
and stands for what was held so far (its count includes them), so the
trailing push is still the latest message's. The trailing push is sent
as `mod_push` sends any (to the registration as stored then; an error
answer drops it).

## The read push

A notice a push put up on a phone whose app is frozen or killed stays
until that app connects, though the user read the chat elsewhere (the
user, 2026-11-06: "dora · garden club -- 72 new messages" on the lock
screen, the room read on the desktop long before). So when the user reads
or writes a chat on one device -- what starts the grace period and the
chat's count over: a message with content, a `<displayed/>` marker, a
XEP-0490 read position -- and the chat has a count, each of the account's
apush registrations that

- asked for it (`apushRead`), and is not PushKit's (`apushCalls=only`),
- was made by another resource than the one that read,
- was pushed a message of that chat since its last read push (per
  registration: a window's trailing push and a sibling's count too), and
- has no active session: none online, or one held for resumption, or one
  that has not acknowledged what was pushed for want of an ack (above)
  until the client acknowledges it; an active app hears the read itself:
  the carbon of what was written or marked there, or the account's
  XEP-0490 read position, which this module sends on at once to a session
  that is XEP-0352 inactive (`c2s_filter_send`), where `mod_client_state`
  would queue it with the PEP events until the device says `<active/>` --
  for a room the read position is all there is, and a phone that keeps
  its session kept the room's notice (the owner, 2026-12-08),

is sent one push for the chat: the summary
`{"v":2,"kind":"read","account":...,"chat":...,"t":...}`, `t` the
server's time of the read in unix milliseconds, sealed as any, nothing
else in it (no name, no count, no id), and `apushKind: read` in the clear,
no collapse tag. apushd sends it over FCM as a data message at normal
priority, over APNs as a silent background push (never an alert, never to
PushKit), over Web Push as a body of kind `read`. It is never held by the
window or the grace period, and goes once per message push at most: the
next needs a message pushed there again (no time window, so a notice pushed
right after a read push still goes at the next read). In memory on this node, as the
counts. `read_push: false` turns it off.

The chat is the one the summaries name. A room's private message is its
own chat there (`room@service/nick`), but a read or an answer of it is
taken as the room's bare JID (`read_or_written`, as for the count): its
notice is not withdrawn by a read push, and reading it counts as reading
the room. Left as it is.

## The call-end push

A 1:1 call rings every device of the account. One whose app is frozen or
killed was rung by a call push, and nothing told it the call was over
when the user answered on the desktop or the caller gave up -- the
desktop's `<proceed/>` carbon and the caller's `<retract/>` are no push
-- so it rang to its own deadline (r14). So each XEP-0353 call pushed to
a registration (a `<propose/>`) is remembered for
120 seconds, in memory on this node: the account and the call's id, the
caller, and each registration pushed (App Server, node,
`apushResource`). Then, once per call, the first of

- a message the account sends from resource R with a
  `urn:xmpp:jingle-message:0` `<proceed/>`, `<accept/>` or `<reject/>` of
  that id: `"reason":"elsewhere"`, to each remembered registration not
  made by R;
- a `<retract/>` (or `<finish/>`) of that id from the caller's bare JID
  to the account, seen in whichever of its sessions it reaches (a pending
  one too, `user_receive_packet`) or, with no session at all, on the
  offline path (`offline_message_hook`): `"reason":"retracted"`
  (`"elsewhere"` for a finish), to each remembered registration

sends one push of kind `callend`:

```json
{"v": 2, "kind": "callend", "account": "ann@example.org",
 "chat": "bob@example.org", "id": "call-1", "reason": "elsewhere",
 "t": 1764979200000}
```

sealed as any, `apushKind: callend` in the clear, no collapse tag.
apushd sends it over FCM as a high-priority data message kept a minute,
over APNs as a silent background push kept two minutes (never an alert)
and through a PushKit module as a VoIP push, now or never, over Web Push
as a body of kind `callend`. It goes through `mod_push` as the read push
does (a sibling's as a sibling's), is never held by the window, the grace
period or the read window, and goes whether the registration's session
looks active or not (a device ignores a callend for a call it is not
ringing) -- but to a registration that takes calls only (iOS PushKit,
the only one an iPhone is pushed a call through) only while its session
is not active: iOS wants every VoIP push reported as a call, which an app
holding no call any more can only do by reporting one and ending it at
once, and an app whose session is up hears the end itself. The call is
then forgotten: a second answer, or a retract after it, sends nothing.

## The subscription request

A presence subscription request reaches the account's available sessions
only: with none (the phone's app killed) ejabberd routes it nowhere and
stores nothing offline -- a presence is no message, so `mod_push` hears
of nothing -- and with a session held for resumption `mod_push` pushed
the presence, which was no message here either. The request stays
pending and comes again at the next login; until then nobody knew. So on
`roster_in_subscription`, after `mod_roster`'s verdict (priority 60),
a request `mod_roster` lets through -- a new pending one: not one already
pending (the requester asking again, or a login re-sending it), not from
a contact already allowed to see the presence (`from`, `both`), not
pre-approved, all of which ejabberd answers or drops itself, and not one
answering the user's own request (the item at `to` or `both`, or an ask
out: the user asked first, and the client accepts it with no question),
and not one a transport (XEP-0100) the user is subscribed to sends on a
contact's behalf -- the requester's domain in the roster at `to` or
`both`, and a component of this server, not one of its hosts (a gateway
such as tackygram asks for each of its contacts; the client approves
those with no question; a federated server the user is subscribed to is
no transport); a sender the
account blocks never gets this far, ejabberd checks the privacy list
first -- is pushed to each of the account's apush registrations whose
session is not active (none online, held for resumption, or not
answering, as for the read push; an active app shows the request
itself):

```json
{"v": 2, "kind": "subscribe", "account": "ann@example.org",
 "chat": "carol@example.net", "name": "carol@example.net", "claimed": "Carol",
 "status": "Hi, it's Carol from work"}
```

- `chat`: the requester's bare JID.
- `name` and `claimed`: as a message's (below). The request's XEP-0172
  `<nick/>` is `claimed`: `mod_roster` writes it into the roster item it
  keeps for the unanswered request, and that item gives no name.
- `status`: the request's `<status/>` text, at most 200 characters; absent
  when there is none.

Sealed as any, nothing in the clear (no `apushKind`, no collapse tag):
apushd sends it as it sends a message, an alert. Not to a registration
that takes calls only (PushKit), not when the requester is in the
device's `apushMuted`, and not within the requester's chat's grace
period (the user is in that chat on another device, which shows the
request). A request is not held by
the window, and it is no mention: a mentions-only list does not hold it.
One push per requester: a request asked, cancelled and asked again is not
pushed again for 24 hours after a push of it went (when none went -- every
session active, or every device's verdict a drop -- the next one is
pushed), unless the user answered it (`subscribed` or `unsubscribed`, or
removed the roster item) meanwhile. In memory on this node.

## Registrations that pile up

Nothing in XEP-0357 removes a registration a client has forgotten: a
reinstall or a wiped profile leaves the old token behind, a new token
(FCM rotates them; a UnifiedPush endpoint is new per install) is enabled
beside the old one, and the App Server reports a token dead only when the
push service says so, never for a PushKit token that takes calls only or a
UnifiedPush endpoint its server still accepts. Two things keep the table
clean:

- An apush enable replaces the same install's earlier registration: the
  account's at the same App Server with the same `apushResource` and
  `pushModule` under another node is deleted (under the same node,
  `mod_push` replaces it itself). Without a `pushModule` nothing is
  replaced.
- Once a day (an hour after the module starts, then every 24 hours) the
  host's process deletes every registration that no session has enabled
  for `stale_after` days, exactly as `ejabberdctl delete_old_push_sessions`
  would: `mod_push` stores a registration under the timestamp of the
  session enabling it, and the clients enable on every connect, so one
  older than that is one no device has refreshed since. Any client's and
  every host's go, as the command does. A phone silent for that long gets
  push again at its next launch.

## The sealed wake

Whom an encrypted message mentions the server cannot read. So a phone with
an encrypted room on "mentions only" heard nothing while its app was closed.
With `apushSealed` it is woken for such a message: it connects, decrypts, and
rings if it is named. The account's disco#info names
`https://ns.another.im/push/sealed/0` where the server does this.

The sender may say in the clear that somebody is mentioned, never whom:
`<mention xmlns='https://ns.another.im/hints/0' any='1'/>` beside the
envelope (libtacky 1.5 on).

| the message | the phone |
|---|---|
| `any='1'` | woken at once |
| `any='0'` | not woken |
| no sign, or another value | woken at once, then at most once per `sealed_window` for all such rooms of the account together |

- Encrypted is OMEMO 0.3 with a payload, OMEMO 2 with its fallback body, or
  Megolm (`<event xmlns='https://ns.another.im/megolm/0'
  type='m.room.encrypted'>`) with its body.
- `any='1'` also wakes for what is no push otherwise: a correction, a
  caption, a message with `<no-push/>`. Nothing wakes for the user's own
  message, a muted room, or an envelope with nothing beside it.
- A message the server can read is judged as ever. A mention in the clear
  and a XEP-0452 copy are ordinary, loud pushes.
- The window: what comes in it is held, and is one wake at its end. After
  ten wakes in a row the window is ten minutes, until one ends with nothing
  held or the app is in use (XEP-0352 `<active/>`; merely connecting does
  not count, since every wake makes the app connect).
- The brake: a registration has ten wakes, and one more every six minutes;
  at another server's App Server five, and one every twelve. Wakes with no
  sign leave half of them to the signed. This is what apushd lets through
  for FCM; it drops the rest without a word. What is over it is held here and
  is one wake later. Two accounts on one phone have a brake each, and apushd
  counts them together.
- A room the user is in on another device wakes nothing until its grace
  period is over; other rooms do not wait for it. What is held is dropped
  once the user has read the room, the phone has connected, its session is
  active, or the registration is switched off.
- When a session goes pending with a loud message and an encrypted line in
  its queue, the loud push stands for both, if it goes. If it is only
  deferred, the line's wake goes by itself. Of several encrypted lines one
  goes for all, chosen among those whose room is not held.
- An account has at most 20 windows open at once, and all sealed wakes
  together half of the host's 10,000.
- While apushd is away the wake is held until it is back, an hour at most.
- Several encrypted lines a session does not acknowledge are one wake.

**A room the phone only joined.** In a room of `mod_muc` it is an occupant
as long as its session is held. `mod_push_keepalive` holds a sleeping session
for `resume_timeout`, but five minutes only from the first message with a
body on, whether that one is pushed or not. For a session whose registration
is this module's only a push the user hears of does that: a line that wakes
nobody, or wakes silently, leaves the time as it is. It is not begun anew
either. Other clients' sessions are as before.

The price is memory: what wakes nobody waits in the session's queue for up
to a day instead of five minutes. 1,000 OMEMO lines of a room with 30
devices took 20 to 28 MB of a session's process, 1,000 Megolm lines 3 MB.
And a phone that resumes gets the whole queue before anything new, a call
too. So the day has a bound: from 1,200 stanzas or 32 MB on the next message
with a body gives the session its five minutes again, for every phone. One
that asked for sealed wakes is woken before, at 1,000 stanzas or at the 32
MB (the brake counts it like a wake with no sign; its envelope names no
line): it connects and takes its queue. One that does not come, or is off,
is out of the rooms it only joined until it connects again.

**What this costs.** Anyone in the room can write `any='1'`. It makes no
phone ring, since the app decides after decrypting, but one person can use up
a phone's ten wakes, and a real mention then waits up to six minutes. The
server does not count per sender.

apushd gets `apushKind` `wake` with `apushSealed` beside it: `any` for a
signed message, `1` for the others. An apushd that does not know the field
sends it as a wake-up, and drops it for UnifiedPush. A plain wake-up is
unchanged, and a registration without `apushSealed` never gets the new kind.

## What a device is told

A JSON summary sealed to the device's key:

```json
{"v": 2, "kind": "message", "account": "ann@example.org",
 "chat": "bob@example.org", "name": "Bob", "count": 3,
 "id": "m1", "archive_id": "1712345", "t": 1764979200000}
```

- `t`: the server's time in unix milliseconds when the summary was made
  (every message summary, mentions and quiet ones too). A read push
  carries the read's `t`; a device withdraws a notice on a read only
  when its `t` is not older than the newest message push's `t` it showed
  for the chat, since a read push at normal priority can arrive after a
  later message's. A call's and a call end's carry it too: a device rings
  for a call push only while the call could still be ringing, so one
  sent again later rings nothing. A summary without `t` is from an older
  server.

- `name`: the user's roster name for the contact, else the sender's bare
  address (`chat`; past 128 characters the end of its local part is cut,
  not the domain). A sender has no say in it once the user has named them;
  one whose request the user accepted without giving a name is in the roster
  under the nick of the request. The same for a call, a subscription request
  and a gateway's contact. For a room, its name in the
  user's bookmarks (XEP-0402), absent when there is none, and `nick` the
  occupant's.
- `claimed`: only where the roster has no name: the one the sender gives
  themselves (the stanza's XEP-0172 `<nick/>`). Nobody has checked it: an app
  shows it beside the address and as a claim, or not at all, never in its
  place. Absent when there is none, and when the summary would be too long
  with it.
- `name`, `nick` and `claimed` are one line of at most 128 characters:
  control characters are spaces, marks of direction and characters of no
  width are left out.
- `chat`: a room's private message is its own chat, `room@service/nick`.
- `count`: messages from that chat the user was told of since they last
  wrote or read there. Kept in memory on each node.
- `mention`: `true` on a room's message that mentions us (above), in a
  mentions-only room or one on every message; absent otherwise, never
  `false`. The apps ring for it where a room's other pushes are silent.
- `silent`: `true` on a message sent quietly, one carrying
  `<silent xmlns='https://ns.another.im/hints/0'/>` (libtacky's
  `docs/protocol/hints-0.md`) or XEP-0334's proposed `<no-notify
  xmlns='urn:xmpp:hints'/>` beside its body or `<encrypted/>`; absent
  otherwise. It is pushed all the same (counted, muted, held as any
  message) and the device posts it with no sound, vibration or banner.
  Nothing in the clear says so.
- `quiet`: `true` on a message from a chat on `apushQuiet` that does not
  mention us, with `silent` `true` too, so an app that knows `silent` only
  posts it quietly as well; absent otherwise. Nothing in the clear says so.
- a call: `"kind": "call"`, the caller's `chat`, `name` and `claimed`, its `id` and
  `media` (`audio`, `video`).
- a call over: `"kind": "callend"`, the caller's `chat`, the call's `id`
  and `reason` (`elsewhere`, `retracted`; above).
- a subscription request: `"kind": "subscribe"`, the requester's `chat`,
  `name`, `claimed` and `status` (above).
- a wake-up: `"kind": "wake"`.
- a sealed wake: `"kind": "sealed"`, the message's `id` (the newest one's),
  `t`, and `any`: `true` when its sender said that somebody is mentioned,
  else `false`. With `true` also `chat`, the room, and `name`, its
  bookmark's, for a phone that cannot decrypt. Spaces after the JSON bring
  every one to 1024 bytes, inside the seal: its length would tell Google or
  Apple that somebody was mentioned. A long `name` is cut to fit.

Sealed as `1 || ephemeral X25519 key (32) || nonce (12) || AES-256-GCM
tag (16) || ciphertext`; the key is HKDF-SHA256 of the shared secret with
a zero salt and `apush-v2` as info, and `apush-v2` is the associated data
too: libtacky's `tackycrypto::box_open apush-v2` opens it. In the clear apushd gets only `apushKind`: `voip` for a call, `wake`
for a wake-up, `read` for a read push, `callend` for a call-end push (nothing for a subscription request), and on a message `apushCollapse`, the chat's tag, which
apushd gives APNs as `apns-collapse-id` so that the chat's notification
replaces the one before: base64url without padding of the first 16 bytes
of HMAC-SHA256(the secret, account || 0 || chat), the chat as in the
summary, the secret derived from the Erlang cookie (the same on every node
of a cluster; 32 random bytes on a node that is not distributed). It names
no chat.

## A cluster

The grace period, the counts, the push windows, the sealed wakes' and deferred pushes, the
calls remembered for the call-end push and the subscription requests
pushed are in memory on one node per account: a hash of the account over
the running nodes. Every push decision about the account, and every
activity that changes them, is made there (an erpc call from the node
where the session is or the stanza was routed). A node joining or leaving
moves only its share of the accounts, whose state starts over as after a
restart: at worst one push too many or one late. A restart starts the
counts over and loses an open window's trailing push. The rooms' salts are
cached per node.

These calls are made in the session of whoever writes. What the account's
node is only told (a chat read or written, a call over) is sent and not
waited for. A decision is waited for, a second at most: `mod_push` takes the
hook's answer in the same call, to send the push and to drop a registration
the App Server refuses, and only a decision made wholly outside the session,
with that handling of our own, would never wait. A node that did not answer
in that second (a host gone without a word counts as running for a minute)
is not asked again for 30 seconds; the push is decided on the spot
meanwhile, so none is lost and one may go twice. A node that is starting (or
stopping) decides nothing while its modules are not loaded: it says so when
asked, and sends back what it was told, to be done on the node it came from.
The log says that a node cannot be asked once a minute for each.

## Tests

`test/mod_apush_tests.erl`: the rules on their own, then every path on an
ejabberd started in the test node. The image build runs them and fails
below 99 % of the module's lines covered.

## Namespaces

The namespaces of ours named here are `https://ns.another.im/...`
(libtacky 1.3 on), and only these: their first names, `urn:tacky:...`
(libtacky 1.2.x), deprecated since 2026-11-21, are no longer read,
advertised or answered in, as the repository's docs/components.md says
("Namespaces"). One of the `https://ns.another.im/` names is dropped as well
(2026-12-12): libtacky's own `poll/0` (`<vote/>`, a close by correction;
polls are `urn:fluux:poll:0` since libtacky 1.2.0, votes XEP-0444
reactions).

The notification hints are one namespace, `https://ns.another.im/hints/0`
(`<silent/>`, `<no-push/>`, `<mention/>`, the disco feature `#sealed-signals`). Their
old names (`silent/0`, `push-hint/0`, `push/sealed-signals/0`) are not read
since 202612.2.
