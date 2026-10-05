# mod_carboncopy_self

ejabberd's `mod_carboncopy` (26.07 and 26.09, whose copies are identical; GPLv2, header kept) with one rule added:
a chat message a resource sends **to the account's own bare JID** gets no
`<sent/>` carbon. Loaded in place of `mod_carboncopy` (`ejabberd/ejabberd.yml.in`); the hooks, the `urn:xmpp:carbons:2` IQ handler and the
disco features are upstream's.

## Why

Upstream carbons every sent chat message to every other carbons-enabled
resource, including one addressed to the sender's own bare JID -- which the
router then delivers to those same resources directly. Each of them holds
the identical stanza twice. A client that deduplicates by id hides it; Dino
does not, and under OMEMO its second copy is one the ratchet has already
moved past, so it shows the sender's fallback body ("I sent you an OMEMO
encrypted message but your client doesn't support OMEMO"). Seen on
another.im on 2026-09-28 with a Qt client and a Dino on the same account
(superproject ROBOTS.md §10.150).

## And announcements (2026-10-05)

`announce/online` sends an announcement from the server's own domain to the
full JID of every session the account has, hibernated ones included. As a
chat or normal message each copy was then carbon-copied (`<received/>`) to
every other session, so N sessions held N copies, and a hibernated session
with push on pushed every one: three notices on a phone for one
announcement. A message from the account's own server domain (no local
part; `from_own_server/2`) now gets no `<received/>` carbon. A component's
domain, a gateway's, is another server and keeps its carbons; so do
contacts.

## What changes

- `user_send_packet`: `self_target(From, To)` says `bare`, `{full, R}` or
  `none`. `bare` sends no `<sent/>` copies at all: every resource that would
  have had one receives the message itself, and a resource below the top
  priority, which the router skips, gets its `<received/>` carbon from the
  resources that did receive it, exactly as before. `{full, R}` sends the
  `<sent/>` copies as before except to `R`, which receives the message.
- `send_copies/5` takes that exclusion list; the received direction passes
  none.

- `user_receive_packet`: `from_own_server(JID, From)` makes no `<received/>`
  copies of a message from the account's own server domain.

Nothing else moves. `test/mod_carboncopy_self_tests.erl` covers both rules;
the copies themselves are the rig's to prove (Tacky's
`message-int-self-message-arrives-once`).
