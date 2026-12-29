# mod_tombstones_stored

A deleted account's name is not given again, by `prosodyctl` neither, until you free
it. Prosody 13.0's own mod_tombstones forgets it until the next restart in some cases,
and `prosodyctl` does not ask it.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "tombstones_stored" }
```

**Needs:** a released Prosody 13.0; it loads Prosody's `tombstones`.

## Options

| option | default | meaning |
|---|---|---|
| `user_tombstone_expiry` | never | Prosody's own option: when a name is free by itself |
| `tombstones_parts` | none | words for `tombstones free`: what else on your server keeps things under the address |

## Commands

```
prosodyctl shell tombstones list example.org
prosodyctl shell tombstones free ann@example.org
```
