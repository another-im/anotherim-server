# mod_password_fence

A login that had begun before the account's password was changed ends with the
change. Prosody ends the sessions there are; one that is signing in at that moment
gets through.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "password_fence" }
```

**Needs:** a released Prosody 13.0. Knows the community modules mod_sasl2 and
mod_sasl2_fast where they are, and does not need them.

## Options

None.
