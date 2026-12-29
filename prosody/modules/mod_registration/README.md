# mod_registration

Who may make an account in an app (XEP-0077): everybody, or by an invitation, a
proof of work, or from your own network, any of them together; and one account an
address in some minutes. Prosody's own mod_register_ibr still makes the account.

## Install

Copy this directory into a directory of `plugin_paths` and enable it for your domain:

```lua
modules_enabled = { --[[ ... ]] "register"; "registration" }
allow_registration = true
registration_invite_only = true      -- what this module lets in counts as invited
registration_via = { "invite" }
```

**Needs:** a released Prosody 13.0; it loads Prosody's `invites` and
`invites_register`. `"captcha"` needs [mod_captcha_pow](../mod_captcha_pow) beside it.

## Options

| option | default | meaning |
|---|---|---|
| `registration_open` | `false` | `true`: everybody, no proof, no limit |
| `registration_via` | `{ "invite" }` | any of `"invite"`, `"captcha"`, `"lan"`; `{ }`: nobody |
| `registration_interval` | `600` | seconds between two accounts from one address |
| `registration_invites_max` | `10` | accounts one person's invitations may bring |
| `registration_lan` | none | for `"lan"`: the networks, `{ "192.168.1.0/24" }` |
| `registration_own_networks` | none | for `"lan"`, required: networks that are the server's own (a container's, a proxy's) and never count |
| `registration_not_lan` | none | more that never count |
| `allow_user_invites` | `false` | Prosody's own option: the accounts may invite |
| `c2s_require_encryption` | `true` | Prosody's own option |
