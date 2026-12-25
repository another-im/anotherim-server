# Uploads and sticker packs

Files and pictures go through `upload.<domain>` (XEP-0363). The server
listens for them on the host's loopback only, so you put a TLS proxy in front.
**Without the proxy nobody can send a file.** `make check` says whether the
address answers.

## The proxy

1. Point `upload.<domain>` at the host. `make dns` prints the record.
2. Get a certificate for `upload.<domain>`. It is the proxy's; the server does
   not ask Let's Encrypt for this name. With `CERTS=acme` the server holds port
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
| one account | 1 GiB | 1 GiB | 1 GiB |
| the files are in | the volume `uploads` | the volume `prosody` | the volume `openfire` |

- **One account**: `make env UPLOAD_QUOTA=...` for everybody, `quota.sh` for one
  account ([accounts.md](accounts.md), "The quotas"). A file that does not fit
  is refused before it is sent: "Your storage for files on this server is full
  (1 GiB)". Conversations and Gajim have that text to show; Dino 0.5 only marks
  the file as failed.
- **Nothing removes old files by itself.** A full account sends files again when
  you give it more room or delete its old files:
  `./quota.sh <domain> files ann 365 --delete`.
- **People delete their own files** with a client that can: the server takes a
  request with the file's URL from whoever uploaded it, on any of their devices,
  and from nobody else. The room is free at once. `make env UPLOAD_DELETE=0`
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
  did not write down whose they were. `quota.sh <domain> list` shows them
  together, under the address `null`.
- **Files the gateways bring have no limit.** A gateway sends them under its own
  address and cannot say for whom. `list` shows what each one's take: watch the
  disk. On ejabberd those from before this quota are under `null`, until
  somebody the gateway sent files for sends another.
- ejabberd deletes an account's files with the account. On Prosody and Openfire
  they stay; `files ann 1 --delete` works there for an account that is gone.
  Do it before you give the name free: whoever takes it takes the files too.
- An account may have 200 uploads announced and not sent; more are refused for
  some minutes. On ejabberd and Openfire somebody who has very many files
  (tens of thousands) and sends more than 200 at once may be told so too,
  though all were sent; it passes by itself.
- Only the server's own users may upload, and the gateways for the files they
  bring. Guests may not.
- Whoever has a file's URL can read the file. The URL cannot be guessed, and
  clients encrypt files in OMEMO chats.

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
