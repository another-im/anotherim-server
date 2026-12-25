# Patches of Ignite Realtime's Monitoring plugin

The message archive (XEP-0313). Applied in order to the release 2.8.1 (its main branch has nothing newer but a version
number, 2026-12-24), each with tests of its own that run in the plugin's build. They are temporary: each is a change for
the plugin itself and goes when a release has it. Without them the archive works, with what the second column says
missing.

| patch | what it makes the plugin do | why it is here | upstream (2026-12-24) | goes with |
|---|---|---|---|---|
| `01-hints` | keeps no message its sender marked `<no-store/>` or `<no-permanent-store/>` (XEP-0334) | such a message is not to outlive its delivery | issue 359, open | the first release that has it |
| `02-bodiless` | keeps messages that have no body but belong to a conversation (the rule below) | a device that was away learns of calls, reactions, retractions, read positions | issues 166 and 37, open; pull request 179 (2021), open, stores every kind by a setting each | the same |
| `03-page-order` | orders a page by the id it is asked by | two messages of the same millisecond could be skipped at a page's edge | issue 93 is near it, open | the same |
| `04-routed-again` | archives a message once when Openfire delivers it a second time after a session ended unacknowledged, and keeps its stanza id | the same message shows twice | issue 391, open | the same |
| `05-complete` | answers a query for a room without an archive as complete | Gajim waited for the rest for ever ("Fetching messages...") | no ticket found | the same |
| `06-store-hint` | keeps a message to an account here that asks for it by `<store/>`, whoever sent it | what a component under this server's domain sends is dropped before any rule unless it calls itself a gateway; MUX tells of a mention so, and it was missing in the archive. Telegram's, Delta Chat's and Matrix's gateways call themselves gateways and were kept | no ticket found | the same |
| `07-component-chat` | keeps a chat between an account and a component's user, whether or not the component calls itself a gateway | such a message was not in the archive, and so had no stanza id a client could name; a gateway's neither, in the first seconds after it connected, before Openfire had asked who it is | no ticket found | the same |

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
- Tested by the plugin's unit tests alone; not yet in a server.
