# mod_token_session

A session that signed in with a device's token (FAST, XEP-0484) may not change the
account's password: a stolen token is not enough to take the account.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "token_session" }
```

**Needs:** the community modules mod_sasl2, mod_sasl2_bind2 and mod_sasl2_fast
([prosody-modules](https://modules.prosody.im/)). Without them there are no tokens, and
the log says that it does nothing.

## Options

None.
