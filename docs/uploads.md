# Uploads and sticker packs

Files and pictures go through `upload.<domain>` (XEP-0363). The server
listens for them on the host's loopback only, so you put a TLS proxy in front.
**Without the proxy nobody can send a file.** `make check` says whether the
address answers.

## The proxy

1. Point `upload.<domain>` at the host. `make dns` prints the record.
2. Get a certificate for `upload.<domain>`. It is the proxy's; the server does
   not ask Let's Encrypt for this name. With `TLS_CERTS=acme` the server holds port
   80, so get this one by a DNS challenge, or take a proxy that needs port 443
   alone, such as Caddy.
3. Pass the uploads' path to `http://127.0.0.1:5445`, with the `Host` header
   unchanged and bodies up to 100 MiB. The path is `/files/` with ejabberd and
   Prosody and **`/httpfileupload/` with Openfire**. With nginx:

   ```nginx
   server {
       listen 443 ssl;
       server_name upload.chat.example.org;
       ssl_certificate     /etc/letsencrypt/live/upload.chat.example.org/fullchain.pem;
       ssl_certificate_key /etc/letsencrypt/live/upload.chat.example.org/privkey.pem;
       client_max_body_size 101m;
       location /files/ {          # Openfire: /httpfileupload/
           proxy_pass http://127.0.0.1:5445;
           proxy_set_header Host $host;
           proxy_request_buffering off;
       }
   }
   ```

| setting of `make env` | what it does | default |
|---|---|---|
| `UPLOAD_URL` | the address clients are given | `https://upload.<domain>/files/`; Openfire `https://upload.<domain>/httpfileupload/` |
| `UPLOAD_PORT` | the port on the host's loopback | 5445 |
| `UPLOAD_DIR` | the directory all nodes share, in a cluster alone ([cluster.md](cluster.md)) | none |

Without a proxy, let clients use port 5443, which serves the same files with
the domain's certificate:

```sh
make env DOMAIN=<domain> IP=<address> UPLOAD_URL=https://<domain>:5443/files/
make up  DOMAIN=<domain>
```

With Openfire the address ends in `/httpfileupload/` here too.

