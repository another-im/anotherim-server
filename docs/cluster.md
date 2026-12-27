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
- MUX, the gateways, one sign-on and Nextcloud are one instance each, on one host.
  While MUX's host is away its rooms are away, and while Nextcloud's is, its files.
  While one sign-on's is away nobody new signs in and nobody is shut; the passwords
  people have go on. Chats, gateways and
  push go on.
- **Nothing limits password guessing in a cluster.** Give the administrator a
  long random password.
- `TLS_CERTS=acme` is refused. Every host has the same certificate files.
- `ENABLE_CLUSTER` is fixed once a deployment has started.

## Setting it up

You need a private network between the hosts (WireGuard will do) and a
directory every node mounts, such as NFS or CephFS, writable by uid 9000. Open
4370, 5347, 5348, 5350-5354 and 5432 between the nodes **only**: the traffic
between nodes is not encrypted. TLS for it is possible through `ERL_OPTIONS`
(`-proto_dist inet_tls`), is yours to set up, and was not tried.

**The first host**, private address 10.0.0.1:

```sh
make env DOMAIN=chat.example IP=203.0.113.7 ENABLE_CLUSTER=yes CLUSTER_NODE=10.0.0.1 UPLOAD_DIR=/srv/uploads \
    CLUSTER_NODES="10.0.0.1 10.0.0.2"       # every node's private address, for MUX and the gateways
# the certificate goes into state/chat.example/certs/
make up DOMAIN=chat.example
```

**Copy its state directory to each other host.** Some files belong to the
containers' users, so a plain `scp` fails. From the repository's directory:

```sh
# rootless Podman (tried between two directories of one machine, not over ssh)
podman unshare tar --numeric-owner -C state --exclude chat.example/sso -cf - chat.example |
    ssh HOST2 'cd anotherim-server && mkdir -p state && podman unshare tar --numeric-owner -C state -xpf -'
# Docker, or as root (not tried): you need the same numeric uid on both hosts
sudo tar --numeric-owner -C state --exclude chat.example/sso -cf - chat.example |
    ssh HOST2 'cd anotherim-server && mkdir -p state && sudo tar --numeric-owner -C state -xpf -'
```

**On each other host**:

```sh
make env DOMAIN=chat.example IP=203.0.113.8 ENABLE_CLUSTER=yes CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 \
    SQL_HOST=10.0.0.1 UPLOAD_DIR=/srv/uploads
make up DOMAIN=chat.example
make status DOMAIN=chat.example       # every node; an error when one it knows is missing
make dns DOMAIN=chat.example IP=203.0.113.7 NODES="203.0.113.7 203.0.113.8"
```

- `IP` is each host's own public address. `NODES` are the public addresses,
  `CLUSTER_NODES` the private ones.
- With a PostgreSQL of your own, give `SQL_HOST` and `SQL_PASSWORD` on every
  host, and run `make pg-schema` once before the first start.
- `make dns` gives every node equal weight. A TCP balancer in front of 5222,
  5223 and 5443 works too.
- `upload.<domain>` may go to any node.

### The uploads in S3

