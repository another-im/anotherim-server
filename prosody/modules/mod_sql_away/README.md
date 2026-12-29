# mod_sql_away

What goes wrong in Prosody 13.0 while its PostgreSQL is away, a restart of it say:

- a login is answered with `temporary-auth-failure`, not "wrong password";
- Prosody no longer crashes when PostgreSQL is back;
- it does not try to connect again at every query;
- a message that the archive could not take is returned to its sender.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "sql_away" }
```

**Needs:** a released Prosody 13.0 and `storage = "sql"` on PostgreSQL; with another
storage there is nothing for it to do. On a rooms' component it does the last point for
the rooms.

## Options

| option | default | meaning |
|---|---|---|
| `archive_store` | `"archive"` | mod_mam's own option |
| `muc_log_store` | `"muc_log"` | mod_muc_mam's own option |

It replaces functions inside Prosody (`util.sasl`, `util.sql`), because there is no
hook for them. It goes when Prosody and LuaDBI are mended.
