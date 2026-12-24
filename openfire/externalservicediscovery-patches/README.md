# Patches of Ignite Realtime's External Service Discovery plugin

The TURN server's address and credentials (XEP-0215). Applied in order to the release 1.0.4 (its main branch has newer
build tools alone, 2026-12-24), each with tests of its own that run in the plugin's build. They are temporary: each is a
change for the plugin itself and goes when a release has it.

| patch | what it makes the plugin do | why it is here | upstream (2026-12-24) | goes with |
|---|---|---|---|---|
| `01-local-users-only` | with `plugin.externalservicediscovery.localUsersOnly=true`, answers this server's accounts alone; others, guests too, get `forbidden` | as the other two servers | none found | the first release that has it |
| `02-log-credentials` | keeps credentials out of the log | they are valid for a day | none found | the same |

Tested by the unit tests alone; not yet in a server.
