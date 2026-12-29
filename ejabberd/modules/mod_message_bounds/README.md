# mod_message_bounds

A limit on the size, the number of elements and the depth of a message. One past
it is refused with `<policy-violation/>` and its sender's stream stays; ejabberd's
own `max_stanza_size` ends the stream. Messages that would break a client are kept
out of archives, rooms and push.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_message_bounds
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
modules:
  mod_message_bounds: {}
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`), nothing else.

## Options

| option | default | meaning |
|---|---|---|
| `max_size` | `262144` | bytes of a message as XML; `0`: no limit, here and below |
| `max_elements` | `4096` | elements in it, and as many attributes |
| `max_depth` | `64` | levels |

Another server or a component has a little more: a room adds elements of its own.
What exactly is counted is at the head of the source.
