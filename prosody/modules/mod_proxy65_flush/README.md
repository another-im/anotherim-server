# mod_proxy65_flush

Prosody 13.0's file-transfer proxy (mod_proxy65) can hold back the last bytes of a
file until the sender hangs up. This sends them on at once.

## Install

Copy this directory into a directory of `plugin_paths` and enable it in the global
`modules_enabled`:

```lua
modules_enabled = { --[[ ... ]] "proxy65_flush" }
```

**Needs:** a released Prosody 13.0 on its default network backend, epoll. On another the
log says that it does nothing.

## Options

None.

It replaces a function of Prosody's network code (`server.link`) until the fault is
mended there.
