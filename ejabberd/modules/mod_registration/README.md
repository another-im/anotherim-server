# mod_registration

Who may register in an app (XEP-0077): by invitation alone, behind the CAPTCHA, from
your own network, or everybody. ejabberd's own options cannot say "by invitation
only", since `mod_register`'s `access` holds for the invited too.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_registration
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
modules:
  mod_register: {}
  mod_invites: {}
  mod_registration:
    ways: [invite]
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`). `mod_register` always; `mod_invites` for
`invite`; `captcha_cmd` or `captcha_pow` and `captcha_protected: true` of `mod_register` for `captcha`.

## Options

| option | default | meaning |
|---|---|---|
| `ways` | `[invite]` | `open`, `invite`, `captcha`, `lan`: any of them lets a person in; an empty list nobody |
| `lan` | `[]` | the networks of `lan`, such as `192.168.0.0/16` |
| `not_lan` | `[]` | addresses that are not of `lan` all the same: a proxy, the container's gateway |

A refused person is told why. `lan` never holds for the loopback, a link-local
address, WebSocket or BOSH.

`captcha_image.erl` beside it makes ejabberd's CAPTCHA picture by a program of our
image; `mod_registration` does not use it.
