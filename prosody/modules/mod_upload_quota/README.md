# mod_upload_quota

A limit on the files each account keeps on `mod_http_file_share`. An upload slot
that would take the account past it is refused; no file is deleted by itself.
What counts is what is on the disk, files from before the module too, and a
deleted file makes room at once.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on the upload service:

```lua
upload_quota = 1024^3   -- 1 GiB

Component "upload.example.org" "http_file_share"
    modules_enabled = { "upload_quota" }
```

On the domain whose accounts upload there it loads itself: the limits are kept there.

**Needs:** a released Prosody 13.0 on Lua 5.3 or newer, with any storage. With
`http_file_share_base_url` set it does nothing, and the log says so.

## Options

| option | default | meaning |
|---|---|---|
| `upload_quota` | `"unlimited"` | bytes of files for an account; the domain's comes before the service's |
| `upload_quota_pause` | `10` | seconds between two looks at the same account's files |
| `http_file_share_size_limit` | `10485760` | mod_http_file_share's own: the largest file; what is over it is that module's to refuse |
| `parent_host` | the service's name without its first label | the domain whose accounts upload there |
| `quota_board` | `"/board"` | a directory through which another program (Nextcloud) counts with the files; not there: nothing |
| `quota_board_most` | none | the most another program is believed to have, in bytes |

mod_http_file_share has a quota of a day of its own, ten times the largest file
unless you set `http_file_share_daily_quota`.

## Commands

```
prosodyctl shell quota files_limit ann@example.org              # her limit, and what she uses
prosodyctl shell quota files_limit ann@example.org 5G           # or unlimited, or default
prosodyctl shell quota files ann@example.org [DAYS [yes]]       # by age; those older; deleted
prosodyctl shell quota nobodys_files example.org [DAYS [yes]]
```

A deleted account's files stay, and are nobody's once its name may be given again.
