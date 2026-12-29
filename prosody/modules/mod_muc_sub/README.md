# mod_muc_sub

ejabberd's MUC/Sub (`urn:xmpp:mucsub:0`) for Prosody's rooms: an account follows a
room and gets its messages while none of its devices is in it.
[The protocol](https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/).
Of ejabberd's nodes there is the one for messages alone.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on
the rooms' component:

```lua
Component "rooms.example.org" "muc"
    modules_enabled = { "muc_sub" }
```

**Needs:** a released Prosody 13.0, nothing else. With `muc_mam` on the
component what the room archives is archived by its followers' server too; without
it they get the lines and nothing more.

## Options

| option | default | meaning |
|---|---|---|
| `muc_sub_max_followers` | `1000` | of a room |
| `muc_sub_max_foreign` | `100` | of a room, from other servers |
| `muc_sub_max_rooms` | `1000` | that an account follows |
| `enforce_registered_nickname` | `false` | mod_muc's own option, kept to here too |
