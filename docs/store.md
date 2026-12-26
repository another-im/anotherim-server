# The store of the files (S3)

Some parts keep files. All of them use **one S3 store**, each its own corner of
it. You turn on the part, not the store. Without such a part there is none.

- **RustFS**, the default: [RustFS](https://rustfs.com) runs beside the server.
  **It is young, and here it runs on one disk and can repair nothing: your backup
  is the only protection.**
- **A store elsewhere**: any S3 with signature 4, by `S3_ENDPOINT`. RustFS does not
  run then. A cluster needs this one.

## Who can open what

Each part has a bucket and a key of its own, and the key opens that bucket and no
other. The key that makes them is in RustFS's container alone. Each part reaches
the store over a network of its own, so it does not reach the other parts there.
RustFS has no port on the host, no web console and no way out to the internet, and
asks nobody for updates.

So a newer RustFS is yours to look for: its security fixes come often. This tree
names one version, and a newer tree a newer one ([Updating](update-backup.md#updating)).

It takes about 100 MB of memory, and up to 1 GB when many people download large files
at once.

The keys are in `state/<domain>/s3/`. For new ones: delete the part's
`<bucket>.env` or, for the root key, the line `RUSTFS_SECRET_KEY` in `rustfs.env`,
then `make env` and `make up`. The old key stops working.

## A store elsewhere

Make a bucket for each part there, for nothing else, and a key that opens that bucket
alone: a part deletes what it does not know there. The key
goes into a file of two lines, its name and its secret:

```sh
make env DOMAIN=<domain> IP=<address> S3_ENDPOINT=https://s3.example.com S3_REGION=eu-central-1 \
    <BUCKET>_S3_BUCKET=<bucket there> <BUCKET>_S3_KEY_FILE=<file>
```

`<BUCKET>` is the part's name in the store in capital letters, such as `NEXTCLOUD`.
`make env` keeps all of it; delete the file afterwards. That store's backup is
yours to see to, and whoever runs it can read what lies there.

**Choose before the part is first used.** Nothing here moves files from one store to
the other. `make env` refuses the change on a deployment that has run; if you copied
the files yourself, say `CONVERTED=yes` once.

## Backup

RustFS's files are in the volume `rustfs`, and [the server's
backup](update-backup.md) takes it with everything else. A part that is off leaves
its bucket. When no part is on that stores, the volume stays, but the backup does
not take it: make one before.
