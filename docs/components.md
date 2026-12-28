# Adding a part or a server

For developers. A deployment is a server and the parts beside it. Each is a
directory with a description, which is data, and optional hooks, which are
shell functions. `scripts/env.sh`, `scripts/dns.sh`, `scripts/check.sh` and `scripts/show.sh` read them
through `scripts/frame.sh` and name none of them: adding a part or a server means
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
| `switch` | the variable that turns it on at `make env` (`yes` or `no`; 1 and 0 for the hooks and in `state/`) | `MUX` |
| `yesno` | the part's other settings that are yes or no, in a line: the frame makes 1 and 0 of what is given | `ENABLE_ROOMS_BY_JOIN` |
| `values` | for a part that can be on in more than one way: the words its switch takes, first the one for off. The hooks find the word in the switch's variable, and `<name>_compose` prints it into `compose.env` | `local keycloak oidc` (sso) |
| `order` | a number: where its compose files, lines and messages come among the parts' (default 50) | `30` |
| `between` | for a gateway: the two protocols it stands between | `xmpp telegram` |
| `serves` | the protocol it brings to the deployment, for `make show` | `matrix` |
| `serves_note` | one line saying what one gets with that word today, and what not | |
| `show` | `NAME WHAT`: a line of `compose.env` that `make show` prints with the part | `WITH_WEBMAIL web mail` |
| `needs` | what it needs of the server: words the server's `has=` must contain | `component` |
| `uses` | what it uses when the server has it and does without otherwise | `anonymous` |
| `stores` | the part keeps files in S3: its bucket's name, three small letters or more. The store comes with it, [RustFS](store.md) or the operator's; its hooks and compose file read `state/<domain>/s3/<bucket>.env` (`S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET`, `S3_KEY`, `S3_SECRET`). `components/<name>/rustfs.yaml`, taken with RustFS alone, puts `rustfs` and the part on an internal network `s3-<bucket>` and lets the part wait for it. RustFS makes the bucket at every start when it is missing, so a part that must notice a lost store leaves a mark of its own in it | |
| `servers`, `servers_why` | for a part that is inside one server: that server's name, and the reason in a line | `ejabberd` |
| `image` | the variable that names its image; written into `compose.env` | `MUX_IMAGE` |
| `image_default` | the image under `REGISTRY` when none is given and the deployment names none. A name with its registry is somebody else's image, taken as it is, by digest | `mux:0.4-rc5` |
| `image_more` | one more image the part needs, once per image: `VARIABLE DEFAULT [SWITCH]`; with `SWITCH` only when that setting of the part's is 1. Taken, kept and shown as `image` is | `WEBMAIL_IMAGE deltagram-webmail:0.1-rc5 WITH_WEBMAIL` |
| `image_has` | `FILE WORD WHY`: `make up` refuses an image whose `FILE` has no `WORD`, being `WHY` | |
| `takes` | another part's name: while this one is on, it does what that part's `port=` and `name=` lines are for, and has its own; that part's are left out of `make dns`, `make check` and the look for a port asked for twice | `mux` (livekit) |
| `once` | `1`: it has no `secret` and still runs once in a cluster, on the host with `ENABLE_CLUSTER_PARTS=yes` | `1` (ntfy) |
| `image_note` | with `rooms_as`: a few words `make env` says of that default | `a pre-release of MUX` |
| `secret` | `MACRO LETTER NAME`: a component secret made once in `secrets.env` as ejabberd's hosts map `MACRO` for `NAME.<domain>`, beginning with `LETTER`; the hooks get it as `$secret_NAME` | `MUX_COMPONENT m mux` |
| `component_port` | the port of its own listener on the server (a server with one port for all says so itself) | `5348` |
| `compose_<server>` | its compose file with that server, or several with `:` between, each laid over the one before; no such line means it does not go with that server yet | `compose/mux.yaml` |
| `no_<server>` | why it has no compose file for a server that has all it needs, in a line; without it the refusal says there is none yet | |
| `compose_<server>_acme` | one more file with `TLS_CERTS=acme` | `compose/mux-acme.yaml` |
| `compose_<server>_cluster` | its file with `ENABLE_CLUSTER=yes`, in place of `compose_<server>`: the service, named as the part's directory, on a network of its own and connecting to `nodes` (`state/<domain>/compose.nodes.yaml` gives it the address of every node). A part with a `secret` runs once, on the host with `ENABLE_CLUSTER_PARTS=yes` | `compose/mux-cluster.yaml` |
| `server_<server>` | a compose file with what the server's own service needs for it (a directory mounted), taken on every host of a cluster, also where the part does not run; `server_<server>_cluster`: one more there | `components/nextcloud/ejabberd.yaml` |
| `nodes_to` | the services that connect to `nodes`, when it is not the one named as the part | `nextcloud-signin` |
| `nodes` | `SERVICE [others]`: a further service of the part that gets the nodes' addresses as `nodes`; with `others` without this host's own | `mailhost others` |
| `cluster_name` | the part's name under the domain in a cluster, where it runs on one host; the certificate must have it | `mail` |
| `name` | `LABEL federated NOTE` or `LABEL host NOTE`, once per name: `LABEL.<domain>` gets A and AAAA in `make dns`; `federated` also the servers' SRV record, and the certificate must name it | `sfu host the voice signalling ...` |
| `port` | `PORT/udp NOTE` or `PORT/tcp NOTE`, once per published port or range; instead of a number, the name of a `compose.env` variable that holds it. Two parts on one port are refused; `make check` tries the TCP ones | `3479/udp the group rooms' TURN` |
| `rooms_as`, `rooms_note` | the part can be the rooms' service in place of the server's own when it is on: the label it then goes by (`conference`), and a line `make env` says when it is chosen. It is never beside the server's own | `conference` |
| `rooms_many` | it can be the rooms of several domains, an instance each (its hooks make them); without it the part beside several `DOMAINS` is refused | `1` |
| `only` | settings that say more of the part and are refused without it | `SSO_PROVIDER` |
| `said` | how the operator asks for it, when that is not `SWITCH=1`: its switch is then an inner one, set by the setting named (`push_setting` in scripts/frame.sh) | `PUSH_SERVICE=fpush`, `UPLOAD_STORE=s3` |
| `new` | `1`: on in a new deployment unless its switch is `no`. A deployment that is there keeps what it has | `1` (web) |
| `later` | `1`: it waits for something the operator sets up, and nothing else suffers until then. `make check` says `--`, not WRONG, of its missing names; `make setup` does not stop for them and names it at the end by its `<name>_show` | `1` (web) |
| `default`, `without` | `default=1`: on unless its switch is `no`; its service is in the servers' own compose files, and `without` is the one compose file that leaves it out | `1`, `compose/no-apushd.yaml` (apushd) |
| `secret_on` | the map and secret are made when the part is first on, not for every deployment (a part added later: existing deployments get no new line) | `1` (matrigram) |
| `guests` | 1: its rooms take guests, who log in anonymously (the server then takes anonymous logins) | `1` |
| `accounts` | the label of the page where people get their accounts, for a part that makes them: while it is on `REGISTRATION` is `closed`, nobody invites, and another `REGISTRATION` is refused | `sso` |
| `settings` | a line added to the server's `settings.env` while it is on (ejabberd) | |
| `signs_in` | the service of the part that asks the server about everybody's passwords, from its one address, and bounds the guessing by the visitors' own: Openfire's limit on failed logins leaves it alone (`SIGN_IN_HOSTS`; ejabberd exempts private addresses, Prosody has no limit) | `mailhost`, `nextcloud-signin` |
| `federation`, `peers` | for a part that federates in its own protocol: what it can do of on/off/list, and who with | `on` |
| `domains`, `domains_note` | with several `DOMAINS`: `one` (the default: `make env` says that the part serves the first domain alone, with the note) or `all` | |
| `zone` | `given`: its records are added to `make dns` only when its switch is given there | |
| `planned` | the part does not exist yet: the reason, in a line. See below | |
| `withdrawn`, `unless` | the part exists but is not to be had: the reason, in a line. Asking for it is refused; a deployment that has it loses it at its next `make env` and is told so, and what it kept stays. `unless` names a variable that, set to 1, lets it through (a test rig's) | |

A gateway says what it depends on as data: `between=xmpp telegram`,
`needs=component privilege`. The frame compares `needs` with the server's
`has`; a part is refused with the reason and the servers that can carry it,
both computed from the descriptions:

    make env: SERVER=<server> has no WITH_MAIL=yes: the mail side needs privileged access (XEP-0356), which <server> has not. SERVER=ejabberd does.

### Its hooks: `components/<name>/env.sh`

Shell functions, each optional, run by `scripts/env.sh` for a part that is on
(`<name>_secrets` for every part). They see the frame's variables
(`DOMAIN`, `IP`, `state`, `SERVER`, `TLS_CERTS`, `ENGINE`, `IMAGE`, `public`,
`federation`, `secret_<NAME>`) and its functions (`die`, `keep`, `pick`,
`saved`, `sget`, `cget`, `is_on`, `taken`, `rand`). Prefix your own
variables; there is no `local` in POSIX sh.

| hook | when | may |
|---|---|---|
| `<name>_image` | before the image is chosen | set its `image` variable, for a part that must leave the image the deployment names |
| `<name>_check` | before anything is written; `<name>_check_last` is the same when the registration and the quotas are settled | read its settings (`keep FILE NAME DEFAULT`), `die` on a bad one. Must not write. |
| `<name>_off` | in `<name>_check`'s place, for a part that is off, turned off now or never on | `die` when that cannot be (`UPLOAD_STORE=local` once files are in S3 alone) |
| `<name>_up` | in `make up`, before anything is started, on or off (`was_on` tells) | `die`: nothing is started |
| `<name>_secrets` | after the common secrets, on or off | add a line to `secrets.env` once |
| `<name>_compose` | while `compose.env` is written | print its lines (`NAME=value`) |
| `<name>_files` | while compose's files are listed | print compose files beside the description's, a name a line (MUX: the file it writes for the other domains' instances) |
| `<name>_show` | `make show DOMAIN=` | print one line about the part's settings, no secret. It has `saved`, `cget` and `$state` alone |
| `<name>_write` | last | write `state/<domain>/<name>/`, make keys once, print one summary line to stderr |

`components/<name>/quota.sh` may define `<name>_quota ADDRESS JSON`, run by
`scripts/quota.sh` with the server's answer after a limit was set or taken back, for a
part whose own store the limit holds for.

`components/<name>/status.sh` defines `<name>_status COMPOSE...`, run by `scripts/status.sh` for `make status`: a line
about the part as it runs, beginning with `ok`, `WRONG` or `--`; it fails when it is `WRONG`.

`components/<name>/free.sh` defines `<name>_ties` (a line: what goes) and `<name>_free ADDRESS`, run by
`scripts/free-name.sh` before the name of a deleted account is free: a part that keeps anything by a person's
address needs it. It fails when something is left, and does nothing when there was nothing.

`components/<name>/up.sh` may define `<name>_up`, run by `make up`, when the part is on and runs on this host, before any
container is touched: `die` stops it there (`components/deltagram/up.sh`).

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
deltagram, 5352 matrigram, 5353 the telephone (sip), 5354 sso, each with its own secret. On ejabberd give a part a
listener of its own: a listener lets a component send from any name in its map.
Openfire has one port for all, 5347.

A compose file's paths are relative to the repository's root, wherever the
file itself lies: compose takes them from the directory of the first file, which is
always `compose.yaml` and has no container. Not `extends`: what a file is taken from
that way has its paths from its own directory. Most parts have their files in
`compose/` (`compose/tackygram.yaml`, ...); a new one may keep its own in its directory.

### A part that is planned

A part that does not exist yet has a description with `title`, `switch`,
`order`, `serves` and `planned=<why, and what exists today>`, nothing else
(`components/synapse`, `components/mailhost`). Asking for it is refused in
one line, and `make
show` lists it as not available yet. When it is built, `planned` goes and
the other keys come; nothing in the frame changes. The README does not
list a planned part among the features.

### Fixed and free

A choice that decides where data lies or who an address is, is fixed once
the deployment has started (docs/settings.md). The frame's own
are in the file `scripts/choices`; a part or a server names its own in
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
`CONVERTED=yes` lets the change through. MUX's line:

```
fixed=ROOMS_DOMAINS compose.env list @DOMAINS the rooms of %s would be left behind in their MUX's store, which would not be run any more | nothing moves a room from one service to the other
```

Everything a part does not name stays free: turning it on and off (its
data is its own and stays), its image, its ports.

## A server: `<server>/server`

| key | | example (Prosody) |
|---|---|---|
| `title` | its name as messages say it | `Prosody` |
| `protocol` | the protocol it speaks: the deployment's own | `xmpp` |
| `has` | what it offers the parts: `component` (XEP-0114), `privilege` (XEP-0356), `anonymous` (anonymous logins), `cluster` | `component` |
| `federation` | what it can do of federation: words of `on off list`, with `ENABLE_FEDERATION` and `FEDERATION_DOMAINS` | `on off` |
| `rooms`, `rooms_why` | what can serve its rooms: `muc` (its own) and the parts it can have in their place; the reason when a part is not among them | `muc mux` |
| `compose`, `compose_postgres`, `compose_acme`, `compose_cluster`, `compose_cluster_postgres` | its compose files: always, with the bundled PostgreSQL, with `TLS_CERTS=acme`, with `ENABLE_CLUSTER=yes` | `compose.yaml:compose/prosody.yaml` |
| `knows` | `SETTING FILE WORD`: the image knows `SETTING` when its `FILE` has `WORD`. `make up` asks the image for every such setting the deployment has in `compose.env` or `settings.env` and does not start one that lacks it (`scripts/up.sh`) | `ENABLE_FEDERATION /etc/prosody/prosody.cfg.lua ENV_FEDERATION` |
| `domains`, `domains_why` | `many` when it can have more domains beside the first (`DOMAINS`), else `one` and the reason | `one` |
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

A list (`FEDERATION_DOMAINS`) means: both directions, each domain and its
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
    make test-federation  live: federation on, a list, off, against two other servers

Add a case to `tests/compat.sh` for a new server (one `run` line with the
commit it came in), and a dry test like `tests/mux.sh` for a new part
(`make env`, `make dns`, `compose config`).

## Namespaces

another.im's own XMPP namespaces are `https://ns.another.im/<name>/<n>`, and
only these: every module and apushd read, advertise, answer and send them
alone. Each one stands in [out-of-standard.md](out-of-standard.md), and a change
that adds or retires one changes that page.
