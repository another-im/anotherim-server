# mod_account_quota

A limit on the messages an account keeps: PEP, private storage, offline messages
and the archive. Every hour an account past its limit loses its oldest archived
messages; a PEP publish past it is refused. The person is told at 80 and 95 %.

The files an account sends have a limit of their own, by `mod_upload_quota`.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on your domain:

```lua
modules_enabled = { --[[ ... ]] "account_quota" }
```

**Needs:** a released Prosody 13.0 on Lua 5.3 or newer, and `storage = "sql"` on
PostgreSQL, or on SQLite 3.43 or newer (Debian 12 has 3.40). With any other
storage the log says that it does nothing.

## Options

| option | default | meaning |
|---|---|---|
| `account_quota` | `134217728` | bytes of messages and the rest for an account, or `"unlimited"` |

## Commands

```
prosodyctl shell quota get ann@example.org
prosodyctl shell quota set ann@example.org messages 64M yes
prosodyctl shell quota reset ann@example.org messages
prosodyctl shell quota list example.org
prosodyctl shell quota usage ann@example.org
prosodyctl shell quota trim example.org
```

The last word `yes` confirms a limit below what is there: it deletes. With
`mod_upload_quota` on the domain `get` and `list` show the files too, and `set`
and `reset` take the word `files`; `reset … all` is for both.

## From a version that had the files too

An upload service that still names `account_quota` in its `modules_enabled` goes on
as before: the module enables `upload_quota` and `upload_content` there, and
`upload_delete` where `upload_delete = true` is set. Put their names there in its place;
this is understood until February 2027. The limits given to single accounts stay
where they are, for either version.
