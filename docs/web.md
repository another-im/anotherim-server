# The web client

With `WEB_ENABLED=yes` people use another.im in a browser at `https://web.<domain>`:
they type their address and password and are in. Nothing is installed. It is
[anotherim-js](https://dev.another.im/another-im/anotherim-js) as static files
in a container of its own, the same with ejabberd, Prosody and Openfire. It
keeps nothing: accounts are on the server, chats and keys in the person's
browser.

## Setting it up

A new deployment has it, and it waits for you: steps 2 to 4. Until then its container
runs on the host's loopback, nothing else suffers, and `make check` says "not set up
yet". `WEB_ENABLED=no` leaves it out.

1. A deployment from before 2026.12-3 has it only when it was turned on:
   ```sh
   make env DOMAIN=<domain> IP=<address> WEB_ENABLED=yes
   make up  DOMAIN=<domain>                # the server runs on, nobody is disconnected
   ```
2. Point `web.<domain>` at the host. `make dns` prints the record.
3. Get your TLS proxy a certificate for `web.<domain>`, and one for `<domain>` if you
   take the second server below. They are the proxy's: the server does not ask Let's Encrypt for them. With
   `TLS_CERTS=acme` the server holds port 80, so get them by a DNS challenge, or
   take a proxy that needs port 443 alone, such as Caddy.
4. Give the proxy the first server below. The second is for
   [other web clients](#why-httpsdomain-too). With nginx:

   ```nginx
   server {
       listen 443 ssl;
       server_name web.chat.example.org;
       ssl_certificate     /etc/letsencrypt/live/web.chat.example.org/fullchain.pem;
       ssl_certificate_key /etc/letsencrypt/live/web.chat.example.org/privkey.pem;
       location / {
           proxy_pass http://127.0.0.1:5446;
           proxy_set_header Host $host;
       }
   }
   server {
       listen 443 ssl;
       server_name chat.example.org;
       ssl_certificate     /etc/letsencrypt/live/chat.example.org/fullchain.pem;
       ssl_certificate_key /etc/letsencrypt/live/chat.example.org/privkey.pem;
       location /.well-known/host-meta {
           proxy_pass http://127.0.0.1:5446;
           add_header Access-Control-Allow-Origin * always;
       }
   }
   ```

   With Caddy: `reverse_proxy 127.0.0.1:5446` for `web.chat.example.org`; for
   `chat.example.org` the same for the path `/.well-known/host-meta*`, and
   `header /.well-known/host-meta* Access-Control-Allow-Origin *`.
5. Port 5443 must be open: the browser talks to the server there. Files need
   the uploads' proxy too ([uploads.md](uploads.md)). A proxy of your own in
   front of 5443 must speak TLS on both sides: the server takes nothing else
   there, and cannot see whether the browser's side is safe too.
6. `make check DOMAIN=<domain>` asks both addresses and says what is missing.
   `--` at the second one is no fault.

`make env ... WEB_ENABLED=no` and `make up` turn it off, at any time.

## Which server the page proposes

Yours. `make env` writes `state/<domain>/web/site.json`, your domains with the server's
address, `DOMAIN` first, and the page reads it at `https://web.<domain>/site.json`. It
holds nothing secret. By it the page also finds your server: nothing at `https://<domain>` is needed for it.
A web client older than 1.5.0 does not read it, and needs the second server of step 4.

## Why `https://<domain>` too

For web clients that are not this one, as an app's page elsewhere, and for this one before 1.5.0. A browser cannot look up
SRV records: from `ann@chat.example.org` such a page knows the name `chat.example.org` and nothing more, so it asks
`https://chat.example.org/.well-known/host-meta` where the server is (XEP-0156). The answer names port 5443. `make env`
writes it, and the web client's container serves it. Without it they do not reach the server. At your own
`web.<domain>` nobody notices.

| server | address |
|---|---|
| ejabberd, Prosody | `wss://<domain>:5443/websocket` |
| Openfire | `wss://<domain>:5443/ws/` |

**`https://<domain>` is another website already?** Put the `location` into that
one, or copy the two files `host-meta` and `host-meta.json` from
`state/<domain>/web/` into its `/.well-known/`, with the header.

**More domains** (`DOMAINS`): one web client serves them all. The second server
block is for each domain under its own name.

## What it does not do yet

- **Guests' links.** This version signs guests in on another.im alone, so a
  link to a MUX room does not let a guest in at your `web.<domain>`. People with
  an account are not touched by this.
- It was tried in Chromium alone, not in Firefox, Safari or a phone's browser.
- Notices with the tab closed go through the browser maker's push service
  (Google's, Mozilla's), if the person turns them on. With the tab open they
  need nobody.

## Without the internet

The page loads everything from `web.<domain>` and talks to your server alone. A
LAN needs its own DNS for these names, and certificates its browsers trust, from
an authority of your own.

| setting of `make env` | what it does | default |
|---|---|---|
| `WEB_ENABLED` | `yes`: the web client | `yes` on a new deployment |
| `WEB_PORT` | its port on the host's loopback, for your proxy | 5446 |
| `WEB_IMAGE` | another image | `anotherim-js-web:1.5.0-beta1` |
