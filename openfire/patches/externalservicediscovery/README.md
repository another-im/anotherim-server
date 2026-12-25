# Patches of Ignite Realtime's External Service Discovery plugin

The TURN server's address and credentials (XEP-0215). Applied in order to the release 1.0.4 (its main branch has newer
build tools alone, 2026-12-24), each with tests of its own that run in the plugin's build. They are temporary: each is a
change for the plugin itself and goes when a release has it.

What each does, why, and its state upstream: its header, and
[docs/upstream.md](../../../docs/upstream.md).

Tested by the unit tests alone; not yet in a server.
