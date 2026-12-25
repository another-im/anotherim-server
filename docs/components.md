# Adding a part or a server

For developers. A deployment is a server and the parts beside it. Each is a
directory with a description, which is data, and optional hooks, which are
shell functions. `env.sh`, `dns.sh`, `check.sh` and `show.sh` read them
through `frame.sh` and name none of them: adding a part or a server means
adding files, not editing those scripts or the Makefile.

    components/<name>/component    the description (required)
    components/<name>/env.sh       hooks for make env (optional)
    components/<name>/dns.sh       hooks for make dns and make check (optional)
    <server>/server                the description (required)
    <server>/env.sh                hooks for make env (required)
    <server>/dns.sh                make check's DNS query in the server's image (optional)

A description is `key=value` lines and `#` comments. It is read with sed
and never run, so a value is plain text: no quotes, no `$VARIABLES`. Some
keys may come more than once (`port=`, `name=`). `make show` prints what
the descriptions say; run it after adding one.

## A part: `components/<name>/component`

`<name>` is lower case with `_` for a break; it is the prefix of its hooks.

| key | | example (MUX) |
|---|---|---|
| `title` | what it is, in a few words, as messages say it | `the group rooms (MUX)` |
| `switch` | the variable that turns it on at `make env` (1 or 0) | `MUX` |
| `order` | a number: where its compose files, lines and messages come among the parts' (default 50) | `30` |
| `between` | for a gateway: the two protocols it stands between | `xmpp telegram` |
| `serves` | the protocol it brings to the deployment: a word of `PROTOCOLS` | `matrix` |
| `serves_note` | one line saying what one gets with that word today, and what not | |
| `needs` | what it needs of the server: words the server's `has=` must contain | `component` |
| `uses` | what it uses when the server has it and does without otherwise | `anonymous` |
| `servers`, `servers_why` | for a part that is inside one server: that server's name, and the reason in a line | `ejabberd` |
| `image` | the variable that names its image; written into `compose.env` | `MUX_IMAGE` |
| `image_default` | the image under `REGISTRY` when none is given and the deployment names none. A name with its registry is somebody else's image, taken as it is, by digest | `mux:0.4.0-rc2` |
| `once` | `1`: it has no `secret` and still runs once in a cluster, on the host with `PARTS_HERE=1` | `1` (ntfy) |
| `image_rooms`, `image_rooms_note` | that default when the part is the rooms' service (`ROOMS=<name>`), and a few words `make env` says of it | `mux:0.4.0-rc2`, `a pre-release of MUX` |
| `secret` | `MACRO LETTER NAME`: a component secret made once in `secrets.env` as ejabberd's hosts map `MACRO` for `NAME.<domain>`, beginning with `LETTER`; the hooks get it as `$secret_NAME` | `MUX_COMPONENT m mux` |
| `component_port` | the port of its own listener on the server (a server with one port for all says so itself) | `5348` |
| `compose_<server>` | its compose file with that server; no such line means it does not go with that server yet | `compose.mux.yaml` |
| `no_<server>` | why it has no compose file for a server that has all it needs, in a line; without it the refusal says there is none yet | |
| `compose_<server>_acme` | one more file with `CERTS=acme` | `compose.mux-acme.yaml` |
| `compose_<server>_cluster` | its file with `MODE=cluster`, in place of `compose_<server>`: the service, named as the part's directory, on a network of its own and connecting to `nodes` (`state/<domain>/compose.nodes.yaml` gives it the address of every node). A part with a `secret` runs once, on the host with `PARTS_HERE=1` | `compose.mux-cluster.yaml` |
| `name` | `LABEL federated NOTE` or `LABEL host NOTE`, once per name: `LABEL.<domain>` gets A and AAAA in `make dns`; `federated` also the servers' SRV record, and the certificate must name it | `mux federated the group rooms ...` |
| `port` | `PORT/udp NOTE` or `PORT/tcp NOTE`, once per published port or range; instead of a number, the name of a `compose.env` variable that holds it. Two parts on one port are refused; `make check` tries the TCP ones | `3479/udp the group rooms' TURN` |
| `rooms_as`, `rooms_note` | the part can be the rooms' service in place of the server's own (`ROOMS=<name>`): the label it then goes by (`conference`), and a line `make env` says when it is chosen. Its own name is then not used: its secret's map, its env, the zone and the certificate's names follow (`rooms_label`, `part_names` in frame.sh) | `conference` |
| `rooms_many` | it can be the rooms of several domains, an instance each (its hooks make them); without it `ROOMS=<name>` beside `MORE_DOMAINS` is refused | `1` |
| `said` | how the operator asks for it, when that is not `SWITCH=1`: its switch is then an inner one, set by the setting named (`push_setting` in frame.sh) | `PUSH_SERVICE=fpush` |
| `default`, `without` | `default=1`: on unless its switch is 0; its service is in the servers' own compose files, and `without` is the one compose file that leaves it out | `1`, `compose.no-apushd.yaml` (apushd) |
| `secret_on` | the map and secret are made when the part is first on, not for every deployment (a part added later: existing deployments get no new line) | `1` (matrigram) |
| `guests` | `LABEL`: its guests log in anonymously and may write to `LABEL.<domain>` (ejabberd then takes anonymous logins) | `mux` |
| `settings` | a line added to the server's `settings.env` while it is on (ejabberd) | |
| `signs_in` | the service of the part that asks the server about everybody's passwords, from its one address, and bounds the guessing by the visitors' own: Openfire's limit on failed logins leaves it alone (`SIGN_IN_HOSTS`; ejabberd exempts private addresses, Prosody has no limit) | |
| `federation`, `peers` | for a part that federates in its own protocol: what it can do of on/off/list, and who with | `on` |
| `domains`, `domains_note` | with `MORE_DOMAINS`: `one` (the default: `make env` says that the part serves the first domain alone, with the note) or `all` | |
| `zone` | `given`: its records are added to `make dns` only when its switch is given there | |
| `planned` | the part does not exist yet: the reason, in a line. See below | |
| `withdrawn`, `unless` | the part exists but is not to be had: the reason, in a line. Asking for it is refused; a deployment that has it loses it at its next `make env` and is told so, and what it kept stays. `unless` names a variable that, set to 1, lets it through (a test rig's) | |

A gateway says what it depends on as data: `between=xmpp telegram`,
`needs=component privilege`. The frame compares `needs` with the server's
`has`; a part is refused with the reason and the servers that can carry it,
both computed from the descriptions:

    make env: SERVER=prosody has no DELTAGRAM=1: the Delta Chat gateway needs privileged access (XEP-0356), which prosody has not (...). SERVER=ejabberd does.

### Its hooks: `components/<name>/env.sh`

Shell functions, each optional, run by `env.sh` for a part that is on
(`<name>_secrets` for every part). They see the frame's variables
(`DOMAIN`, `IP`, `state`, `SERVER`, `CERTS`, `ENGINE`, `IMAGE`, `public`,
`federation`, `secret_<NAME>`) and its functions (`die`, `keep`, `pick`,
`saved`, `sget`, `cget`, `is_on`, `taken`, `rand`). Prefix your own
variables; there is no `local` in POSIX sh.

| hook | when | may |
|---|---|---|
| `<name>_check` | before anything is written | read its settings (`keep FILE NAME DEFAULT`), `die` on a bad one. Must not write. |
| `<name>_secrets` | after the common secrets, on or off | add a line to `secrets.env` once |
| `<name>_compose` | while `compose.env` is written | print its lines (`NAME=value`) |
| `<name>_files` | while compose's files are listed | print compose files beside the description's, a name a line (MUX: the file it writes for the other domains' instances) |
| `<name>_write` | last | write `state/<domain>/<name>/`, make keys once, print one summary line to stderr |

`components/<name>/dns.sh` may define `<name>_zone` (print zone lines for
`make dns`, as `components/deltagram/dns.sh` does for mail) and
`<name>_check_dns` (lines for `make check`, with `say ok|WRONG|-- WHAT
DETAIL`, `ask TYPE NAME`, `fetch HOST PATH`). A check asks
DNS and the deployment's own names only; for an outside service it prints
the address.

### Worked example: a new gateway

Say a gateway `bridge.<domain>` with an image, a component secret and one
public port:

    components/bridge/component
        title=the Example gateway
        switch=BRIDGE
        order=35
        between=xmpp example
        needs=component
        image=BRIDGE_IMAGE
        image_default=bridge:1.0
        secret=BRIDGE_COMPONENT b bridge
        compose_ejabberd=components/bridge/compose.yaml
        port=5555/tcp the Example gateway's API
    components/bridge/compose.yaml      its service; it reaches the server at `ejabberd`
    components/bridge/env.sh            bridge_write: state/<domain>/bridge/env with $secret_bridge

`make env ... BRIDGE=1` then adds its file to `COMPOSE_FILE` and
`BRIDGE_IMAGE` to `compose.env`; `make env BRIDGE=0` takes them out; `make
show` lists it; `make check` tries port 5555. The server must also accept
the component: for ejabberd a listener and its hosts map macro in
`ejabberd/ejabberd.yml`, for Prosody a `Component` in `prosody.cfg.lua`.
That part is the server's configuration and is not generated. ejabberd's and
Prosody's component ports are 5347 apushd, 5348 MUX, 5350 tackygram, 5351
deltagram, 5352 matrigram, each with its own secret. On ejabberd give a part a
listener of its own: a listener lets a component send from any name in its map.
Openfire has one port for all, 5347.

A compose file's paths are relative to the repository's root, where
`compose.yaml` is, wherever the file itself lies. The parts that exist keep
their files at the root (`compose.tackygram.yaml`, ...); a new one may keep
its own in its directory.

### A part that is planned

A part that does not exist yet has a description with `title`, `switch`,
`order`, `serves` and `planned=<why, and what exists today>`, nothing else
(`components/synapse`, `components/mailhost`). Asking for it is refused in
one line, `PROTOCOLS` passes it over for a part that exists, and `make
show` lists it as not available yet. When it is built, `planned` goes and
the other keys come; nothing in the frame changes. The README does not
list a planned part among the features.

### Fixed and free

A choice that decides where data lies or who an address is, is fixed once
the deployment has started (docs/settings.md). The frame's own
are in the file `choices` at the root; a part or a server names its own in
its description, one line each:

```
fixed=NAME FILE HOW DEFAULT WHAT | PROCEDURE
```

`NAME` is the setting, `FILE` the file of `state/<domain>/` that keeps it,
`HOW` is `value` (another value is a change) or `list` (taking a word out
is; adding one is free), `DEFAULT` what it is when the file has no line
(`-` for nothing), `WHAT` what would be left behind and `PROCEDURE` how
it is moved, or that there is no procedure yet. `make env` compares what
is given with what is kept, after every other check and before it writes,
only on a deployment that has started (`state/<domain>/unstarted` is
there from the first `make env` until the first `make up`), and
`CONVERTED=1` lets the change through. MUX's line:

```
fixed=ROOMS_DOMAINS compose.env list @DOMAINS the rooms of %s would be left behind in their MUX's store, which would not be run any more | the rooms' conversion is written, not released yet
```

Everything a part does not name stays free: turning it on and off (its
data is its own and stays), its image, its ports.

## A server: `<server>/server`

| key | | example (Prosody) |
|---|---|---|
| `title` | its name as messages say it | `Prosody` |
| `protocol` | the protocol it speaks: the deployment's own | `xmpp` |
| `has` | what it offers the parts: `component` (XEP-0114), `privilege` (XEP-0356), `anonymous` (anonymous logins), `cluster` | `component` |
| `federation` | what it can do of `FEDERATION`: words of `on off list` | `on off` |
| `rooms`, `rooms_why` | what can serve its rooms: `muc` (its own) and the parts it can have in their place; the reason when a part is not among them | `muc mux` |
| `compose`, `compose_postgres`, `compose_acme`, `compose_cluster`, `compose_cluster_postgres` | its compose files: always, with the bundled PostgreSQL, with `CERTS=acme`, with `MODE=cluster` | `compose.prosody.yaml` |
| `knows` | `SETTING FILE WORD`: the image knows `SETTING` when its `FILE` has `WORD`. `make up` asks the image for every such setting the deployment has in `compose.env` or `settings.env` and does not start one that lacks it (`up.sh`) | `FEDERATION /etc/prosody/prosody.cfg.lua ENV_FEDERATION` |
| `domains`, `domains_why` | `many` when it can have more domains beside the first (`MORE_DOMAINS`), else `one` and the reason | `one` |
| `upload_path` | the path of its uploads under `https://upload.<domain>/` | `files` |
| `component_port` | if it has one port for every component | |
| `note` | a few words `make show` says beside its name | `built from Openfire's main branch` (Openfire) |
| `port` | as a part's | `5222/tcp clients, STARTTLS` |

Its hooks in `<server>/env.sh`: `<server>_check` (refuse the settings it
has none of; nothing written yet), `<server>_settings` (write
`settings.env` and its other files; the secrets exist by then; read
`$federation`: `on`, `off` or domains separated by spaces) and, optional,
`<server>_compose` (lines for `compose.env`). The image is built from
`<server>/Dockerfile` by `make image SERVER=<server>`.

A list for `FEDERATION` means: both directions, each domain and its
subdomains, and the deployment's own names never asked about. A server
says `list` only when its image does all of that; `tests/federation.sh`
is the proof to run.

The deployment's server need not speak XMPP. The frame takes the protocol
from `protocol=` and compares the parts' `needs` with `has`; a server of
another protocol is the same kind of directory, and the parts that need an
XMPP component port are then refused by the data. Nothing of that kind
exists today.

## Proving it

    make test-compat      no image: state directories made by master's make env go on, byte for byte
    make test-check       no image: make check against a stand-in resolver
    make test-federation  live: FEDERATION on, a list, off, against two other servers

Add a case to `tests/compat.sh` for a new server (one `run` line with the
commit it came in), and a dry test like `tests/mux.sh` for a new part
(`make env`, `make dns`, `compose config`).

## Namespaces

another.im's own XMPP namespaces are `https://ns.another.im/<name>/<n>`, and
only these: every module and apushd read, advertise, answer and send them
alone. Each one stands in [out-of-standard.md](out-of-standard.md), and a change
that adds or retires one changes that page.
