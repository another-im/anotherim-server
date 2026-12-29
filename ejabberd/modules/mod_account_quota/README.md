# mod_account_quota

Two limits for each account. **Messages**, with PEP, the vCard, private storage and
the archive: an account past it loses its oldest archived messages once an hour, and
is told at 80 and 95 %. **Files** sent with `mod_http_upload`: one past it is refused,
and none is deleted. Single accounts can have limits of their own.

## Install

On ejabberd as ProcessOne releases it. Copy this folder into
`~/.ejabberd-modules/sources/` of the user ejabberd runs as (in ProcessOne's
container `/opt/ejabberd/.ejabberd-modules/sources/`), and:

```
ejabberdctl module_install mod_account_quota
```

Then name it in `ejabberd.yml` and `ejabberdctl reload_config`:

```yaml
modules:
  mod_account_quota:
    limit: 134217728            # 128 MiB
    uploads_limit: 1073741824   # 1 GiB
```

**Needs:** ejabberd 26.12, which it is tested on (`make test-ejabberd-alone`). The archive is counted and trimmed on
SQL alone (`mod_mam` with `db_type: sql`).

## Options

| option | default | meaning |
|---|---|---|
| `limit` | `134217728` | bytes of messages, or `infinity` |
| `uploads_limit` | `infinity` | bytes of files; `0`: no files |
| `access` | `all` | whose accounts are limited |
| `cleanup_interval` | `1h` | how often archives are trimmed; `infinity`: by the command alone |
| `cleanup_batch` | `500` | accounts one query measures |
| `delete_batch` | `1000` | messages one query deletes |
| `board` | none | a directory through which another program (Nextcloud) counts with the files |
| `provider_access` | `none` | components that may set an account's limits by an ad-hoc command |

## Commands

```
ejabberdctl account_quota_get ann example.org
ejabberdctl account_quota_set ann example.org files 5G no
ejabberdctl account_quota_set ann example.org messages 64M yes    # yes: it deletes
ejabberdctl account_quota_reset ann example.org all no
ejabberdctl account_quota_list example.org
ejabberdctl account_quota_files ann example.org
ejabberdctl account_quota_files_delete ann example.org 365 yes
ejabberdctl account_quota_usage ann example.org
ejabberdctl account_quota_cleanup
```

## On ejabberd as it is released

An announced file that never comes counts for five hours, in our image for ten
minutes; and people cannot delete files they sent.

What counts, what it costs, clusters, upgrade and removal: [DESIGN.md](DESIGN.md).
