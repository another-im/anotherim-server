# mod_message_bounds

A limit on the size and structure of a message. A message past it is refused with
`<policy-violation/>`, and the stream stays; Prosody's own `c2s_stanza_size_limit`
ends the stream. Nested or huge messages that would break a client are kept out of
archives, rooms and push.

## Install

Copy this directory into a directory of `plugin_paths` and enable it in the global
`modules_enabled`. It loads itself for every host and component:

```lua
modules_enabled = { --[[ ... ]] "message_bounds" }
```

**Needs:** a released Prosody 13.0, nothing else.

## Options

| option | default | meaning |
|---|---|---|
| `message_max_size` | `262144` | bytes of a message as XML; `0`: no limit, here and below |
| `message_max_elements` | `4096` | elements in it, and as many attributes |
| `message_max_depth` | `64` | levels |

Another server or a component has a little more: a room adds elements of its own.
What exactly is counted is at the head of the file.
