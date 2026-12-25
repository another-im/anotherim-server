# A cluster (ejabberd alone)

Several hosts serve one domain on one PostgreSQL. A node holds nothing that
lasts, so a broken one is wiped and joins again. **One ejabberd on a good host
is simpler, and a cluster is no backup.**

Know before you start:

- **It has only run on one machine**, with three nodes and with three separate
  hosts simulated. Never on separate machines.
- With the bundled PostgreSQL everything hangs on the first host. While it is
  away nobody can log in anywhere; if it is lost, so is all data. A cluster
  that is to outlive any one host needs a PostgreSQL elsewhere, with its own
  standby and backups (`SQL_HOST=`).
- MUX and the gateways are one instance each, on one host. While MUX's host is
  away its rooms are away. Chats, gateways and push go on.
- **Nothing limits password guessing in a cluster.** Give the administrator a
  long random password.
- `CERTS=acme` is refused. Every host has the same certificate files.
- `MODE` is fixed once a deployment has started.

## Setting it up

You need a private network between the hosts (WireGuard will do) and a
directory every node mounts, such as NFS or CephFS, writable by uid 9000. Open
4370, 5347, 5348, 5350-5352 and 5432 between the nodes **only**: the traffic
between nodes is not encrypted. TLS for it is possible through `ERL_OPTIONS`
(`-proto_dist inet_tls`), is yours to set up, and was not tried.

**The first host**, private address 10.0.0.1:

```sh
make env DOMAIN=chat.example IP=203.0.113.7 MODE=cluster NODE=10.0.0.1 UPLOAD_DIR=/srv/uploads \
    CLUSTER="10.0.0.1 10.0.0.2"       # every node's private address, for MUX and the gateways
# the certificate goes into state/chat.example/certs/
make up DOMAIN=chat.example
```

**Copy its state directory to each other host.** Some files belong to the
containers' users, so a plain `scp` fails. From the repository's directory:

```sh
# rootless Podman (tried between two directories of one machine, not over ssh)
podman unshare tar --numeric-owner -C state -cf - chat.example |
    ssh HOST2 'cd anotherim-server && mkdir -p state && podman unshare tar --numeric-owner -C state -xpf -'
# Docker, or as root (not tried): you need the same numeric uid on both hosts
sudo tar --numeric-owner -C state -cf - chat.example |
    ssh HOST2 'cd anotherim-server && mkdir -p state && sudo tar --numeric-owner -C state -xpf -'
```

**On each other host**:

```sh
make env DOMAIN=chat.example IP=203.0.113.8 MODE=cluster NODE=10.0.0.2 SEED=10.0.0.1 \
    SQL_HOST=10.0.0.1 UPLOAD_DIR=/srv/uploads
make up DOMAIN=chat.example
make status DOMAIN=chat.example       # every node; an error when one it knows is missing
make dns DOMAIN=chat.example IP=203.0.113.7 NODES="203.0.113.7 203.0.113.8"
```

- `IP` is each host's own public address. `NODES` are the public addresses,
  `CLUSTER` the private ones.
- With a PostgreSQL of your own, give `SQL_HOST` and `SQL_PASSWORD` on every
  host, and run `make pg-schema` once before the first start.
- `make dns` gives every node equal weight. A TCP balancer in front of 5222,
  5223 and 5443 works too.
- `upload.<domain>` may go to any node.

## Daily work

| to | do |
|---|---|
| see the cluster | `make status`, on each host after any trouble with the network |
| take this node out | `make leave`; `make up` brings it back |
| take out a host lost for good | on another host `make forget DOMAIN=... NODE=<its private address>` |
| put a new host in its place, at the same address | an empty volume `database`, `make env ... SEED=<a host that runs>`, `make up`; no `forget` |
| update | one host after the other |
| restore the database | `make down` on every other host first, then [update-backup.md](update-backup.md) on the one with PostgreSQL |
| move MUX and the gateways | there `make env ... PARTS_HERE=0` and `make up`; copy the volumes `mux` and `tackygram` and `state/<domain>/tackygram/`; on the new host `PARTS_HERE=1 CLUSTER="..."` and `make up`; change the record of `sfu.` and open the ports |

**Never let MUX or a gateway run on two hosts**: the messages would split
between them.

"An empty volume `database`" is the node's own volume, `<project>_database`.
**It is not `postgres`, which holds all accounts and messages.**

- **The first host was lost.** Its replacement must be given `SEED=` a host
  that runs. Without it the empty node starts a second server on the same
  database. With the bundled PostgreSQL `make env` refuses `SEED=` there: take
  every host down, empty their `database` volumes, and start the first one
  first (not run at the same address).
- **A deployment that ran as `single`** becomes the first host with
  `CONVERTED=1`, its uploads copied to `UPLOAD_DIR` and its `database` volume
  emptied.
- **A node is to run alone again**: first `make down` on every other host, for
  good, or there are two servers on one database. Then here `make down`, empty
  the `database` volume, `make env ... SEED= PARTS_HERE=1 CLUSTER=<this node's
  private address>` and `make up`. `SEED=` has to be given empty: left out, the
  old one is kept.
  With the bundled PostgreSQL only the first host can. On another host bring the
  volumes of MUX and the gateways over first, as in the table.

**The first host's private address changes.** With the bundled PostgreSQL:

1. On every host `make down`, then empty the volume `database`.
2. On the first `make env ... NODE=<new> CLUSTER="<new> ..." CONVERTED=1`,
   without `SEED`, and `make up`.
3. On each other `make env ... SQL_HOST=<new> SEED=<new> CLUSTER="<new> ..."
   CONVERTED=1` and `make up`.

With a PostgreSQL of your own the others may run on (not run). Take only the
first down, empty its `database` volume, then `make env ... NODE=<new>
SEED=<a host that runs> CLUSTER="<new> ..." PARTS_HERE=1` and `make up`. Without
`PARTS_HERE=1` MUX and the gateways would run nowhere.

## When a node goes

| | what people notice |
|---|---|
| stopped or replaced | nothing is lost. Its people are on another node after half a second; a room on it is silent up to 7 seconds; MUX and the Telegram gateway up to 33 seconds |
| killed | the same, but a message on its way into a room of that node at that moment arrives only if the app sends it again |
| the host vanishes (power, cable) | the others notice after about a minute. **Messages written in that minute to people who were on it can be missing**, though the sender was told "received". Rooms are silent for a minute and a half |
| the bundled PostgreSQL is away | nobody can log in, and who writes is disconnected; ten seconds after it is back all are in again |

A message an app sends again may then be there twice. `net_ticktime` in
`ejabberd.yml` (60 seconds) shortens the minute for a vanished host, on all
nodes at once and with all of them stopped. A short one takes a busy node for a
dead one.

**Hosts that lose sight of each other do not find each other again by
themselves.** Ten seconds without a packet did no harm, ninety did. Each side
then serves alone, and people on different sides get each other's messages only
from the history. `make status` fails when a node is missing. Restart the node
that stands alone (`make down`, `make up`); if all do, one of them.

## Sizes

For 100,000 connected people plan three nodes of 8 vCPU and 16 GB,
any two of which carry the load; `SQL_POOL=32`; PostgreSQL's `max_connections`
above the sum of the pools; `NOFILE` 524288.

Not tried: separate machines and what the engine publishes there, UDP, a
firewall on the private ports, `SQL_SSL=1`, `make pg-schema` over the host's
network, an upload directory on NFS or CephFS. Limits on guests and on key
requests count per node.
