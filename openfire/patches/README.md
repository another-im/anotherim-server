# Patches of Openfire's core

Applied in order to the pinned commit (`OF_REF` in `../Dockerfile`), each with a test of its own that runs in the image's
build. They are temporary: each is a change for Openfire itself and goes when the pinned commit has it.
`make image SERVER=openfire PATCHES=0` builds the image without them, and `tests/openfire.sh` on that image marks what
each one changes.

| patch | what it makes the server do | why it is here | upstream (2026-12-24) | goes with |
|---|---|---|---|---|
| `01-pubsub-purge` | removes a node's items over its limit from that node alone, on PostgreSQL | bookmarks and other personal nodes of different accounts share item ids | no ticket found; main has the old statement | the first release that has it |
| `02-sender-check` | takes an external component's stanzas from the component's own addresses alone | the push daemon, MUX and the Telegram gateway each answer for their own name | no ticket found | the same |
| `03-certificate-reload` | keeps the connections there are when a certificate is renewed | a certificate is renewed while the server runs; without it `../entrypoint.sh` starts Openfire again for a new one | no ticket found | the same |
| `06-instant-room` | saves a room made with the default configuration (XEP-0045's instant room) when rooms are persistent by default | our clients make rooms so; without it such a room, with its owner, is gone after a restart | no ticket found | the same |

`90-sm-unacked-accessor.patch.proposed` is not applied (`../plugin/README.md`, push).
