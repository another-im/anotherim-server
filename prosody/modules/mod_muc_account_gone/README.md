# mod_muc_account_gone

A deleted account's rights in the rooms (owner, admin, member, a ban, a reserved
nickname) go with it. Prosody keeps them, and whoever gets the name later has them.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on
the rooms' component:

```lua
Component "rooms.example.org" "muc"
    modules_enabled = { "muc_account_gone" }
```

**Needs:** a released Prosody 13.0, nothing else.

## Options

None.

A room that loses its last owner stays, without one. Accounts deleted before the
module was there are done when their name is freed by
[mod_tombstones_stored](../mod_tombstones_stored), if you have it.
