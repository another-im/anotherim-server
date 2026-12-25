# Installing, starting, stopping

The README has the shortest way to a running server. This page says what the
host needs, what `make up` does, and how to throw a trial away.

## What the host needs

- Linux with a public IPv4 address, and a domain whose DNS you can change.
- `git`, `make` and `openssl`.
- Docker or Podman, with Docker Compose. Podman runs it as the provider of
  `podman compose`. The Makefile takes Podman when it is there, else Docker;
  `ENGINE=docker` on every `make` says otherwise. We run everything on Podman.
  **We have never run it on Docker.**
- With rootless Podman, ports below 1024 need
  `sysctl net.ipv4.ip_unprivileged_port_start=80` (25 for mail). Rootless
  Podman also hides the clients' addresses, and limits per address then act on
  everybody together: [certificates-dns-ports.md](certificates-dns-ports.md),
  "The clients' addresses".

For a trial without a domain in the DNS:

```sh
make env DOMAIN=chat.test IP=127.0.0.1
make certs-selfsigned DOMAIN=chat.test      # state/chat.test/certs/server.pem, good for a year
make up DOMAIN=chat.test
```

Clients warn about such a certificate, and other servers refuse it.

## The commands

| command | what it does |
|---|---|
| `make env DOMAIN= IP= ...` | writes `state/<domain>/`: settings, secrets, keys. Run it again to change something; it keeps what you do not name |
| `make show [DOMAIN=]` | what there is to choose; with `DOMAIN`, what this deployment is |
| `make dns DOMAIN= IP= [IP6=]` | prints the DNS records and writes `state/<domain>/dns.zone` |
| `make check DOMAIN=` | DNS, ports and certificate, a line each: `ok`, `WRONG` or `--` |
| `make up DOMAIN=` | starts, or applies what `make env` changed |
| `make status`, `make logs`, `make down` | state, logs, stop. `make down` keeps all data |
| `make update DOMAIN=` | fetches the images anew, then `make up` |
| `make certs-selfsigned DOMAIN=` | a certificate for trying things out |
| `make pg-schema DOMAIN=` | prepares a PostgreSQL of your own ([postgresql.md](postgresql.md)) |

The server's own commands run in its container:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl help
docker compose --env-file state/<domain>/compose.env exec prosody prosodyctl shell help
docker compose --env-file state/<domain>/compose.env exec openfire openfirectl
```

With Podman write `podman compose` for `docker compose`, here and in all of
these pages.

## What `make up` does

- It asks the image whether it knows the deployment's settings
  (`FEDERATION`, `ROOMS`, `MORE_DOMAINS`, the reserved names) and does not
  start one that would ignore them.
- It marks the deployment as started. Some choices are fixed from then on
  ([settings.md](settings.md)).
- It removes the containers of a part you turned off and says which. Their
  volumes stay. It also removes any other container of this compose project
  that no compose file names, so give containers of your own another project.
- With `CERTS=acme` it asks for the certificate when one is missing.
- When the server's own container must be made anew, compose replaces that one;
  the parts run on and connect again. Everybody is disconnected for about half
  a minute, and their apps reconnect. A deployment made by a release up to
  20261225.1 is stopped and started as a whole, once, and `make up` says so.
- When nothing changed it touches no container.

Turning MUX on or off makes the server's container anew. Turning the Telegram
gateway on or off does not on ejabberd.

Compose by hand works too, but does none of this:
`docker compose --env-file state/<domain>/compose.env up -d`. For the first start
after an update from 20261225.1 or older run `make down` before it.

An `IMAGE` or `..._IMAGE` exported in your shell wins over the one in
`compose.env`. Give images to `make env`, not to the shell.

## Throwing a trial away

**This deletes everything**: accounts, history, rooms, uploads, the parts'
data, and every secret and key.

```sh
docker compose --env-file state/<domain>/compose.env down -v   # the containers and every volume of the deployment
rm -rf state/<domain>                                          # its settings, secrets and keys
```

With rootless Podman some files in `state/<domain>/` belong to the containers'
users: `podman unshare rm -rf state/<domain>`. No `make` target does this.
