# Certificates, DNS and ports

```sh
make dns   DOMAIN=chat.example.org IP=203.0.113.7 IP6=2001:db8::7     # the records to enter; IP6 is optional
make check DOMAIN=chat.example.org                                    # what is there against what is needed
```

## The certificate

It must name:

| name | when |
|---|---|
| `<domain>`, `conference.<domain>` | always |
| `mux.<domain>` | `MUX=1` beside the server's own rooms |
| every domain of `MORE_DOMAINS` and its `conference.` | with more domains |

`upload.<domain>`, `web.<domain>`, `ntfy.<domain>` and `sfu.<domain>` are your TLS proxy's names;
it has certificates of its own, with `WEB=1` one for `<domain>` too.

**`CERTS=acme`: Let's Encrypt.** Port 80 must reach this host for each name, so
enter the DNS records first. `make up` asks for the certificate and stops with
the error when that fails; mend DNS or port 80 and run it again. One name that
cannot be proven fails the whole order. Renewal is by itself, a week before the
end on ejabberd, 30 days on Prosody and Openfire. Not in a cluster.

**`CERTS=files`, the default: your own.** Put PEM files into
`state/<domain>/certs/`: certificate, chain and key, in one file or several, as
certbot leaves them. A wildcard certificate will do.

- The files must be readable by everyone (0644), since the server runs as uid
  9000. No other user of the host can enter `state/<domain>/`.
- With `TACKYGRAM=1` one certificate must name `<domain>` itself, not only
  `*.<domain>`.
- After a renewal put the new files in place of the old. Prosody and Openfire
  take them by themselves. **ejabberd must be told**, in a cluster on every
  host; no client is dropped:

  ```sh
  docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl reload_config
  ```

## DNS

`make dns` prints the zone and writes it to `state/<domain>/dns.zone`:

| records | for |
|---|---|
| A, AAAA | `<domain>`, `conference`, `upload`; with parts `mux`, `sfu`, `web`, `ntfy` |
| SRV `_xmpp-client._tcp` 5222, `_xmpps-client._tcp` 5223 | clients |
| SRV `_xmpp-server._tcp` 5269, also for `conference`, `mux` | other servers |
| SRV `_stun`, `_turn`, udp and tcp, 3478 | calls |

`telegram.<domain>`, `proxy.<domain>` and `pubsub.<domain>` need no record.
Never add `_xmpps-server`: there is no direct TLS port for servers.

## Ports

| port | for | open to |
|---|---|---|
| 5222, 5223 tcp | clients: STARTTLS, direct TLS | everybody |
| 5269 tcp | other servers | everybody, unless `FEDERATION=off` |
| 5443 tcp | web clients: WebSocket; the proof of work's page | everybody |
| 3478 udp and tcp, 49160-49199 udp | calls: STUN, TURN and its relay | everybody |
| 7777 tcp | file transfers between two clients; not on Openfire. On ejabberd 2 MiB/s each, ten at once a user | everybody |
| 80 tcp | Let's Encrypt, with `CERTS=acme` | everybody |
| 443 tcp | your TLS proxy: `upload.`, `web.`, `ntfy.`, `sfu.`, and `<domain>` for the web client | everybody |
| 5445 tcp (`UPLOAD_PORT`) | uploads, on the host's loopback | your proxy |
| 5446 tcp (`WEB_PORT`) | the web client, on the host's loopback, with `WEB=1` | your proxy |
| 5451 tcp (`NTFY_PORT`) | [ntfy](ntfy.md), on the host's loopback, with `NTFY=1` | your proxy |
| 5444 tcp (`TACKYGRAM_HTTPS_PORT`) | Telegram's files, with `TACKYGRAM=1` | everybody |
| 50300-50399 udp (`TACKYGRAM_CALL_PORTS`) | Telegram calls, with `TACKYGRAM=1` | everybody |
| 50000-50200 udp, 7881 tcp | voice in MUX's rooms, with `MUX=1` | everybody |
| 3479 udp, 5349 tcp | TURN for that voice | everybody |
| 7880 tcp | its signalling, on the host's loopback | your proxy |
| 4370, 5347, 5348, 5350-5352, 5432 tcp | a cluster, on the private address | the nodes alone |

With Docker, `ufw` does not close these ports: [install.md](install.md), "With
Docker".

The admin API (5280) and, outside a cluster, the parts' ports (5347 to 5352)
stay inside the containers.

## `make check`

It prints a line for each thing: `ok`, `WRONG` with what is there and what is
needed, or `--` for what cannot be seen from here. It exits 1 when a line is
`WRONG`.

- **Records**: all that `make dns` prints. It asks the zone's own name servers,
  so a fresh change shows at once. It uses `dig`, `drill` or `host`, or else
  the server's image.
- **Ports**: every TCP port at `IP`, and the uploads' address. UDP cannot be
  seen. Run on the server itself, it does not show what a firewall in front
  does.
- **The web client**, with `WEB=1`: the page, and the address of the server that
  it asks for at `https://<domain>`.
- **Certificate**: the names, in the files and as the server presents them.

`IP` and `IP6` are those of the last `make dns` unless you give them. It asks
DNS and your own server, nobody else.

## The clients' addresses

Registration, guests' logins, failed logins and the Telegram gateway have
limits per address. They need each client's real address. **Rootless Podman
hides it**: every client arrives from one internal address, so one
registration holds back everybody's, and the limit on failed logins does
nothing. Docker shows each IPv4 client's own address, and hides IPv6 clients
in the same way until you give its networks IPv6: [install.md](install.md),
"With Docker". Podman run as root keeps IPv4 addresses.

Check once: log in, and look in `make logs` whether ejabberd names the client's
address or a private one.

## The limit on failed logins (ejabberd)

Twenty wrong passwords in a row from one address, and the address is refused
for ten minutes. To let one in again: `ejabberdctl unban_ip <address>`.

- It only slows guessing. One good login from the address clears the count.
- Private addresses are never counted. In a cluster it is off. A long password
  is what protects the administrator.
- Behind a proxy or NAT with a public address, one person's wrong passwords
  shut out everybody there. Give your proxy a private address towards the
  server.
