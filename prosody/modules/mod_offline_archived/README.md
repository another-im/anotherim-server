# mod_offline_archived

A message for somebody who is away is kept once, in the archive, as ejabberd does
with `use_mam_for_storage`. Prosody's mod_offline keeps a copy beside the archive's,
and sends it again to a client that has read the archive already.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "offline_archived" }
```

**Needs:** a released Prosody 13.0. It loads Prosody's own `mam` and
`offline`: **with it your server keeps an archive**, if it did not.

## Options

| option | default | meaning |
|---|---|---|
| `archive_store` | `"archive"` | mod_mam's own option |

At its first start it goes through the offline messages there are and drops those the
archive has.
