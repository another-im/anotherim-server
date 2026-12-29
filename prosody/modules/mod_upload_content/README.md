# mod_upload_content

For `mod_http_file_share` beside a program that moves the files' content to a store
such as S3 and leaves a hollow file behind (anotherim-server's `UPLOAD_STORE=s3`).
A hollow file is answered with 503 and not given out as if it were the content;
one with the mark of a hollow file is not taken in.

It also reads the body of an upload in larger pieces: 100 MiB in about 5 seconds where
it took 35. That helps without a store too.

## Install

Copy this directory into a directory of `plugin_paths` and enable it on the upload service:

```lua
Component "upload.example.org" "http_file_share"
    modules_enabled = { "upload_content" }
```

**Needs:** a released Prosody 13.0, nothing else.

## Options

| option | default | meaning |
|---|---|---|
| `upload_downloads` | `true` | `false`: Prosody gives out no file, the store's program does |
