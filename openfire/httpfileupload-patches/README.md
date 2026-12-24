# Patches of Ignite Realtime's HTTP File Upload plugin

Uploads (XEP-0363). Applied in order to the release 1.5.1 (its main branch has nothing newer but a version number,
2026-12-24), each with tests of its own that run in the plugin's build. Each adds a property and leaves the default as it
was. They are temporary: each is a change for the plugin itself and goes when a release has it.

| patch | property | what it does | why it is here | upstream (2026-12-24) | goes with |
|---|---|---|---|---|---|
| `01-local-users-only` | `plugin.httpfileupload.localUsersOnly=true` | slots for this server's accounts and its components (the gateways) alone; others get `forbidden` | as the other two servers | none found | the first release that has it |
| `02-purge-property` | `plugin.httpfileupload.purgeEnabled=false` | keeps every file in the configured directory | the plugin removes the oldest files once all of them take more than the disk has left | none found; the library's issue 14 asks for it | the same |

The largest file is a property of the release, `plugin.httpfileupload.maxFileSize` (bytes). Tested by the unit tests
alone; not yet in a server.
