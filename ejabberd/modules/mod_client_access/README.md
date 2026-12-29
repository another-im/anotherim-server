# mod_client_access

XEP-0494, Client Access Management, for the account's own person: which devices
have access, and ending that of one: its session, its login token (FAST) and its push.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_client_access
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
modules:
  mod_auth_fast: {}
  mod_push: {}
  mod_client_access: {}
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`). `mod_auth_fast` and `mod_push`
are optional: with them tokens and push registrations are listed and revoked too.

## Options

| option | default | meaning |
|---|---|---|
| `keep_for` | `30days` | how long a device that is not connected is remembered; `0`: not at all |
| `store_ip` | `false` | whether a remembered device keeps its last address |
| `db_type` | `default_db` | `mnesia` or `sql` |

What a client asks and gets, what a revoke ends and how it is stored:
[DESIGN.md](DESIGN.md).
