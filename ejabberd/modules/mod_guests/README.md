# mod_guests

Guests for group chats: who logs in with SASL ANONYMOUS may write to the rooms you
name and to nobody else. It limits how many come from one address, asks them a
proof of work, and at the start removes what guests left behind in a crash.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_guests
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
auth_method: [mnesia, anonymous]     # or sql in place of mnesia
anonymous_protocol: sasl_anon
modules:
  mod_guests:
    services: [conference.example.org]
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`). `mod_last` is
recommended: by its table the guests that a crash left behind are found on SQL.

## Options

| option | default | meaning |
|---|---|---|
| `services` | `[]` | the domains a guest may write to beside its own address and the server |
| `max_logins_per_ip` | `20` | logins from one address (an IPv6 /64) in any `login_window`; `0`: no limit |
| `login_window` | `60` | seconds |
| `max_sessions` | `1000` | guests on a node at once; `0`: no limit |
| `anonymous_pow` | `auto` | hex digits of the proof of work, `0`: none; `auto`: ejabberd's `captcha_pow` where there is one |
| `sweep` | `true` | remove at the start what guests left behind |

With `anonymous_pow` a client has to know the proof of work
(`https://ns.another.im/pow/0`, at the head of the source): set `0` for any
other client. No account can be registered with a guest's name (16 digits or more).
