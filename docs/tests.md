# Tests

```sh
make test                                             # the modules' unit tests, in the image's build
make test-ejabberd SETTINGS="ROOMS=mux TACKYGRAM=1"   # a deployment with these settings, used as a person uses it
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
| `test-component`, `test-compat` | the frame of `make env`; state directories of older trees |
| `test-check` | `make check` |
| `test-domains`, `test-rooms` | `MORE_DOMAINS`, `ROOMS`; `LIVE=1` runs them for real |
| `test-mux`, `test-ntfy`, `test-deltagram` | what `make env` writes and refuses for these parts |

## A whole deployment

| `make` | tests |
|---|---|
| `test-ejabberd [SETTINGS=]`, `test-prosody`, `test-openfire` | one person's day on each server; about 6 minutes. `SETTINGS="ROOMS=mux TACKYGRAM=1"`: with those parts |
| `test-switch [SERVER=]` | parts turned on and off, with data in it |
| `test-web [SERVER=] BROWSER_IMAGE=` | the web client in a real browser, two people, no internet |
| `test-alone [SERVER=]` | each container killed, all restarted in any order: everything is back by itself |
| `test-update [SERVER=] OLD_IMAGE=` | a running deployment takes a newer image |
| `tests/move-package.sh` (script; on a Debian 13 machine to be thrown away) | the move from ProcessOne's ejabberd package to the image, by the commands of [move-from-package.md](move-from-package.md), and back |
| `test-federation [SERVER=prosody]` | `FEDERATION` on, a list, off, beside two other servers |
| `test-message-bounds [SERVER=]` | the limit on the size and structure of a message, beside another server |
| `test-acme` | `CERTS=acme` against a test authority |
| `test-captcha [SERVER=]` | the proof of work before a registration and a room, its web page in a browser, invitations; about 6 minutes |
| `test-prosody-mux [ROOMS=muc]`, `test-prosody-combos [PUSH=] [OURS=]` | Prosody with MUX as its rooms; by combination of modules |

## One subject on ejabberd

| `make` | tests |
|---|---|
| `test-login`, `test-fail2ban [WAIT=0]`, `test-admin-name`, `test-admin-api` | logins, the limit on failed ones, reserved names, the admin API |
| `test-guests`, `test-tombstones`, `test-client-access`, `test-account-quota` | our modules |
| `test-upload-quota [SERVER=] [SLOW=1]` | the quota of files, an account's own limits by `quota.sh`; `SLOW=1`: also an upload of eleven minutes |
| `test-upload-quota-cluster` | that quota on two nodes |
| `test-offline`, `test-ping`, `test-probe` | offline messages, silent clients, does an account exist |
| `test-tls-sync` | the parts' copy of the certificate |
| `test-archive-partition` | the archive's partitions |
| `test-load [CLIENTS= RATE= DURATION=]` | a small load |
| `test-megolm` | Megolm channels in MUX, with libtacky's device: the keys from device to device, and to one that is off |

## Push

| `make` | tests |
|---|---|
| `test-push-ntfy [SERVER=]` | `NTFY=1`: a message and a call to a stand-in for the ntfy app, strangers, limits, a network without the internet |
| `test-push`, `test-push-dead` | a push end to end; phones gone quiet, apushd away |
| `test-push-ways`, `test-push-mux` | every kind of registration; MUX's rooms |
| `test-push-fpush [SERVER=] [WAY=instead\|foreign]` | `PUSH_SERVICE=fpush`, and the ways there and back; a client whose push service is on another server; on each server |

## A cluster

| `make` | tests |
|---|---|
| `test-cluster`, `test-cluster-hosts` | three nodes; three simulated hosts |
| `tests/cluster-loss.sh`, `tests/cluster-roll.sh` (scripts) | a node lost while people write; 26.09 to 26.12, node by node |

What has passed on which server, and what was never run, is in the
[README](../README.md).
