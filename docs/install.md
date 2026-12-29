# Installing, starting, stopping

The README has the shortest way to a running server. This page says what the
host needs, what `make setup` and `make up` do, and how to throw a trial away.

## What the host needs

- Linux with a public IPv4 address, and a domain whose DNS you can change.
- `git`, `make` and `openssl`, and the common tools: `sh`, `awk`, `grep`, `sed`, `xargs` (findutils), and of
  GNU's coreutils `base64`, `cat`, `chgrp`, `chmod`, `chown`, `cksum`, `cp`, `cut`, `date`, `dirname`, `fold`, `head`,
  `id`, `ls`, `mkdir`, `mktemp`, `mv`, `paste`, `printenv`, `rm`, `rmdir`, `seq`, `sleep`, `sort`, `stat`, `tail`,
  `timeout`, `tr` and `uniq`. Debian, Fedora and their like have all of these but `git`, `make` and `openssl` from the start; on
  NixOS look first. When one is missing, every command says which, and does nothing.
- To [move here from another server](migrate.md) also `bash`, `cmp` (diffutils), `find` (findutils), `tar`, and
  `basename`, `comm`, `ln`, `mkfifo`, `realpath`, `sha1sum`, `sha256sum` and `wc` (coreutils).
- For the DNS part of `make check` one of `dig`, `drill` and `host`; without them it asks out of the server's container.
- Docker or Podman, with Docker Compose v2 or later. Podman runs it as the
  provider of `podman compose`. The Makefile takes Podman when it is there, else
  Docker; `ENGINE=docker` on every `make` says otherwise. For Docker read
  "[With Docker](#with-docker)" below.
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

Conversations and Psi ask whether to trust such a certificate; Dino does not
connect with it; other servers refuse it. It is signed by a CA made for it alone,
whose key is not kept. An app, a phone or a browser that is told to trust
`state/chat.test/ca.pem` trusts this one certificate and no other. The command run
again makes both anew.

`make setup` can do it too, with `DNS_CHECK=no`: see below.

## What `make setup` does

```sh
make setup DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme
```

It is for a new deployment, once. It takes every choice of `make env`, and does what is
below under "[By hand](#by-hand)":

1. the choices (`make env`);
2. are the DNS records there, and with `TLS_CERTS=files` the certificate? If not, it
   says what is missing and stops;
3. starts the server (`make up`) and waits for it;
4. makes the administrator;
5. `make check`, and says what is left to you.

Whenever it stops, or you stop it, give the same command again: it goes on. When it has
come to its end it refuses, and so it does for a deployment made without it: from then
on `make env` and `make up` are the way.

| setting | |
|---|---|
| `ADMIN_USERNAME` | the administrator's name: `ann` is `ann@<domain>`. Not given: `admin` |
| `ADMIN_PASSWORD` | the password. Not given, one is made and shown once, at the end; it is kept nowhere. One you type stays in your shell's history |
| `DNS_CHECK=no` | goes on though the DNS records cannot be seen from this host: in a LAN, for a trial, or where the resolver here gives other addresses than the world gets. For this one command, not kept. The certificate must be there all the same |

