# mod_upload_delete

People delete files they uploaded to `mod_http_file_share`, from any of their
clients, as proposed for XEP-0363 in [xsf/xeps#1584](https://github.com/xsf/xeps/pull/1584).
The proposal is open, so its text and its namespace may still change.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on the upload service:

```lua
Component "upload.example.org" "http_file_share"
    modules_enabled = { "upload_delete" }
```

**Needs:** a released Prosody 13.0 on Lua 5.3 or newer, nothing else. With
`http_file_share_base_url` set it does nothing, and the log says so.

## Options

| option | default | meaning |
|---|---|---|
| `parent_host` | the service's name without its first label | the domain whose accounts upload there |

## What to know

- Only who uploaded a file can delete it. Who has downloaded it keeps it.
- The upload's token does not put the file there again: a directory stands in its
  place for the eleven minutes the token could still be used.
- Files of a deleted account stay. Whoever gets the name later cannot delete them.
