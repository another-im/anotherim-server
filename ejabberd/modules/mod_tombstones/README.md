# mod_tombstones

A deleted account's name is not given to anybody else, who would inherit what still
belongs to it elsewhere: a gateway's link, rights in rooms, entries in contact
lists. Whoever tries it gets `<conflict/>` with a sentence.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_tombstones
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
modules:
  mod_tombstones: {}
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`). With `db_type: sql`
SQLite or PostgreSQL; on another database it does not start.

## Options

| option | default | meaning |
|---|---|---|
| `expire` | `infinity` | how long a name stays taken |
| `access` | `all` | whose removal keeps the name; on a server with anonymous logins a rule for the accounts alone |
| `parts` | `[]` | programs beside the server that keep things by an address: with any, `remove_tombstone` is refused |
| `db_type` | `default_db` | `mnesia` or `sql` |

## Commands

```
ejabberdctl list_tombstones example.org
ejabberdctl remove_tombstone ann example.org               # the name may be registered again
ejabberdctl remove_tombstone_parts_done ann example.org    # ... with `parts`, once they are done
```

## On ejabberd as it is released

The name is written down while the account is being removed. anotherim-server's own
ejabberd asks this module before the removal and after it too: there the module also
checks at the end that nothing of the account is left in the database. The log says
at the start which of the two it is.
