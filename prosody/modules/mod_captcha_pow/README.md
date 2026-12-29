# mod_captcha_pow

Proof of work instead of a CAPTCHA (XEP-0158, field `SHA-256`), and a web page
where a browser does the work for a client that cannot. By itself it asks nobody
anything: [mod_registration](../mod_registration) and
[mod_muc_captcha](../mod_muc_captcha) use it.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "captcha_pow" }
```

**Needs:** a released Prosody 13.0 with its `http` module reachable from
outside, for the page. Pictures need the program `captcha-image` (`captcha/` of
this repository).

## Options

| option | default | meaning |
|---|---|---|
| `captcha_pow` | `6` | hex digits of the proof: each one more makes it 16 times harder |
| `captcha_pow_max` | `5000` | open challenges of a kind; past it the oldest goes |
| `captcha_pow_max_per_key` | `100` | the same for one address or account |
| `captcha_image` | `false` | `true`: a picture of characters in place of the proof |
| `captcha_image_program` | `"/usr/local/bin/captcha-image"` | draws it |
| `captcha_image_rate` | `60` | pictures a minute for one address or account |
