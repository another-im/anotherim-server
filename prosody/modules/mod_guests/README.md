# mod_guests

Anonymous logins on the domain itself, beside its accounts, for people who come to
a room by a link. A guest has a random name, may write to the rooms of
`guests_services` and to nobody else, and leaves nothing behind. Each login costs
a proof of work (`https://ns.another.im/pow/0`), so a client has to know it.

A stock Prosody has anonymous logins only on a domain of their own
(`authentication = "anonymous"`).

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "guests" }
guests_services = { "rooms.example.org" }
```

**Needs:** a released Prosody 13.0, nothing else.

## Options

| option | default | meaning |
|---|---|---|
| `guests_services` | none | the services whose rooms guests may write to; without one the log says so and guests can do nothing |
| `guests_pow` | `6` | hex digits of the proof of work; `0`: none |
| `guests_max` | `1000` | guests at once |
| `guests_max_per_ip` | `20` | logins of an address (IPv6: a /64) in any window |
| `guests_window` | `60` | that window, in seconds |
| `guests_bytes_per_second` | `3000` | what a guest may send |
