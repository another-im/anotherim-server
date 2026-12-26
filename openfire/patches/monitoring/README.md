# Patches of Ignite Realtime's Monitoring plugin

The message archive (XEP-0313). Applied in order to the release 2.8.1 (its main branch has nothing newer but a version
number, 2026-12-24), each with tests of its own that run in the plugin's build. They are temporary: each is a change for
the plugin itself and goes when a release has it.

What each does, why, and its state upstream: its header, and
[docs/upstream.md](../../../docs/upstream.md).

## The rule

A message is kept unless it carries `<no-store/>` or `<no-permanent-store/>`, when it

- has a body, or
- carries `<store/>` and is no error and no headline, or
- carries, without a body, one of: a call (XEP-0353, XEP-0482), reactions (0444), a retraction (0424, 0422), a delivery
  receipt (0184, the `received` alone), a chat marker (0333, not `markable`), encrypted content (0384, 0373, 0027), an
  invitation to a room (0249).

So chat states, PEP events, carbons and receipt requests alone are not kept. XEP-0313 (6.1.1) says a server SHOULD keep
chat and normal messages with a body and MAY keep others; XEP-0334 lets the sender ask. One-to-one messages and rooms
have the same rule. A room's subject changes are not kept, as before.

## Limits

- `04`: what was archived is remembered by a hash of each message, a day long and 5 MiB in all
  (`cache.MonitoringRecentlyArchivedMessages.maxLifetime`, `.size`), on the node that archived it, and not over a restart.
- `03` leaves the queries on Openfire's own room log (`conversation.database.use-openfire-tables`, off by default) alone.
- Tested by the plugin's unit tests; `08` also in a server (tests/follow.sh).
