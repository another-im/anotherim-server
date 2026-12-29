# Tests

```sh
make test                                             # the modules' unit tests, in the image's build
make test-ejabberd SETTINGS="WITH_MUX=yes WITH_TELEGRAM=yes"   # a deployment with these settings, used as a person uses it
```

Everything runs in containers. The live tests make deployments and take them
down again; most build the image first. `IMAGE=`, `APUSHD_IMAGE=`, `MUX_IMAGE=`
and `TACKYGRAM_IMAGE=` name other images; the parts' images must be on the
machine. `KEEP=1` leaves most rigs running. A test ends at once, and touches
nothing, when a deployment of its name is there already: a second run at the
same time needs `LANE=<a word>` and a tree of its own. Each script in `tests/`
says at its head what it checks and what else it takes. A test ends with 0 when
every check holds.

## With Docker

`ENGINE=docker` on `make`, or before a script, runs a test on Docker. The machine
needs no Docker of its own for that:

```sh
tests/docker.sh run tests/switch.sh prosody     # any test, in a virtual machine with Docker
tests/docker.sh operator ejabberd               # README's commands there, every port open, a restart, backup and restore
```

It takes Podman, `/dev/kvm`, about 10 GB of disk (`DOCKER_RIG=` says where) and
no root. The first run makes the machine: Debian 13 with Docker's own packages.
The head of `tests/docker.sh` says the rest.

## Without an image, in seconds to a minute

