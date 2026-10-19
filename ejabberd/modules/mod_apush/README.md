# mod_apush

What another.im's devices are woken for, and what they are told. A plugin
for ejabberd's own `mod_push`: `mod_push` does XEP-0357 (enable, disable,
storing registrations, publishing to the App Server, dropping a
registration the App Server refuses), and `mod_apush` decides each push.
The App Server is `apushd`.

```yaml
modules:
  mod_push:
    notify_on: all          # a call has no body; mod_apush decides
    include_body: false
    include_sender: false
  mod_push_keepalive: {}
  mod_apush:
    grace_period: 120       # seconds; 0 turns it off
    push_window: 20         # seconds; 0 turns it off
```

## What a client registers

The enable's publish-options form:

| field | |
|---|---|
| `pushModule` | for apushd: which push service |
| `apushEncryptionPublicKey` | the device's X25519 key, base64 (32 bytes); without it a push carries nothing but its kind |
| `apushCalls` | `only` (iOS PushKit: calls and nothing else), `also` (FCM, Web Push), or absent (messages only) |
| `apushMuted` | list: `<bare-jid>` or `<bare-jid> <unix-until>` |
| `apushMentionsOnly` | list: `<room-bare-jid> <our-nick>` |

At enable the module adds `apushAccount` and `apushResource`, the
account and resource that sent it, overwriting anything the client put
there. A malformed key or `apushCalls` is refused with `bad-request`. The
lists are normalised (lower case, IDN domains as A-labels) and cut to 1000
values of at most 3071 bytes, 128 KiB per list. No `apush*` field reaches
apushd.

## What wakes a device

- an incoming message with a body or an OMEMO payload: a message;
- an incoming XEP-0353 `<propose/>`: a call, to registrations with
  `apushCalls`;
- the keepalive's wake-up before a session times out: a wake-up, to every
  registration but PushKit's.

Nothing else: receipts, markers, chat states, key transports, errors,
anything the account sent itself (a sent carbon, a note to self). When a
session goes pending, its queue is searched for a call first, then a
message; a queue with neither wakes nothing.

A message is held when its chat is muted, when it comes from a
mentions-only room and does not mention us (in a body the server can read,
or a XEP-0372 reference), or during the grace period: for `grace_period`
seconds after the user wrote or read on one device (a message, a
`<displayed/>` marker, a XEP-0490 read position), their other devices are
not woken for messages. A call is never held.

A burst is one push and at most one more: per registration and chat, the
first message push goes out at once and opens a window of `push_window`
seconds. The message pushes after it in the window are held; when the
window closes, if any was, the latest goes out with the count it has then,
and the window ends. Reading or writing the chat cancels that trailing
push and the window, and so does the grace period when it applies by the
time the window closes. Calls and wake-ups are never held and open no
window. The trailing push is sent as `mod_push` sends any (to the
registration as stored then; an error answer drops it).

## What a device is told

A JSON summary sealed to the device's key:

```json
{"v": 2, "kind": "message", "account": "ann@example.org",
 "chat": "bob@example.org", "name": "Bob", "count": 3,
 "id": "m1", "archive_id": "1712345"}
```

- `name`: the user's roster name for the contact, else the sender's
  XEP-0172 nick; for a room, its name in the user's bookmarks (XEP-0402),
  and `nick` the occupant's. Absent when there is none.
- `chat`: a room's private message is its own chat, `room@service/nick`.
- `count`: messages from that chat the user was told of since they last
  wrote or read there. Kept in memory on each node.
- a call: `"kind": "call"`, the caller's `chat` and `name`, its `id` and
  `media` (`audio`, `video`).
- a wake-up: `"kind": "wake"`.

Sealed as `1 || ephemeral X25519 key (32) || nonce (12) || AES-256-GCM
tag (16) || ciphertext`; the key is HKDF-SHA256 of the shared secret with
a zero salt and `apush-v2` as info, and `apush-v2` is the associated data
too: libtacky's `tackycrypto::box_open apush-v2` opens it. In the clear apushd gets only `apushKind`: `voip` for a call, `wake`
for a wake-up, and on a message `apushCollapse`, the chat's tag, which
apushd gives APNs as `apns-collapse-id` so that the chat's notification
replaces the one before: base64url without padding of the first 16 bytes
of HMAC-SHA256(the node's secret, account || 0 || chat), the chat as in
the summary, the secret 32 random bytes made when the node starts the
module. It names no chat; a restart only means one notification is not
replaced.

## Not kept across a cluster

The grace period, the counts and the push windows are per node, in
memory: a push from another node does not see the user's activity there,
and a restart starts the counts over and loses an open window's trailing
push.

## Tests

`test/mod_apush_tests.erl`: the rules on their own, then every path on an
ejabberd started in the test node. The image build runs them and fails
below 99 % of the module's lines covered.
