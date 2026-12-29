# mod_muc_captcha

A room's owner can ask a proof of work of who joins (`captcha_protected` in the
room's form, as ejabberd names it). Members are not asked.

## Install

Copy this directory into a directory of `plugin_paths`, [mod_captcha_pow](../mod_captcha_pow)
beside it, and enable the two where they belong:

```lua
VirtualHost "example.org"
    modules_enabled = { "captcha_pow" }

Component "rooms.example.org" "muc"
    modules_enabled = { "muc_captcha" }
```

**Needs:** a released Prosody 13.0 and our mod_captcha_pow on `muc_captcha_host`.
Without it the log says so, and nobody new can join a room whose owner turned
the option on.

## Options

| option | default | meaning |
|---|---|---|
| `muc_captcha_host` | the component's name without its first label | the host with mod_captcha_pow |
| `muc_captcha_grace_period` | `3600` | seconds in which who solved one is not asked again |
