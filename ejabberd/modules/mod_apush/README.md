# mod_apush

Push for another.im's apps on top of ejabberd's `mod_push`: it decides which message
wakes a phone (muted chats, mentions only, a chat read on another device) and seals
who wrote and what, so that only that phone can read it. Other apps'
registrations stay `mod_push`'s alone.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_apush
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
modules:
  mod_push: {}
  mod_push_keepalive: {}
  mod_apush: {}
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`). `mod_push` always. A push service, such as
[apushd](https://dev.another.im/another-im/apushd) as a component: at `push.<domain>` it
takes another.im's registrations only, so another kind of push service needs another name.

## Options

| option | default | meaning |
|---|---|---|
| `enabled` | `true` | `false`: push is `mod_push`'s alone, and no registration is lost |
| `grace_period` | `120` | seconds in which a chat one reads on one device does not wake the others; `0`: off |
| `deferred_max` | `120` | seconds after which a deferred push is dropped |
| `push_window` | `20` | seconds in which one chat's pushes are joined; `0`: off |
| `sealed_window` | `60` | the same for encrypted messages in rooms where only mentions ring; `0`: off |
| `unacked_message` | `5` | seconds without an answer from a session after which its message is pushed; `0`: off |
| `unacked_call` | `2` | the same for a call |
| `stale_after` | `30` | days after which a registration nobody renewed goes, any app's; `0`: never |
| `read_push` | `true` | a chat read on one device leaves the others' notifications |
| `db_type` | `default_db` | `mnesia` or `sql` |

What a client registers, every rule and what a push says: [DESIGN.md](DESIGN.md).
