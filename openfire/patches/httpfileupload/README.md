# Patches of Ignite Realtime's HTTP File Upload plugin

Uploads (XEP-0363). Applied in order to the release 1.5.1 (its main branch has nothing newer but a version number,
2026-12-24), each with tests of its own that run in the plugin's build. Each adds a property and leaves the default as it
was. They are temporary: each is a change for the plugin itself and goes when a release has it.

What each does, why, and its state upstream: its header, and
[docs/upstream.md](../../../docs/upstream.md).

The largest file is a property of the release, `plugin.httpfileupload.maxFileSize` (bytes). Tested by the unit tests
alone; not yet in a server.
