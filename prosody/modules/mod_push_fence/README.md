# mod_push_fence

Closes a component to other servers: what comes from one is refused, stanza by
stanza. For a push service (or any gateway) that is for your own accounts alone.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on that
component:

```lua
Component "push.example.org"
    component_secret = "..."
    modules_enabled = { "push_fence" }
```

**Needs:** a released Prosody 13.0, nothing else.

## Options

None.
