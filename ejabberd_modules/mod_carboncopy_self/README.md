# mod_carboncopy_self

Two messages ejabberd's `mod_carboncopy` (XEP-0280) should not copy to the
account's other sessions. A plugin for the release's own `mod_carboncopy`,
which keeps doing the protocol; this module only marks the two messages
`<private xmlns='urn:xmpp:carbons:2'/>` before `mod_carboncopy` sees them,
and `mod_carboncopy` makes no carbon of a private message.

```yaml
modules:
  mod_carboncopy: {}
  mod_carboncopy_self: {}
```

## Which messages

- **A note to self**: a message the account sends to its own bare JID
  gets no `<sent/>` carbon. The router delivers it to the account's
  sessions anyway, so each of them held the same stanza twice; Dino showed
  both, and under OMEMO the second was one its ratchet had moved past, so
  it showed the sender's fallback body ("I sent you an OMEMO encrypted
  message…"). Seen on another.im on 2026-09-28.
- **An announcement**: a message from the account's own server domain (no
  local part) gets no `<received/>` carbon. `announce/online` sends one to
  every session, so the carbons gave N sessions N copies each, and a
  hibernated session with push on pushed every one (2026-10-05). A
  component's domain, a gateway's, is another server and keeps its
  carbons; so do contacts.

## How

At `user_send_packet` and `user_receive_packet` 80 the module adds the
marker (and notes in the message's meta that it is ours); `mod_carboncopy`
runs at 89 and skips the message; at 95 the module takes the marker off
again, and at `store_mam_message` 50 too, since `mod_mam` archives at 88.
So no client and no archive sees it, and a session below the top priority,
which the router skips for a note to self, still gets its `<received/>`
carbon from the sessions that got the note. A `<private/>` the client sent
itself is left alone.

## Not done

The fork of `mod_carboncopy` this module replaced had a third rule: a
message to one of the account's own full JIDs got its `<sent/>` carbons
except to that resource. The marker can only switch all of a message's
carbons off, so that resource now holds the message twice, the message and
its carbon. Our apps drop the second copy by its id.

## Tests

`test/mod_carboncopy_self_tests.erl`: the rules on their own, then the
hook folds on an ejabberd started in the test node (the release's
`mod_carboncopy` and `mod_mam`), with each session a process that reports
what it receives. The image build runs them and fails below 99 % of the
module's lines covered. `tests/carbons.sh` (`make test-carbons`) checks the
same with real clients on the built image.