- An account of that name that is there already is not changed.
- `ADMIN_USERNAME` is in small letters, digits, dot, dash and underscore, a letter first.
  No name is refused besides: the [reserved names](accounts.md#reserved-names) are closed to
  people who register, not to you.
- With several `DOMAINS` the administrator is the first one's, and the administrator of the whole
  server. The other domains have none of their own.

## By hand

**1. Open the ports**: [certificates-dns-ports.md](certificates-dns-ports.md).

**2. Choose, and get the DNS records.**

```sh
make env DOMAIN=chat.example.org IP=203.0.113.7 TLS_CERTS=acme
make dns DOMAIN=chat.example.org IP=203.0.113.7
```

Enter the records it prints at your DNS provider and wait until they resolve. Without
`TLS_CERTS=acme` put your PEM files into `state/chat.example.org/certs/`.

**3. Start it:** `make up DOMAIN=chat.example.org`

**4. Make the administrator**, with a long password. The first line waits until the
server is up. (On Prosody and Openfire it is
[another command](accounts.md#the-administrator).)

```sh
docker compose --env-file state/chat.example.org/compose.env exec ejabberd ejabberdctl started
docker compose --env-file state/chat.example.org/compose.env exec ejabberd \
    ejabberdctl register admin chat.example.org '<password>'
```

**5. Put a TLS proxy in front of the uploads**, as in [uploads.md](uploads.md#the-proxy).

**6. Check it:** `make check DOMAIN=chat.example.org`

## With Docker

Tried: Docker Engine 29.10 with Compose 5.8, from Docker's own packages, on Debian 13
in a virtual machine. Of Debian's own `docker.io` (26.1, Compose 2.26) one person's
day on ejabberd alone. Not tried: rootless Docker, a cluster on it, other versions.

Docker runs as root after a usual installation. Your user must be root or in the
group `docker`. The commands and files are the same as with Podman. Three things
differ.

**1. Docker opens the published ports past `ufw`.** "Deny" in `ufw` closes none of
them to IPv4 clients. All of [these ports](certificates-dns-ports.md) are meant to
be open but those on the loopback, which stay closed. IPv6 clients do go through
`ufw`: open the ports there for them. To close a port to everybody, 5269 here, put
a rule into Docker's own chain, with your network card in place of `eth0`:

```sh
iptables -I DOCKER-USER -i eth0 -p tcp -m conntrack --ctorigdstport 5269 --ctdir ORIGINAL -j DROP
```

A restart of the host forgets it, unless you save it (Debian's package
`iptables-persistent`). A firewall in front of the host, your provider's, works
as ever.

**2. All IPv6 clients seem to come from one address**, Docker's own, and share its
limits: one registration in ten minutes for all of them together, but for an
administrator's invitation, and no limit on their wrong passwords, since a private
address is never shut out. IPv4 clients are seen with their own address.

**3. Docker runs two small processes for every published port**, and calls need many
ports: 95 processes by default, about 700 with `WITH_MUX=yes WITH_TELEGRAM=yes`. In eight
measurements over the three servers those 700 took 1.3 to 3.2 GB of memory, on a
machine of 5 GB; the server and its parts take 0.25 GB (ejabberd) to 0.6 GB
(Openfire). With the file below there are none of these processes, about 4 GB of
the 5 stay free, and calls and the ports on the loopback work as before.

One file settles the last two. It holds for every container of the host. Write it
before the first `make up`, to `/etc/docker/daemon.json`:

```json
{
  "userland-proxy": false,
  "default-network-opts": {"bridge": {"com.docker.network.enable_ipv6": "true"}}
}
```

Then `systemctl restart docker`. If the deployment is there already, run `make
down` and `make up` after it: only a new network takes this. **Do not use the file
with Docker 26.1:** its IPv6 line does nothing there, and without those processes
nothing is left that takes IPv6 clients in.

With the file Docker opens the ports past `ufw` for IPv6 too, and a rule as above is
needed in `ip6tables` as well.

The logs: `make env` finds out whether Docker writes them without a limit, as it
does by itself, and then has each container keep 100 MB at most.

## The commands

| command | what it does |
|---|---|
| `make setup DOMAIN= IP= ...` | a new deployment, from its choices to the running server and its administrator; once |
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
  (`ENABLE_FEDERATION`, `WITH_MUX`, `DOMAINS`, the reserved names) and does not
  start one that would ignore them.
- It marks the deployment as started. Some choices are fixed from then on
  ([settings.md](settings.md)).
- It removes the containers of a part you turned off and says which. Their
  volumes stay. It also removes any other container of this compose project
  that no compose file names, so give containers of your own another project.
- With `TLS_CERTS=acme` it asks for the certificate when one is missing.
- When the server's own container must be made anew, compose replaces that one;
  the parts run on and connect again. Everybody is disconnected for about half
  a minute, and their apps reconnect.
- When nothing changed it touches no container.

Turning the Telegram gateway on or off makes the server's container anew, but
not on ejabberd.

Compose by hand works too, but does none of this:
`docker compose --env-file state/<domain>/compose.env up -d`.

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