`UPLOAD_STORE=s3` ([uploads.md](uploads.md#in-an-s3-store)) goes with a cluster and a store
outside it (`S3_ENDPOINT`). A program runs beside each node, and one of them at a time
looks after the store. **Every node needs it, or none**: one without it would refuse
people their files. To turn it on in a cluster that runs:

1. `make env` with `UPLOAD_STORE=s3` and the store's settings on **every** host.
2. `make down` on every host, then `make up` on each.

The program leaves `UPLOAD_DIR/.board`, the common quota's numbers, alone and gives out
nothing from there.

A host that has `UPLOAD_STORE=local` over a directory in use with S3 is stopped by `make
env` and `make up`. To go back, while no file is hollow yet, do the same two steps with
`UPLOAD_STORE=local`.

**`UPLOAD_DIR` is still needed**: it says which files there are and whose. It is
small now, about 8 KiB a file, plus the last hour's files. While it is away nobody
sends or gets a file, as without S3, and nothing is lost: a node that does not see
it deletes nothing. If it is lost, `make uploads-take` makes it again from the store.

On NFS use version 4.2 and no `nolock`. With an older one files are copied to the
store and stay whole in `UPLOAD_DIR` too; `make uploads-status` says so. We have run
three nodes on one host over one directory; NFS between hosts we have only read about.

## Daily work

| to | do |
|---|---|
| see the cluster | `make status`, on each host after any trouble with the network |
| take this node out | `make leave`; `make up` brings it back |
| take out a host lost for good | on another host `make forget DOMAIN=... CLUSTER_NODE=<its private address>` |
| put a new host in its place, at the same address | an empty volume `database`, `make env ... CLUSTER_SEED=<a host that runs>`, `make up`; no `forget` |
| update | one host after the other |
| restore the database | `make down` on every other host first, then [update-backup.md](update-backup.md) on the one with PostgreSQL |
| move MUX and the gateways | there `make env ... ENABLE_CLUSTER_PARTS=no` and `make up`; copy the volumes `mux`, `tackygram` and `matrigram`, `state/<domain>/tackygram/` and `state/<domain>/sip/`; on the new host `ENABLE_CLUSTER_PARTS=yes CLUSTER_NODES="..."` and `make up`; change the records of `sfu.` and `matrix.` and open the ports |
| move mail | [deltagram.md](deltagram.md#in-a-cluster) |
| move Nextcloud | the same with `ENABLE_CLUSTER_PARTS`: copy the volumes `nextcloud`, `nextcloud-data` and `nextcloud-db`, `state/<domain>/nextcloud/` and `state/<domain>/s3/`, all after its `make down`; move your proxy and the record of `cloud.` |

**One sign-on** ([sso.md](sso.md)), seen on three nodes on one host with our own Keycloak; not
with Nextcloud or mail beside it in a cluster:

- *Turning it on.* First on the host with `ENABLE_CLUSTER_PARTS=yes`: `make env ...
  WITH_SSO=yes` and `make up`. Then copy `state/<domain>/secrets.env` to each
  other host, **not** `state/<domain>/sso/`: that has the key of everybody's password,
  and only the host that runs it needs it. There `make env ...
  WITH_SSO=yes` and `make up`. Until a host has done that, people can still
  register and change passwords through it. The records of `sso.` and `id.` name
  the host that runs it.
- *Moving it.* On the old host `make env ... ENABLE_CLUSTER_PARTS=no` and `make up`. Copy the
  volumes `sso` and `keycloak-db`, and `state/<domain>/sso/`. On the new one
  `ENABLE_CLUSTER_PARTS=yes CLUSTER_NODES="..."`, `make up` and the two sites of your TLS
  proxy. Then change the records of `sso.` and `id.`.
- When the node goes that it is connected to, it takes another by itself.
- *Hosts that have lost sight of each other.* Who is shut is shut at each node by
  itself, at once and again every five minutes for three hours, for a node that does
  not hear of it from the others lets people in by what it remembers, up to two
  hours. A node the connector cannot reach either goes on doing that; the
  connector's log names it. The same holds for an old password after a new one.
  Who is let in again is so at the node the connector is connected to, and at the
  others once they are healed ("Hosts that lose sight of each other" below).

**Never let MUX, a gateway, one sign-on or Nextcloud run on two hosts**: the messages would split
between them, and two Nextclouds write over each other's files. When their host died and you moved them, it still has the old
ones: give it `ENABLE_CLUSTER_PARTS=no` **before it gets its network back** (`make env ...
ENABLE_CLUSTER_PARTS=no`, `make up`). `make status` and `make check` say it when MUX
or a gateway runs twice; of Nextcloud they cannot see it.

"An empty volume `database`" is the node's own volume, `<project>_database`.
**It is not `postgres`, which holds all accounts and messages.**

- **The first host was lost.** Its replacement must be given `CLUSTER_SEED=` a host
  that runs. Without it the empty node starts a second server on the same
  database. With the bundled PostgreSQL `make env` refuses `CLUSTER_SEED=` there: take
  every host down, empty their `database` volumes, and start the first one
  first (not run at the same address).
- **A deployment that ran as `single`** becomes the first host with
  `CONVERTED=yes`, its uploads copied to `UPLOAD_DIR` and its `database` volume
  emptied.
- **A node is to run alone again**: first `make down` on every other host, for
  good, or there are two servers on one database. Then here `make down`, empty
  the `database` volume, `make env ... CLUSTER_SEED= ENABLE_CLUSTER_PARTS=yes CLUSTER_NODES=<this node's
  private address>` and `make up`. `CLUSTER_SEED=` has to be given empty: left out, the
  old one is kept.
  With the bundled PostgreSQL only the first host can. On another host bring the
  volumes of MUX and the gateways over first, as in the table.

**The first host's private address changes.** With the bundled PostgreSQL:

1. On every host `make down`, then empty the volume `database`.
2. On the first `make env ... CLUSTER_NODE=<new> CLUSTER_NODES="<new> ..." CONVERTED=yes`,
   without `CLUSTER_SEED`, and `make up`.
3. On each other `make env ... SQL_HOST=<new> CLUSTER_SEED=<new> CLUSTER_NODES="<new> ..."
   CONVERTED=yes` and `make up`.

With a PostgreSQL of your own the others may run on (not run). Take only the
first down, empty its `database` volume, then `make env ... CLUSTER_NODE=<new>
CLUSTER_SEED=<a host that runs> CLUSTER_NODES="<new> ..." ENABLE_CLUSTER_PARTS=yes` and `make up`. Without
`ENABLE_CLUSTER_PARTS=yes` MUX and the gateways would run nowhere.

## When a node goes

| | what people notice |
|---|---|
| stopped or replaced | nothing is lost. Its people are on another node after half a second; a room on it is silent up to 7 seconds; MUX and the Telegram gateway up to 33 seconds |
| killed, or it crashes | its people are elsewhere as fast. A message to them from another node is not lost: that node keeps it until it is dealt with, and gives it again, so that it may come twice. **What two people on the killed node were writing each other at that moment can be missing**, on a busy node also the last seconds before, though the sender was told "received". A message on its way into a room of that node arrives only if the app sends it again |
| the host vanishes (power, cable) | the others notice after about a minute, and what they sent to people on it meanwhile arrives then. What two people on that host were writing each other can be missing. Rooms that ran on it are silent for a minute and a quarter |
| the bundled PostgreSQL is away | nobody can log in, and who writes is disconnected; ten seconds after it is back all are in again |

Measured with three nodes under load, between people on different nodes: in six
stops 0 of 13,801 messages were missing, in ten kills 0 of 16,464. A host cut
off for good: 0 of 8,001, and the longest silence was 13 seconds.

A room on such a host is silent until the other nodes notice that it is gone,
and starts on one of them then: 75 seconds in the test, the same as before
2026.12-3. Of 1,239 messages written into it 80 were there only because the app
sent them again; one that does not would have lost them.

After a short break between two nodes that both live on, a message can come
twice too: the one that had handed it over gives it again. A node keeps up to
100,000 messages for others that have not dealt with them, for five minutes at
most. That bound counts messages, not their size: large ones for a node that
hangs can take much memory.

A message an app sends again may be there twice. `net_ticktime` in
`ejabberd.yml` (60 seconds) shortens the minute for a vanished host, on all
nodes at once and with all of them stopped. A short one takes a busy node for a
dead one.

**Hosts that lose sight of each other do not find each other again by
themselves.** A break of a few seconds without a lost connection does no harm;
one that is reset, or a minute and more without a packet, does. Each side then
serves alone, also when the network is well again: people on different sides
get each other's messages only from the history, a room open on both sides is
two rooms, and MUX and the gateways are there for one side alone. No side wins
and nothing is merged.

**What is written to a room in the seconds before anybody can know of the break
can be gone without an error.** In our test it was 20 messages of one writer, in
the first 13 seconds. The server had acknowledged them, but they did not come
back from the room as a message does that has arrived. An app that waits for
that can show them as not sent, or send them again. Chats between two people
lost none.

Each node looks for this every ten seconds. It then writes an error into its
log, `make status` and `make check` say `serves apart` and fail, and the
container counts as unhealthy (compose asks once a minute). So does a node that
has no route to its own domain. Nothing restarts it for that.

What to do: if one host alone says so, `make down` and `make up` there. If
several do, `make down` on all of them but one, and only then `make up` on
them. **The one that stays is the first host, if it has the bundled
PostgreSQL**: its `make down` stops the database, and nobody could sign in
anywhere. With a PostgreSQL of your own it is best the host that runs MUX and
the gateways. One after the other is not enough: a node that starts among nodes
that are apart takes one table from one of them and the next from another, and
says `serves apart` again. The tables that say who is where are then those of
the node that stayed. Accounts, messages, rosters, bookmarks and the settings
of rooms are in PostgreSQL and were never apart.

**Start a node only when the hosts reach each other again.** One that starts
while the others are out of reach waits for their tables and does not serve,
and it goes on waiting when they are back: `make status` says that ejabberd is
not running in that node. `make down` and `make up` there once more.

If the first host with the bundled PostgreSQL is itself the only one that says
so, restart ejabberd alone there: `docker compose --env-file
state/<domain>/compose.env restart ejabberd`.

## Sizes

For 100,000 connected people plan three nodes of 8 vCPU and 16 GB,
any two of which carry the load; `SQL_POOL=32`; PostgreSQL's `max_connections`
above the sum of the pools; `SERVER_NOFILE` 524288.

Not tried: separate machines and what the engine publishes there, UDP, a
firewall on the private ports, `ENABLE_SQL_TLS=yes`, `make pg-schema` over the host's
network, an upload directory on NFS or CephFS. Limits on guests and on key
requests count per node.