| `make` | tests |
|---|---|
| `tests/out-of-standard.sh` (script; also in `test-component`) | every name of ours in the code stands in [out-of-standard.md](out-of-standard.md) |
| `tests/upstream.sh` (script; also in `test-component`) | every patch and every pinned version stands in [upstream.md](upstream.md) |
| `test-component`, `test-compat` | the frame of `make env`, and `make setup` up to where a server is needed; state directories of older trees |
| `test-debian` | the tests that need no container, on a bare Debian: dash as `/bin/sh`, mawk, and nothing but git, make and openssl |
| `test-tools` | what the scripts call of the host is what [install.md](install.md#what-the-host-needs) names, and one that is missing is said before anything is done |
| `test-old-names` | every old name of a setting says and does what the new one does, in `make env`, `setup`, the import and `dns` |
| `test-offered` | the servers this release has; a deployment on another is refused and left as it is; what a plain `make env` starts |
| `test-setup [ADMIN_USERNAME=admin]` | live: `make setup` from nothing to its end, broken off twice on the way, and the administrator it makes |
| `test-check` | `make check` |
| `test-rustfs` | the S3 store of the parts: each key opens its own bucket alone; `DRY=1` needs no image |
| `test-domains`, `test-rooms` | `DOMAINS`, `WITH_MUX`; `LIVE=1` runs them for real |
| `test-mux`, `test-ntfy`, `test-deltagram` | what `make env` writes and refuses for these parts |

## A whole deployment

| `make` | tests |
|---|---|
| `test-ejabberd [SETTINGS=]`, `test-prosody`, `test-openfire` | one person's day on each server; about 6 minutes. `SETTINGS="WITH_MUX=yes WITH_TELEGRAM=yes"`: with those parts |
| `nextcloud-image`, `test-nextcloud [SERVER=] [SHORT=1]` | Nextcloud and its store: sign-in, quotas, links, backup and restore; `DRY=1` needs no image |
| `test-nextcloud-web [SERVER=]` | the same without the internet, behind the nginx of its page, in a real browser |
| `test-nextcloud-uploads [SERVER=] S3UPLOADS_IMAGE=` | the chat's files and Nextcloud's in one store: neither sees the other's, each is restored alone |
| `test-nextcloud-cluster` | Nextcloud beside three ejabberd nodes: the one it asks killed, all of them away |
| `test-sip [SERVER=]` | telephone calls both ways with sound, against an Asterisk that plays the operator; needs libtacky's built client (`LIBTACKY=`) |
| `test-sip-cluster` | the same beside three nodes: the node the gateway is at killed in two calls, and one that vanishes |
| `test-mail [SERVER=]` | the mail side beside a second mail server with a real Delta Chat, on a closed network; the backup and restore of [update-backup.md](update-backup.md) by its lines |
| `test-switch [SERVER=]` | parts turned on and off, with data in it |
| `test-sso [SERVER=] [WITH=ldap\|dex]` | one sign-on with our own Keycloak, with people from an OpenLDAP, with a Dex as the company's provider; every network closed. `test-sso-env`: its settings alone, dry |
| `test-sso-cluster` | one sign-on beside three nodes: a password on each, shutting on each, the connector's node killed and gone |
| `test-web [SERVER=] BROWSER_IMAGE=` | the web client in a real browser, two people, no internet |
| `test-alone [SERVER=]` | each container killed, all restarted in any order: everything is back by itself |
| `test-update [SERVER=] OLD_IMAGE= [OLD_TREE=]` | a running deployment takes a newer image, goes back and forward again. `OLD_TREE` is the tree of `OLD_IMAGE`'s release: 202612.2's commit unless given |
| `test-migrate SOURCES=` | made-up servers of other people, one or several, into one deployment: import, report, sign-in with the old passwords, talk between them, old links ([migrate.md](migrate.md)). The kinds of source: the top of `tests/migrate.sh` |
| `test-migrate-page` | the steps of [migrate.md](migrate.md) by the page's own commands |
| `test-migrate-rooms` | where imported rooms are: read out of the dumps, in `make env`, DNS, the certificate and the entry point; no container |
| `test-migrate-undo` | an import that was broken off is taken back: only its own project, nothing when the project or the engine cannot be told, no database of your own; no container |
| `test-migrate-mnesia` | an ejabberd with thousands of entries in every table of Mnesia, stopped in order and killed: each table's count in the old server and here |
| `test-migrate-counts` | an ejabberd on PostgreSQL, also while it is written to, and a Prosody on files, SQLite and PostgreSQL: the old server's own count, and something taken out of each kind |
| `test-migrate-config`, `-hostile`, `-breaks`, `-size` | its parts: what a source's configuration says and is refused for; dumps made to harm; the database gone in the middle; a large archive's time and memory |
| `tests/move-package.sh` (script; on a Debian 13 machine to be thrown away) | the move from ProcessOne's ejabberd package to the image, by the commands of [move-from-package.md](move-from-package.md), and back |
| `test-federation [SERVER=prosody]` | federation on, a list, off, beside two other servers |
| `test-message-bounds [SERVER=]` | the limit on the size and structure of a message, beside another server |
| `test-acme` | `TLS_CERTS=acme` against a test authority |
| `test-captcha-image [SERVER=] [OLD_IMAGE=]` | `CAPTCHA_TYPE=image`: the form, right and wrong texts, used up, too late, sixty a minute, the page in a phone's browser, rooms; about 9 minutes |
| `test-captcha [SERVER=]` | the proof of work before a registration and a room, its web page in a browser, invitations; about 6 minutes |
| `test-registration [SERVER=]` | who may register: every way, whose address counts as your network, guests on and off. With Docker on a machine of its own: `tests/docker.sh run tests/registration.sh`; about 8 minutes |
| `OLD_IMAGE= IMAGE= tests/offline-copies.sh` | Prosody: what waits for somebody signed out is kept once and comes once, over the update from 202612.2 |
| `test-heir [SERVER=]` | an account deleted, its name given to somebody else, who finds nothing of it |
| `test-follow [SERVER=]` | following a room (MUC/Sub), over a restart too |
| `test-ejabberd-alone [STORAGE=] [MODULES=]` | each module of `ejabberd/modules` by itself, on ProcessOne's own image: ejabberd builds it, loads it, it does its work, is taken out and put back; with Mnesia, SQLite and PostgreSQL. `DRY=1`: their `.spec` files and READMEs alone |
| `test-prosody-alone [STORAGE=] [MODULES=]` | each module of `prosody/modules` by itself, on Prosody as prosody.im releases it: loads, does its work, unloads and reloads; on files, SQLite and PostgreSQL |
| `test-prosody-mux [WITH_MUX=no]`, `test-prosody-combos [PUSH=] [OURS=]` | Prosody with MUX as its rooms; by combination of modules |

The older images that `test-update` and `offline-copies.sh` begin with (`OLD_IMAGE=`):
they are not in the registry any more. Build one from its commit with `make image`:
202612.1 is `e51ab2411681`, 202612.2 `3dfc3f50813d`. On our build machine they
are kept by id: ejabberd's `bf0d58977ea8` (202612.1) and `29afeedfc385` (202612.2),
Prosody's `f850bfc94952` and `cc039a003e74`, Openfire's `fb2ff27fa459` and
`0b6d31577e03`.

## One subject on ejabberd

| `make` | tests |
|---|---|
| `test-login`, `test-fail2ban [WAIT=0]`, `test-admin-name`, `test-admin-api` | logins, the limit on failed ones, reserved names, the admin API |
| `test-guests`, `test-tombstones`, `test-client-access`, `test-account-quota` | our modules |
| `test-upload-quota [SERVER=] [SLOW=1]` | the quota of files, an account's own limits by `scripts/quota.sh`; `SLOW=1`: also an upload of eleven minutes |
| `test-upload-quota-cluster` | that quota on two nodes |
| `test-quota-words [SERVER=]` | a person is told once when 80 and 95 per cent of the space for messages are used |
| `test-db-away [SERVER=]` | PostgreSQL away for a while: what a login is told then, that nobody is shut out for it, that who does nothing stays signed in, and that Prosody runs on |
| `test-stop` | ejabberd stopped under load: in its time, and nothing it had taken is lost, nor what waits for phones that are away |
| `test-offline`, `test-ping`, `test-probe` | offline messages, silent clients, does an account exist |
| `test-tls-sync` | the parts' copy of the certificate |
| `test-archive-partition` | the archive's partitions |
| `test-load [CLIENTS= RATE= DURATION=]` | a small load |
| `test-megolm` | Megolm channels in MUX, with libtacky's device: the keys from device to device, and to one that is off. Needs libtacky from after 1.5.0-rc2 (`TACKY_SRC`): up to there a second device now and then misses the keys of what was said before it, with any server |

## Push

| `make` | tests |
|---|---|
| `test-livekit [SERVER=]` | `WITH_LIVEKIT=yes`: LiveKit apart from MUX, strangers, its TURN, a new certificate during a call, a network without the internet; with `TACKY_SRC` two people hear and see each other |
| `test-push-ntfy [SERVER=]` | `WITH_NTFY=yes`: a message and a call to a stand-in for the ntfy app, strangers, limits, a network without the internet |
| `test-push`, `test-push-dead` | a push end to end; phones gone quiet, apushd away |
| `test-push-ways`, `test-push-mux` | every kind of registration; MUX's rooms |
| `test-uploads-s3 [SERVER=]` | `UPLOAD_STORE=s3` on each server: old files stay, new ones go, the store away, backup and restore, the volume lost, the store lost. `tests/uploads-s3-cluster.sh`: three nodes, one of them killed. `tests/uploads-s3-take.sh`: a bucket another program filled, in a Garage behind TLS, taken over without a gap |
| `test-push-fpush [SERVER=] [WAY=instead\|foreign]` | `PUSH_SERVICE=fpush`, and the ways there and back; a client whose push service is on another server; on each server |

## A cluster

| `make` | tests |
|---|---|
| `test-cluster`, `test-cluster-hosts` | three nodes; three simulated hosts |
| `test-cluster-frozen` | a message on its way to somebody whose node is killed |
| `tests/matrigram.sh`, `tests/cluster-matrigram.sh` (scripts) | the Matrix gateway beside a real Synapse: a deployment on one host; three nodes, its node killed and stopped |
| `tests/gateway-says.sh` (script) | what a gateway sends in somebody's name, a text, a file, a read mark, a reaction: on both their devices and in the archive; on each server |
| `tests/token-second.sh` (script) | a login token given within the second of a password change, before and after it, or of signing up; on each server |
| `tests/delete-account.sh` (script) | deleting an account, on ejabberd or Prosody; `tests/delete-account-openfire.sh`: on Openfire |
| `tests/devicepush.sh` (script) | Openfire's push plugin alone, on the released Openfire's own image, on each of its four databases |
| `tests/orderly-stop.sh` (script) | Openfire stopped while others write, over BOSH too: what it confirmed is in the archive |
| `tests/cluster-delete.sh` (script) | the same on two nodes |
| `tests/cluster-db-dead.sh` (script) | the host of the database gone without a word, for one node and for all three |
| `tests/cluster-parted.sh` (script) | a node cut off for a moment, 5 and 90 seconds |
| `tests/cluster-reunite.sh`, `tests/cluster-heal.sh` (scripts) | people write while nodes lose each other and join again; when they must not, and a node that starts alone |
| `tests/cluster-loss.sh`, `tests/cluster-roll.sh` (scripts) | a node lost while people write; 26.09 to 26.12, node by node |

What has passed on which server, and what was never run: [results.md](results.md).