## Limits

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| one file | 100 MiB | 100 MiB | 100 MiB |
| one account | none until you set one | the same | the same |
| the files are in | the volume `uploads` | the volume `prosody` | the volume `openfire` |
| or, with `UPLOAD_STORE=s3` | [an S3 store](#in-an-s3-store) | the same | the same |

- **One account**: `make env QUOTA_FILES=...` for everybody, `scripts/quota.sh` for one
  account ([accounts.md](accounts.md), "The quotas"). A file that does not fit
  is refused before it is sent: "Your storage for files on this server is full
  (1 GiB)". Conversations and Gajim have that text to show; Dino 0.5 only marks
  the file as failed.
- **Nothing removes old files by itself.** A full account sends files again when
  you give it more room or delete its old files:
  `scripts/quota.sh <domain> files ann 365 --delete`.
- **People delete their own files** with a client that can: the server takes a
  request with the file's URL from whoever uploaded it, on any of their devices,
  and from nobody else. The room is free at once. `make env ENABLE_UPLOAD_DELETE=no`
  turns it off. It is as proposed for XEP-0363 (xsf/xeps 1584, not adopted yet:
  it may change with that text). From 0.11-rc2 on anotherim-js deletes a file
  that is taken out of a draft while it still goes up; one that is up already
  stays. On Openfire it works for files since this quota came.
- A link to a deleted file is dead for everybody who got it. Copies they
  downloaded stay.
- What counts is what is stored, files from before this quota too. A file
  whose upload was asked for and never came counts for ten minutes at most
  (five on Openfire). A slow upload is not cut.
- **On Openfire, files sent before this quota came count for nobody.** Openfire
  did not write down whose they were. `scripts/quota.sh <domain> list` shows them
  together, under the address `null`.
- **Files the gateways bring have no limit.** A gateway sends them under its own
  address and cannot say for whom. `list` shows what each one's take: watch the
  disk. On ejabberd those from before this quota are under `null`, until
  somebody the gateway sent files for sends another.
- **When an account is deleted**, ejabberd deletes its files too; Prosody and Openfire
  keep them: [how to delete them](accounts.md#a-deleted-accounts-files), best before the name is freed.
- An account may have 200 uploads announced and not sent; more are refused for
  some minutes. On ejabberd and Openfire somebody who has very many files
  (tens of thousands) and sends more than 200 at once may be told so too,
  though all were sent; it passes by itself.
- Only the server's own users may upload, and the gateways for the files they
  bring. Guests may not.
- Whoever has a file's URL can read the file. The URL cannot be guessed, and
  clients encrypt files in OMEMO chats.

## In an S3 store

`UPLOAD_STORE=s3` keeps what people send in an [S3 store](store.md): in RustFS beside
the server, or in one of yours. It is off unless you ask.

**It is one way.** Once a file has gone to the store there is no way back to the
disk, and `make env` and `make up` refuse `UPLOAD_STORE=local`. Decide before you
turn it on.

```sh
make env DOMAIN=<domain> IP=<address> UPLOAD_STORE=s3
make up  DOMAIN=<domain>
```

For a store of yours add `S3_ENDPOINT`, `S3_REGION`, `UPLOAD_S3_BUCKET` and
`UPLOAD_S3_KEY_FILE` ([store.md](store.md)), and `TLS_CA_BUNDLE=<file>` if its certificate is
not from a public CA. A Garage has the region `garage`, unless you named it
otherwise.

Your proxy stays as it is, and you need it: with `UPLOAD_STORE=s3` nothing is given out
at port 5443.

### What changes, and what does not

- A file arrives on the disk as before and is copied to the store at once. An hour
  later it is made **hollow** on the disk: name, size and time stay, the content is
  in the store alone. Files under 64 KiB are copied and stay whole.
- Limits, quotas, `scripts/quota.sh`, deleting and links work as before: the server still
  does all that itself.
- A deleted file's link is dead at once. Its content leaves the store a day later.
- With the store away people go on sending, and get the files that are still on the
  disk. For the others they are told to try again later (`503`).
- The disk holds about 8 KiB for each file, the last hour's files, and all new ones
  while the store is away.
- On a disk that cannot make holes in files, or on an NFS without locks between the
  hosts, files are copied and stay whole. `make uploads-status` says so.
- A hollow file is never given out for content, by none of our servers: with a wrong
  setting, or a volume restored somewhere else, people get `503`. A file sent
  with such a mark in it is refused (`403`).
- Whoever runs a store outside can read every file that is not encrypted by OMEMO.
  With ejabberd the files' names are there too.

`make uploads-status DOMAIN=<domain>` says what is where and what is wrong; `make
check` says it too.

### Files from before

**They stay on the disk**, for as long as you like, and work as before. To move them:

```sh
make uploads-to-s3 DOMAIN=<domain>          # RATE=50: MiB a second at most; 20 unless given
```

It says how much there is, moves it while the server runs, and counts at the end.
You may stop it and start it again.

### When files look hollow and are not ours

Older releases took in files with our mark. `make uploads-status` counts them, and S3
does not begin while there are any. If the uploads' directory was used with another
store before, that store has their content: name it. If not, somebody uploaded them so:

```sh
make uploads-pass DOMAIN=<domain>             # says how many, and changes nothing
make uploads-pass DOMAIN=<domain> COUNT=<that number>
```

They stay on the disk, are given out to nobody, and are in nobody's way.

### Off again

While no file is hollow yet, `UPLOAD_STORE=local` goes. The bucket keeps its copies. Turned
on again with that bucket, the program knows it: what people deleted meanwhile is deleted
there a day later, and the files on the disk stay until you move them.

### When it says that files are missing

What is in the store and not on the disk was deleted by its owner, or the disk has
lost it. The program cannot know. So it deletes nothing from the store when more
than ten files, or 2 in 100, are missing at once, and says so. While a part of the
uploads' directory cannot be read it deletes nothing at all, and says that too.

| what happened | do |
|---|---|
| somebody deleted many files, or a big account was removed | `make uploads-confirm DOMAIN=<domain>`: for the files that are missing now, not for later ones |
| the volume was lost | `make uploads-take DOMAIN=<domain>`: it makes the hollow files again from what is in the store. Until then nothing is deleted |
| the volume was put back from an older backup | the same, **within a day** |

`uploads-take` also takes over a bucket that another program filled (below). It
never deletes and never writes over a file. It refuses a bucket that is not the one
the hollow files here went to.

### Backup

The store has the content, the volume says which files there are: both are needed.
With RustFS the [server's backup](update-backup.md) takes both together. With a
store of yours save the volume first, then the bucket.

| you put back | then |
|---|---|
| both, saved together | all is as it was |
| a volume older than the bucket | files sent since then are unknown. **Within a day** say `uploads-take`, and they are known again; after it they count as deleted. With Prosody and Openfire their links stay dead if the database is older too |
| a bucket older than the volume | files that went to the store since then are **lost**. `make uploads-status` counts them |

The marks in hollow files depend on nothing in `state/<domain>/`. They work with
new keys as well as with old ones.

Copy the volume with a tool that knows holes (`tar -S`, `cp --sparse=always`,
`rsync -S`). Another tool does no harm but writes every hollow file out in full
size, as zeros.

### The store is lost for good

First look for a backup of the bucket: put back, it has everything again. If there
is none, what went to the store is lost, and until you say so people get "try again
later" for it, and new files stay on the disk.

To begin anew, name an empty bucket. RustFS makes its own at its next start; for a
store of yours make it there, and if its name or address is another, give it to `make
env` with `CONVERTED=yes`. Then:

```sh
make uploads-anew DOMAIN=<domain>             # says how many files are lost, and changes nothing
make uploads-anew DOMAIN=<domain> LOST=<that number>
```

The lost files' links are dead from then on and their room in people's quotas is free.
Everything that is whole on the disk stays and goes to the new store. The command
names the bucket it means. It refuses while the store does not answer, while it is
the right one after all, and when that bucket is not there or not empty. Should the
old store turn up again, name it and say `uploads-take`: it is known, as long as
nothing has gone to the new one.

### Another store later

Copy the whole bucket yourself, with your store's own tool, the object
`.s3uploads/id` with it. Then give `make env` the new settings and `CONVERTED=yes`
once. The program compares that object first: with a wrong bucket it does nothing
and says so.

### Taking over a bucket of another program

For an ejabberd whose uploads went to S3 by `external_secret`: ejabberd gave out
`<address>/<account>/<random>/<name>`, and a program stored each file under that
path, without the address. Links go on working if the address stays the same.

Before anything is taken over the program only reads that bucket.

```sh
make env ... UPLOAD_STORE=s3 UPLOAD_URL=<the old address, with its path> S3_ENDPOINT=... UPLOAD_S3_BUCKET=...
make up DOMAIN=<domain>
make uploads-take DOMAIN=<domain>
```

People then get files with the type that follows from the name, as ejabberd does it,
not the one the sender gave. ejabberd shows images and text in the browser, without
scripts, and offers everything else for saving.

### Beside an ejabberd you run without our `make`

You need our ejabberd image from 2026.12-3 on, or its patches and
`mod_account_quota_http`. The program runs from its own image:

```sh
cat > /srv/chat/s3uploads.env <<'END'
UPLOADS_SERVER=ejabberd
UPLOADS_DIR=/uploads
UPLOADS_BACKEND=http://127.0.0.1:5445
UPLOADS_LISTEN=127.0.0.1:5452
UPLOAD_URL=https://files.example.org/upload/
S3_ENDPOINT=https://s3.example.org
S3_REGION=garage
S3_BUCKET=xmpp-files
S3_KEY=...
S3_SECRET=...
# S3_CA=/ca.pem      a private CA of the store's, mounted there
END
chmod 600 /srv/chat/s3uploads.env
podman run -d --name s3uploads --restart always --network host --read-only --tmpfs /tmp:mode=1777 \
    --cap-drop all --security-opt no-new-privileges --user <uid>:<gid of ejabberd> \
    --env-file /srv/chat/s3uploads.env -v /srv/chat/uploads:/uploads \
    dev.another.im/another-im/s3uploads:1.0
```

`/srv/chat/uploads` is ejabberd's `docroot`; make it before, owned by ejabberd's
user. In `ejabberd.yml`:

```yaml
listen:
  -
    port: 5445
    ip: "127.0.0.1"
    module: ejabberd_http
    request_handlers:
      /upload: mod_account_quota_http     # mod_http_upload, but it gives out no file
modules:
  mod_http_upload:
    hosts: [upload.example.org]           # as it was
    put_url: https://files.example.org/upload
    docroot: /srv/chat/uploads
    allow_delete: true
    # get_url and external_secret go
```

To change over without a gap, while the old program goes on running:

1. Start `s3uploads` as above. It reads the bucket, changes nothing in it, and says
   in its log that `take` is wanted.
2. nginx: what carries the old signature (`?v=`), and what the new way does not have
   yet, still goes to the old program.

   ```nginx
   location /upload/ {
       client_max_body_size 101m;
       proxy_request_buffering off;
       proxy_set_header Host $host;
       proxy_intercept_errors on;
       error_page 404 502 503 504 = @old;
       if ($arg_v) { return 404; }          # a slot from before the change
       proxy_pass http://127.0.0.1:5452;
   }
   location @old { client_max_body_size 101m; proxy_request_buffering off; proxy_pass http://127.0.0.1:8080; }
   ```

3. Change `ejabberd.yml` and restart ejabberd, or `ejabberdctl reload_config`.
4. `podman exec s3uploads /s3uploads take`. From now on quotas count these files and
   people can delete them.
5. An hour later the same command again, for what came by old slots since. **The same
   day**: a file the bucket has and ejabberd does not know is taken for deleted
   after a day.
6. Take `error_page`, `if` and `@old` out of nginx, and stop the old program.

`podman exec s3uploads /s3uploads status` says how it is.

## Openfire: give the files a disk of their own

If uploads fill the disk the database is on, the server stops. Keep the volume
`openfire` on another file system than `postgres`. For a directory
`/srv/uploads` there, before the first `make up`:

```sh
chown 9000:9000 /srv/uploads
docker volume create --opt type=none --opt o=bind \
    --opt device=/srv/uploads <project>_openfire
```

`<project>` is `COMPOSE_PROJECT_NAME` in `state/<domain>/compose.env`. With
Podman write `podman unshare chown` and `podman volume`. `make up` then warns
that it did not make the volume itself, and uses it.

## Sticker packs

The server keeps a public catalogue of sticker packs (XEP-0449): the node
`urn:xmpp:stickers:0` on `pubsub.<domain>`. Any client may read it; the app
lists it under "All stickers". To add a pack, on any machine with libtacky's
`tackyd`:

```sh
tackyd stickers publish -acc admin@<domain> -password <password> \
    -dir DIR -name NAME [-summary TEXT]
```

It uploads the images in `DIR`, makes the node if there is none, and prints the
pack's address:
`xmpp:pubsub.<domain>?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=<id>`.

- Whoever makes the node owns it, and only the owner and its publishers may
  add packs. On ejabberd every local user may make nodes, so publish the first
  pack yourself, early. On Prosody only administrators make nodes. On Openfire
  the catalogue is not tested.
- The images are ordinary uploads. Remove old uploads, and the packs lose
  their images.
- Telegram's stickers are not in the catalogue. The gateway serves them itself
  since tackygram 0.5, at the same node on `telegram.<domain>`. Packs that an
  older gateway put into the catalogue stay readable.
