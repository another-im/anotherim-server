# anotherim-server: ejabberd (upstream's release from source, with the
# patches it lacks; ejabberd/Dockerfile) with the organisation's modules,
# the push daemon beside it and, when wanted, the Telegram gateway, the Delta Chat
# gateway and the group rooms (MUX), run by compose
# (docker or podman). One image and one configuration everywhere; a
# deployment is its environment, which `make env` writes into
# state/<domain>/ (docs/settings.md).
#
# SERVER=prosody instead runs Prosody 13 with our mod_apush (prosody/,
# compose.prosody*.yaml; docs/servers.md: what it has and lacks).
# It is given at make env and kept there, and to make image and publish,
# which know no domain; every other target finds it in state/<domain>/.
# SERVER=openfire runs Openfire, built from its main branch (openfire/,
# compose.openfire*.yaml), by the same targets.
#
#   make image [SERVER=prosody|openfire]  the server's image (its eunit suites run in the build)
#   make publish                       push it to the registry (apushd's image is apushd's repository's)
#   make test                          the image's build, stopping at the test stage (eunit)
#   make test-cluster                  live: three nodes of a cluster on one host (tests/cluster.sh)
#   make test-cluster-hosts            live: three hosts of a cluster made by make env MODE=cluster (tests/cluster-hosts.sh)
#   make test-login | test-guests | test-tls-sync | test-acme | test-push | test-push-dead | test-probe | test-push-ways | test-push-mux | test-ejabberd-apush DEBS=DIR | test-offline | test-ping | test-client-access | test-tombstones | test-admin-name | test-admin-api | test-account-quota | test-archive-partition
#                                      live tests of the image (tests/)
#   make test-load [CLIENTS=2000 RATE=100 DURATION=60 INTERVAL=10]
#                                      bounded load smoke: logins/s, msgs/s, latency, RAM per session (tests/load.sh)
#   make test-push-public              live: push.<domain> as the App Server of a stock ejabberd's and a
#                                      Prosody's accounts over federation (tests/push-public.sh; also a rig)
#   make test-push-fpush [SERVER=...] [WAY=instead|foreign]
#                                      live: Monal's fpush in apushd's place, and as another server's push service (tests/push-fpush.sh)
#   make test-prosody-apush            live: prosody/mod_apush beside Prosody 13's mod_cloud_notify on that rig (tests/prosody-apush.sh)
#   make test-ejabberd [SETTINGS="MUX=1 ..."]  live: a deployment made by make env on ejabberd, with those settings (tests/ejabberd.sh)
#   make test-prosody                  live: a deployment made by make env SERVER=prosody (tests/prosody.sh)
#   make test-prosody-mux [ROOMS_AS=side|rooms]  live: MUX inside a Prosody deployment, beside its rooms or as them (tests/prosody-mux.sh)
#   make test-prosody-combos [PUSH=both|cloud_notify|none] [OURS=...]  live: Prosody by combination of push modules and ours (tests/prosody-combos.sh)
#   make test-openfire                 live: a deployment made by make env SERVER=openfire (tests/openfire.sh)
#   make test-fail2ban [WAIT=0]        live: the limit on failed logins, from a private address and from another (tests/fail2ban.sh)
#   make test-upload-quota [SERVER=] [SLOW=1]  live: the quota of files and an account's own limits by quota.sh (tests/upload-quota.sh)
#   make test-upload-quota-cluster     live: the same quota on two nodes of a cluster (tests/upload-quota-cluster.sh)
#   make test-switch [SERVER=]         live: the parts turned on and off on a deployment with data in it (tests/switch.sh)
#   make test-alone [SERVER=]          live: each container killed, all restarted in any order: all is back by itself (tests/alone.sh)
#   make test-update [SERVER=] OLD_IMAGE=  live: a running deployment takes a newer image by make env and make up (tests/update.sh)
#   make test-move-01 OLD_IMAGE=       live: a 0.1.1 deployment moved to this line by the steps of docs/move-from-0.1.md (tests/move-01.sh)
#   make test-ejabberd-deb [PACKAGES=] live: ProcessOne's package alone, or with our .debs beside it (tests/ejabberd-deb.sh)
#   make modules [SERVER=prosody]      our modules alone, for a server you keep yourself, into dist/ with their
#                                      checksums: Prosody's as one .deb (prosody/MODULES.md), ejabberd's as module-deb's
#   make test-prosody-modules          live: that .deb on Debian 13's own Prosody (tests/prosody-modules.sh)
#   make module-deb                    the modules and ejabberd-patch-captcha-pow as .debs for ProcessOne's ejabberd 26.12-1 (ejabberd/module-deb.sh)
#   make test-module-deb               live: the .debs installed beside ProcessOne's ejabberd 26.12-1 .deb, loaded and used
#   make test-deb-upgrade FROM_DEBS=DIR  live: a 26.09 .deb server with DIR's packages and its data, upgraded and rolled back
#   make test-megolm                   live: Megolm MUX channels with libtacky's device (tests/megolm.sh)
#   make env DOMAIN=chat.example IP=203.0.113.7 [CERTS=acme] [FCM_KEY=firebase-key.json]
#            [TACKYGRAM=1 TG_API_ID=... TG_API_HASH=...]
#            [DELTAGRAM=1 [LEGACY_MX=host[:port]] [SMARTHOST='host:port [user:pass]']]
#            [PUSH_SERVICE=apushd-public PUBLIC_PUSH_DENY=...] [MUX=1]
#            [SQL_HOST=db.example SQL_PASSWORD=... [SQL_PORT=5432] [SQL_DATABASE=ejabberd] [SQL_USER=ejabberd] [SQL_SSL=1]]
#            [SERVER=prosody [USER_INVITES=1] [OPEN_REGISTRATION=1]] [SERVER=openfire [HEAP=512m]]
#            [PROTOCOLS="xmpp imap"] [FEDERATION=off|"friend.example other.example"] [ROOMS=mux [ROOMS_CONVERTED=1]] [MORE_DOMAINS="b.example c.example"]
#            [SQL_POOL=10] [MODE=cluster NODE=10.0.0.2 [SEED=10.0.0.1] UPLOAD_DIR=/srv/uploads [ERL_DIST_PORT=4370]]
#                                      state/<domain>/, by env.sh, which lists every setting
#   make dns DOMAIN=chat.example IP=203.0.113.7 [IP6=2001:db8::7] [DELTAGRAM=1] [NODES="ip1 ip2 ..."]
#                                      state/<domain>/dns.zone: the records the domain needs
#                                      (with NODES a cluster's: an A record and SRV target per node)
#                                      (with DELTAGRAM=1 the mail records too: MX, SPF, DKIM, DMARC)
#   make test-deltagram                make env DELTAGRAM=1 and make dns with a stand-in gateway
#                                      image, and compose config with its file (tests/deltagram.sh)
#   make show [DOMAIN=chat.example]    what there is to choose; with DOMAIN, what that deployment is
#   make check DOMAIN=chat.example [IP=... IP6=... NODES="..."]
#                                      the records, ports and certificate the deployment needs against what is
#                                      there: ok, WRONG or not checkable a line each (check.sh)
#   make test-check                    make check against a stand-in resolver (tests/check.sh; no image needed)
#   make test-captcha [SERVER=prosody|openfire]  live: the proof of work before a registration and a room, its web page (tests/captcha.sh)
#   make test-federation [SERVER=prosody]  live: FEDERATION on, a list, off, beside two other servers (tests/federation.sh)
#   make test-web [SERVER=] BROWSER_IMAGE=  live: the web client in a real browser, with no way out to the
#                                      internet (tests/web.sh)
#   make test-parts                    live: ejabberd with TACKYGRAM=1 and MUX=1 together, both connected (tests/parts.sh)
#   make test-domains [LIVE=1]         MORE_DOMAINS: what make env writes and refuses (tests/domains.sh)
#   make test-rooms [SERVER=prosody] [LIVE=1]  ROOMS=mux: what make env writes and refuses (tests/rooms.sh)
#   make test-component                a part added as a directory and nothing else (tests/component.sh; no image needed)
#   make test-compat                   state directories made by master's make env, taken on by this one's:
#                                      the same files, modes and bytes (tests/compat.sh; no image needed)
#   make test-mux                     make env MUX=1, make dns and compose config with compose.mux.yaml;
#                                      with MUX_IMAGE present, the overlay up for real (tests/mux.sh)
#   make certs-selfsigned DOMAIN=...   state/<domain>/certs/server.pem, for trying things out
#   make pg-schema DOMAIN=...          ejabberd/sql/ (ejabberd/sql/init.sh) into the PostgreSQL: the
#                                      operator's (SQL_HOST) before ejabberd first starts, or the bundled one
#   make up | down | logs | status DOMAIN=...   (up with CERTS=acme: the certificate, once)
#   make update DOMAIN=...             the deployment's images fetched anew, then make up: the way to a newer
#                                      image of the same tag (make up alone fetches only what is missing)
#   make leave DOMAIN=...              this host's node leaves its cluster (docs/cluster.md)
#   make forget DOMAIN=... NODE=...    on another host: a node that is gone for good is taken out of the cluster
#
# Every setting of make env (IP, CERTS, TACKYGRAM, MUX, ...) is described in
# env.sh and docs/settings.md; make env keeps every setting not
# given (a part is turned off with 0: MUX=0).
.PHONY: image publish module-deb test-module-deb test-deb-upgrade test test-login test-guests test-tombstones test-tls-sync test-deltagram test-mux test-acme test-push test-push-public test-prosody-apush test-push-dead test-probe test-push-ways test-push-mux test-ejabberd-apush test-ping test-offline test-client-access test-admin-api test-account-quota test-cluster test-cluster-hosts test-megolm env dns certs-selfsigned pg-schema up down logs status leave forget test-archive-partition test-load
ENGINE   ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
COMPOSE  ?= $(ENGINE) compose
REGISTRY ?= dev.another.im/another-im
STATE   = $(CURDIR)/state/$(DOMAIN)
# ejabberd, prosody or openfire: SERVER as given, else as make env kept it
server     := $(or $(SERVER),$(shell sed -n 's/^SERVER=//p' '$(STATE)/compose.env' 2>/dev/null),ejabberd)
IMAGE_NAME  = anotherim-server$(if $(filter-out ejabberd,$(server)),-$(server))
# The release: a tag YYYYMM.N (202612.1 is the first), with
# nothing behind it. The server's image is named by it, never by :latest:
# IMAGE's default is <name>:<VERSION>, the tag itself at a release, and
# elsewhere what git describe says (or `dev` where no such tag is reached),
# which is the name make image builds under. make publish pushes at a
# release tag alone, that one name. :latest is not ours to move here: it is
# still the 0.1 line's (v0.1.0, v0.1.1: images :0.1.0, :0.1.1, :0.1 and, so
# far, :latest), whose deployments an image of this line cannot start on.
VERSION      ?= $(shell git describe --tags --match '[0-9][0-9][0-9][0-9][0-9][0-9].[0-9]*' 2>/dev/null)
IMAGE        ?= $(REGISTRY)/$(IMAGE_NAME):$(or $(VERSION),dev)
# apushd's and the parts' defaults name their release lines (tags that
# follow the line's patches: make update brings those), never :latest, so
# that a tree with a newer line says so to a deployment on the older one
APUSHD_IMAGE ?= $(REGISTRY)/apushd:0.6.0-rc2
TACKYGRAM_IMAGE ?= $(REGISTRY)/tackygram:0.7.0-rc2
# (no released image yet: make env takes DELTAGRAM=1 only with an image given, components/deltagram/component)
DELTAGRAM_IMAGE ?= $(REGISTRY)/deltagram:latest
# (the tests' default. A deployment's is its description's: mux:0.4.0-rc2 beside
# the server's own rooms, and with ROOMS=mux the 0.4 line, which alone lets
# an ordinary client make a room; components/mux/component)
MUX_IMAGE ?= $(REGISTRY)/mux:0.4.0-rc2
# the bundled PostgreSQL (compose.postgres.yaml): 17.12
POSTGRES_IMAGE ?= docker.io/library/postgres@sha256:97fb53376be3e4fb1a8a61421daa69dcc3bf2fa39bda3259f5245f9a455af1a9
# the TURN server with SERVER=prosody and openfire (compose.prosody.yaml): eturnal 1.12.3
TURN_IMAGE ?= ghcr.io/processone/eturnal@sha256:88258657ba5e82bd52e58ad3735899ee1b4bddcec08a33aa73dee1671eb2c949
# apt in the build's RUN steps sees no half-million descriptor table (tests/module-deb.sh)
BUILD_ARGS = --ulimit nofile=1024:4096
# The Delta Chat gateway (DELTAGRAM=1): the mail kept for an older MX and
# the smarthost; given (empty too) they replace deltagram/env's, else kept.
DELTAGRAM ?=
# The Matrix gateway, matrigram (MATRIGRAM=1): no released image yet, so
# make env takes it only with MATRIGRAM_IMAGE given (components/matrigram/component)
MATRIGRAM ?=
MATRIGRAM_IMAGE ?=
LEGACY_MX ?=
SMARTHOST ?=
need_domain = $(if $(DOMAIN),,$(error DOMAIN=<the XMPP domain> is required))$(if $(word 2,$(DOMAIN)),$(error DOMAIN is a domain in small letters (letters, digits, dots and dashes), not '$(DOMAIN)'))
need_ip     = $(if $(IP),,$(error IP=<the server's public IPv4 address> is required))
need_env    = $(if $(wildcard $(STATE)/compose.env),@DOMAIN=$(DOMAIN) ./gone.sh,$(error no $(STATE)/compose.env: make env DOMAIN=$(DOMAIN) IP=... first))
compose     = $(COMPOSE) --env-file $(STATE)/compose.env

image:
	$(ENGINE) build $(BUILD_ARGS) $(foreach a,PATCHES PLUGIN,$(if $($a),--build-arg $a=$($a))) -t $(IMAGE) -f $(server)/Dockerfile .

# `$(ENGINE) login dev.another.im` first. apushd's image is its repository's.
publish:
	@v='$(VERSION)'; case $$v in ''|*-*) echo "make publish: this tree is not at a release tag (VERSION is '$$v'): an image is published under its release's tag alone, and :latest is not moved" >&2; exit 1 ;; esac
	$(ENGINE) push $(REGISTRY)/$(IMAGE_NAME):$(VERSION)

test:
	$(ENGINE) build $(BUILD_ARGS) --target build -f ejabberd/Dockerfile .

# Our modules alone, for a server the operator keeps himself: a server's
# own <server>/modules.sh makes them, and ejabberd's are module-deb's.
.PHONY: modules
modules:
	@if [ -x $(server)/modules.sh ]; then $(server)/modules.sh $(ENGINE) dist; \
	elif [ $(server) = ejabberd ]; then $(MAKE) --no-print-directory module-deb; \
	else echo "make modules: SERVER=$(server) has no package of its modules yet" >&2; exit 1; fi

# prosody/modules.sh's package on a clean Debian 13 with its own Prosody:
# installed, used, Prosody upgraded under it, removed. ~3 min.
.PHONY: test-prosody-modules
test-prosody-modules:
	$(MAKE) --no-print-directory modules SERVER=prosody
	ENGINE=$(ENGINE) tests/prosody-modules.sh

# The modules and the patch package as .debs under dist/, for ProcessOne's
# ejabberd 26.12-1 .deb (ejabberd/module-deb.sh; each one's README its configuration).
module-deb:
	ejabberd/module-deb.sh $(ENGINE) dist

# The .debs of make module-deb beside ProcessOne's own ejabberd .deb (tests/module-deb.sh).
test-module-deb: module-deb
	ENGINE=$(ENGINE) tests/module-deb.sh

# A 26.09 .deb server with the packages in FROM_DEBS and data in PostgreSQL,
# upgraded to the .debs of make module-deb and rolled back (tests/deb-upgrade.sh).
test-deb-upgrade: module-deb
	ENGINE=$(ENGINE) FROM_DEBS=$(FROM_DEBS) tests/deb-upgrade.sh

# A login with a FAST token, and the password change it may not make.
test-login: image
	ENGINE=$(ENGINE) tests/login.sh $(IMAGE)

# tls-sync.sh, the Telegram gateway's copy of the server's certificate, on
# the layouts a server keeps it in (one file, certbot's, several, ACME's).
test-tls-sync: image
	ENGINE=$(ENGINE) tests/tls-sync.sh $(IMAGE)

# The compose deployment with CERTS=acme, against a test ACME server (step-ca).
test-acme: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/acme.sh

# A push end to end on the compose deployment: mod_apush, apushd, real clients.
test-push: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push.sh

# Other servers' accounts pushed through push.<domain>: a stock ejabberd and
# a Prosody federating with the deployment under a test CA, apushd's public
# path (its secret, its limits). `tests/push-public.sh up` keeps it running
# as a rig for libtacky's and apushd's own tests and prints where it is. ~10 min.
test-push-public: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-public.sh

# Monal's push App Server, fpush, in apushd's place, and on another server, on any of
# the three servers (SERVER=), against stand-ins for Apple and Google
# (tests/push-fpush.sh). IMAGE is the server's. fpush is built from source the
# first time, ~10 min; then ~6 min for each of the two ways.
.PHONY: test-push-fpush
test-push-fpush:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-fpush.sh $(server) $(WAY)

# prosody/mod_apush (Prosody 13, beside mod_cloud_notify) on the push-public
# rig: one traffic mix to an apush registration and to a plain one, each
# hibernated, the sealed summaries opened with the device's key; a read
# elsewhere; a frozen session. APUSHD_IMAGE needs the public path's sealed
# summaries (apushd 0.5 on). ~4 min.
test-prosody-apush: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/prosody-apush.sh

# A deployment with SERVER=prosody as make env writes it: login, invitations,
# messages, rooms, uploads, a sealed push, a component, TURN, certificate
# reload and ACME, a restart; MUX and the Telegram gateway when their images
# are there (tests/prosody.sh). ~5 min.
.PHONY: test-prosody
test-prosody:
	$(MAKE) --no-print-directory image SERVER=prosody
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) \
	    DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) IMAGE=$(if $(filter command line environment,$(origin IMAGE)),$(IMAGE),$(REGISTRY)/anotherim-server-prosody:$(or $(VERSION),dev)) tests/prosody.sh

# The group rooms inside a Prosody deployment, as a person with a stock
# client meets them: beside Prosody's own rooms (ROOMS_AS=side, MUX=1) or in
# their place (ROOMS_AS=rooms, ROOMS=mux) (tests/prosody-mux.sh). And
# Prosody by combination: which push modules, which of ours, one run each
# (tests/prosody-combos.sh; tests/prosody-probe.sh measures the account
# probe on a deployment it left up, and is no gate).
.PHONY: test-prosody-mux test-prosody-combos
test-prosody-mux:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/prosody-mux.sh $(ROOMS_AS)
test-prosody-combos:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/prosody-combos.sh $(PUSH) $(OURS)

# Switching, updating, the move from the 0.1 line, and somebody else's
# ejabberd (tests/switch.sh, update.sh, move-01.sh, ejabberd-deb.sh; each
# file's head says what it checks). The parts' images come from the
# environment as the Makefile names them; OLD_IMAGE is the image a
# deployment runs before (update: an older one of this line; move-01: the
# 0.1.1 image); PACKAGES names our .debs for test-ejabberd-deb (none: the
# package alone), DEBS their directory.
.PHONY: test-upload-quota test-upload-quota-cluster test-switch test-update test-move-01 test-ejabberd-deb test-alone
test-upload-quota:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) SLOW=$(SLOW) tests/upload-quota.sh $(server)
test-upload-quota-cluster:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) tests/upload-quota-cluster.sh $(IMAGE)
test-switch:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) \
	    tests/switch.sh $(server)
test-alone:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) \
	    tests/alone.sh $(server)
test-update:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" OLD_IMAGE=$(OLD_IMAGE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/update.sh $(server)
test-move-01:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" OLD_IMAGE=$(OLD_IMAGE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/move-01.sh
test-ejabberd-deb:
	ENGINE=$(ENGINE) $(if $(DEBS),DEBS=$(DEBS)) tests/ejabberd-deb.sh $(PACKAGES)

# The limit on failed logins, live from both sides: a client from a private
# address is never shut out, one from another is after 20 wrong passwords,
# for ten minutes (tests/fail2ban.sh; it waits those ten minutes once,
# WAIT=0 skips that).
.PHONY: test-fail2ban
test-fail2ban:
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) WAIT=$(WAIT) tests/fail2ban.sh

# A deployment on ejabberd as make env writes it, with the settings of
# SETTINGS (make env's own: SETTINGS="MUX=1 TACKYGRAM=1", "ROOMS=mux", ...;
# none: the default), used as a person uses it (tests/ejabberd.sh). DOMAIN
# and COMPOSE_PROJECT_NAME in the environment place the run.
.PHONY: test-ejabberd
test-ejabberd:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) \
	    tests/ejabberd.sh $(SETTINGS)

.PHONY: test-openfire
# A deployment with SERVER=openfire as make env writes it (tests/openfire.sh).
# With IMAGE one of `make image SERVER=openfire PATCHES=0 PLUGIN=0`, stock
# Openfire, the cases it does not pass are marked as expected to fail. ~5 min.
test-openfire:
	$(if $(filter command line environment,$(origin IMAGE)),,$(MAKE) --no-print-directory image SERVER=openfire)
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) \
	    IMAGE=$(if $(filter command line environment,$(origin IMAGE)),$(IMAGE),$(REGISTRY)/anotherim-server-openfire:$(or $(VERSION),dev)) tests/openfire.sh

# What a component learns by asking whether an account exists, and what the
# asking stores or wakes; tests/probe.sh stock runs ProcessOne's image. ~5 min.
test-probe: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/probe.sh

# The ways to have push side by side: our app's registration, a
# Conversations-like one and one with no form; with mod_apush, without it,
# on ProcessOne's image, on its .deb with ours added (tests/push-ways.sh). ~9 min.
test-push-ways: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-ways.sh

# Who, away from a group room (MUX), is rung by its messages and mentions,
# an encrypted channel's too (tests/push-mux.sh; ROOMS=mux). ~5 min.
test-push-mux: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/push-mux.sh

# ejabberd-mod-apush on ProcessOne's .deb with no apushd of its own, pushing
# through a public one (tests/ejabberd-apush.sh). DEBS: the .debs' directory. ~3 min.
test-ejabberd-apush: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) DEBS=$(DEBS) tests/ejabberd-apush.sh

# Pushes to a phone whose connection went quiet without a goodbye (stream
# management, mod_apush's unacked check, mod_ping) and to an apushd that is away. ~5 min.
test-push-dead: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-dead.sh

# Guests: anonymous logins on the domain with MUX=1, what a guest may do,
# everything of it gone when it leaves; the accounts' logins and
# registration as before; with MUX_IMAGE a channel of the group rooms. ~1 min.
test-guests: image
	ENGINE=$(ENGINE) MUX_IMAGE=$(MUX_IMAGE) tests/guests.sh $(IMAGE)

# The administrator's name: no client registers admin or another role's
# name, in band or by an invitation; ejabberdctl does; admin@<domain> alone
# is the administrator (tests/admin-name.sh). ~1 min.
.PHONY: test-admin-name
test-admin-name: image
	ENGINE=$(ENGINE) tests/admin-name.sh $(IMAGE)

# Deleted usernames end to end: mod_tombstones with real clients registering in band.
test-tombstones: image
	ENGINE=$(ENGINE) tests/tombstones.sh $(IMAGE)

# The account quota end to end (mod_account_quota): PEP to the byte, an
# archive trimmed oldest first by the command and by the timer, real stanzas.
test-account-quota: image
	ENGINE=$(ENGINE) tests/account-quota.sh $(IMAGE)

# The archive partitioned by month (ejabberd/sql/): a plain archive of
# prod's shape (ROWS=2000000, ~1.8 GB) migrated while a writer inserts, the
# plans, the rollback, then the image on it, on a fresh database and on
# one ejabberd made first. postgres:17 capped at 2 CPUs / 2 GB. ~5 min.
test-archive-partition: image
	ENGINE=$(ENGINE) tests/archive-partition.sh $(IMAGE)

# A bounded load smoke (tests/load.sh, the driver tests/load/): CLIENTS
# logins and messages for DURATION seconds, latency and memory per session. ~3 min.
test-load: image
	ENGINE=$(ENGINE) tests/load.sh $(IMAGE)

# Offline delivery past max_user_offline_messages: an archived message is
# never bounced as "offline message queue is full" (anotherim-server#3). ~30 s.
test-offline: image
	ENGINE=$(ENGINE) tests/offline.sh $(IMAGE)

# A cluster on one host (tests/compose.cluster-test.yaml): three nodes on
# the bundled PostgreSQL joining by SEED, a login on another node than the
# registration's (tests/cluster.sh). ~2 min.
test-cluster: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) POSTGRES_IMAGE=$(POSTGRES_IMAGE) tests/cluster.sh $(IMAGE)

# Two hosts of a cluster on one machine, each made as an operator makes one
# (make env MODE=cluster, make pg-schema for the operator's PostgreSQL,
# make up, status, dns, leave) in a copy of the repository of its own
# (tests/cluster-hosts.sh). ~3 min.
test-cluster-hosts: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) POSTGRES_IMAGE=$(POSTGRES_IMAGE) tests/cluster-hosts.sh $(IMAGE)

# Server pings: a client that stops answering is offline (or, with stream
# management, held for resumption and then offline) within minutes. ~4 min.
test-ping: image
	ENGINE=$(ENGINE) tests/ping.sh $(IMAGE)

# XEP-0494 client access management end to end: mod_client_access with real clients.
test-client-access: image
	ENGINE=$(ENGINE) tests/client-access.sh $(IMAGE)

# The admin API: the admin's OAuth token alone, no password, nothing for the
# loopback's address (tests/admin-api.sh). ~30 s.
test-admin-api: image
	ENGINE=$(ENGINE) tests/admin-api.sh $(IMAGE)

# The Delta Chat gateway's deployment without its image: make env
# DELTAGRAM=1 with a stand-in for postimeesd, make dns, and compose config
# with compose.deltagram.yaml (tests/deltagram.sh). No ejabberd image needed.
test-deltagram:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" tests/deltagram.sh

# An existing deployment goes on: state directories as master's make env
# (and, for Prosody, the commit it came with) made them, taken on by this
# tree's, compared file by file (tests/compat.sh). No image, no container. ~1 min.
.PHONY: test-compat
test-compat:
	tests/compat.sh

# The group rooms' deployment without its image: make env MUX=1, make dns,
# certs-selfsigned and compose config with compose.mux.yaml (tests/mux.sh).
test-mux:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/mux.sh

# Megolm channels with real clients (tests/megolm.sh): MUX beside the
# server and libtacky's device in MUX channels in Megolm mode
# (a text channel, a voice channel's chat), the one-time keys claimed
# through mod_megolm. IMAGE (the server's, default
# localhost/anotherim-server:latest), MUX_IMAGE (default localhost/mux:megolm-0),
# TACKY_SRC/TACKY_EXT (a built libtacky, by default ../libtacky and its
# _build/ext); nothing is built here.
test-megolm:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" $(if $(filter command line environment,$(origin IMAGE)),IMAGE=$(IMAGE)) \
	    COMPOSE_PROJECT_NAME=$(or $(COMPOSE_PROJECT_NAME),anotherim-megolm-rig) tests/megolm.sh

# Everything a deployment is, in state/<domain>/; secrets and keys are made
# once and kept (env.sh). Settings given on make's command line reach it.
env:
	$(need_domain)
	$(need_ip)
	SERVER=$(SERVER) TURN_IMAGE=$(TURN_IMAGE) \
	    DOMAIN=$(DOMAIN) IP=$(IP) CERTS=$(CERTS) TACKYGRAM=$(TACKYGRAM) DELTAGRAM=$(DELTAGRAM) \
	    MUX=$(MUX) MATRIGRAM=$(MATRIGRAM) ENGINE=$(ENGINE) REGISTRY=$(REGISTRY) \
	    IMAGE=$(if $(filter command line environment,$(origin IMAGE)),$(IMAGE)) IMAGE_DEFAULT=$(IMAGE) \
	    APUSHD_IMAGE=$(if $(filter command line environment,$(origin APUSHD_IMAGE)),$(APUSHD_IMAGE)) APUSHD_IMAGE_DEFAULT=$(APUSHD_IMAGE) \
	    TACKYGRAM_IMAGE=$(if $(filter command line environment,$(origin TACKYGRAM_IMAGE)),$(TACKYGRAM_IMAGE)) \
	    DELTAGRAM_IMAGE=$(if $(filter command line environment,$(origin DELTAGRAM_IMAGE)),$(DELTAGRAM_IMAGE)) MATRIGRAM_IMAGE=$(MATRIGRAM_IMAGE) MUX_IMAGE=$(if $(filter command line environment,$(origin MUX_IMAGE)),$(MUX_IMAGE)) \
	    POSTGRES_IMAGE=$(POSTGRES_IMAGE) ./env.sh

# The zone the server needs, to paste into the domain's (dns.sh, which
# says what is in it; a part adds its names by its description).
dns:
	$(need_domain)
	$(need_ip)
	@DOMAIN=$(DOMAIN) IP=$(IP) IP6=$(IP6) NODES='$(NODES)' UPLOAD_URL='$(UPLOAD_URL)' SERVER=$(SERVER) ./dns.sh zone

# What the deployment needs of DNS, its ports and its certificate, against
# what is there (check.sh, which says what is asked and of whom): ok, WRONG
# or not checkable, a line each; fails when a line is WRONG.
.PHONY: check test-check
check:
	$(need_domain)
	@[ ! -f $(STATE)/compose.env ] || DOMAIN=$(DOMAIN) ./gone.sh
	@DOMAIN=$(DOMAIN) IP=$(IP) IP6=$(IP6) NODES='$(NODES)' UPLOAD_URL='$(UPLOAD_URL)' ENGINE=$(ENGINE) ./dns.sh check; rc=$$?; \
	if grep -qx MODE=cluster $(STATE)/compose.env 2>/dev/null; then \
	    echo "--- the cluster, as this host's node sees it"; \
	    $(compose) exec -T ejabberd ejabberdctl list_cluster_detailed | ./cluster.sh || rc=1; \
	fi; exit $$rc

# make check against a stand-in resolver and stand-in ports (tests/check.sh). No image, no network.
test-check:
	tests/check.sh

# FEDERATION=on, a list and off beside two other servers under a test CA
# (tests/federation.sh); SERVER=prosody for a deployment on Prosody. IMAGE is
# the deployment's; the tree's configuration is mounted over the image's.
.PHONY: test-federation
test-federation:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/federation.sh $(server)

# The limit on the size and structure of a message, beside another server
# (tests/message-bounds.sh); SERVER=prosody or openfire for the others. IMAGE is the deployment's.
.PHONY: test-message-bounds
test-message-bounds:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/message-bounds.sh $(server)

# The proof of work before a registration and a room's join, its web page in
# a browser, invitations (tests/captcha.sh); SERVER=prosody or openfire for the others. ~6 min.
.PHONY: test-captcha
test-captcha:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/captcha.sh $(server)

# ejabberd with the Telegram gateway and the group rooms together, up for
# real: both connect (tests/parts.sh). ~2 min.
.PHONY: test-parts
test-parts: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) tests/parts.sh

# MORE_DOMAINS: what make env writes and refuses, a zone a domain, the
# quota's exempt file (tests/domains.sh; dry, no image). LIVE=1 with IMAGE
# and APUSHD_IMAGE brings two domains up on ejabberd.
.PHONY: test-domains
test-domains:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" LIVE=$(LIVE) $(if $(LIVE),IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE)) tests/domains.sh

# ROOMS=muc or mux: what make env writes and refuses, the zone, make show
# (tests/rooms.sh; dry, no image). LIVE=1 with IMAGE, APUSHD_IMAGE and
# MUX_IMAGE brings the deployment up with ROOMS=mux. SERVER=prosody for Prosody.
.PHONY: test-rooms
test-rooms:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" LIVE=$(LIVE) $(if $(LIVE),IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE)) tests/rooms.sh $(server)

# A part added as a directory, docs/components.md's example, in a copy of
# the tree (tests/component.sh). No image.
.PHONY: test-component
test-component:
	tests/component.sh
	tests/out-of-standard.sh
	tests/upstream.sh

# What there is to choose; with DOMAIN, what that deployment is (show.sh).
.PHONY: show
show:
	@DOMAIN=$(DOMAIN) ENGINE=$(ENGINE) REGISTRY=$(REGISTRY) IMAGE_DEFAULT=$(IMAGE) APUSHD_IMAGE_DEFAULT=$(APUSHD_IMAGE) ./show.sh

certs-selfsigned:
	$(need_domain)
	mkdir -p $(STATE)/certs
	chmod 0700 $(STATE)
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 \
	    -subj "/CN=$(DOMAIN)" -addext "subjectAltName=$$(DOMAIN=$(DOMAIN) ./dns.sh certnames all | sed 's/^/DNS:/; s/ /,DNS:/g')" \
	    -keyout $(STATE)/certs/key.tmp -out $(STATE)/certs/cert.tmp 2>/dev/null
	cat $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp > $(STATE)/certs/server.pem
	rm -f $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp
	chmod 0644 $(STATE)/certs/server.pem

# ejabberd/sql/ into the PostgreSQL (ejabberd/sql/init.sh; each file
# idempotent): the bundled one through its service (its first start did
# it already; again after an update that adds a file), the operator's
# (SQL_HOST) from this host with psql in POSTGRES_IMAGE, the password from
# secrets.env, before ejabberd first starts on it. Prosody makes its tables
# itself.
# SERVER_TABLES=1: ejabberd's own tables too, which it makes at its first
# start: that start is done here in a one-off container that publishes no
# port, and ended, so that an import can follow before anybody reaches a
# server that knows nobody (docs/move-from-0.1.md).
pg-schema:
	$(need_domain)
	$(need_env)
	@if [ "$(SERVER_TABLES)" = 1 ] && [ $(server) = ejabberd ] && [ -n "$$($(compose) ps -q ejabberd 2>/dev/null)" ]; then \
	    echo "make pg-schema: SERVER_TABLES=1 is for a deployment whose server does not run: this one's does, and a second ejabberd on its database would take the guests that are in for leftovers. Its tables are there already" >&2; exit 1; \
	fi
	@if [ $(server) != ejabberd ]; then \
	    echo "make pg-schema: nothing to do, $(server) makes its tables at its first start"; \
	elif [ -f $(STATE)/postgres.env ]; then \
	    $(compose) up -d postgres && \
	    for _ in $$(seq 60); do $(compose) exec -T postgres pg_isready -q -h 127.0.0.1 && break; sleep 1; done; \
	    $(compose) exec -T postgres /anotherim-sql/init.sh; \
	else \
	    $(ENGINE) run --rm --network host --env-file $(STATE)/settings.env --env-file $(STATE)/secrets.env \
	        -v $(CURDIR)/ejabberd/sql:/anotherim-sql:ro,z --entrypoint sh $(POSTGRES_IMAGE) -c \
	        'export PGHOST=$$EJABBERD_MACRO_SQL_HOST PGPORT=$$EJABBERD_MACRO_SQL_PORT PGDATABASE=$$EJABBERD_MACRO_SQL_DATABASE \
	            PGUSER=$$EJABBERD_MACRO_SQL_USER PGPASSWORD=$$EJABBERD_MACRO_SQL_PASSWORD \
	            PGSSLMODE=$$([ "$$EJABBERD_MACRO_SQL_SSL" = true ] && echo require || echo prefer); exec /anotherim-sql/init.sh'; \
	fi
	@if [ "$(SERVER_TABLES)" = 1 ] && [ $(server) = ejabberd ]; then \
	    echo "make pg-schema: ejabberd's own tables, by a first start in a container that publishes no port: nobody reaches it"; \
	    c=$$($(compose) run -d ejabberd | tail -1) && [ -n "$$c" ] || { echo "make pg-schema: that container did not start"; exit 1; }; \
	    for _ in $$(seq 180); do $(ENGINE) exec "$$c" ejabberdctl status >/dev/null 2>&1 && ok=1 && break; sleep 1; done; \
	    [ -z "$${ok:-}" ] || $(ENGINE) exec "$$c" ejabberdctl stop >/dev/null 2>&1; \
	    $(ENGINE) rm -f "$$c" >/dev/null 2>&1; \
	    [ -n "$${ok:-}" ] || { echo "make pg-schema: ejabberd did not start there (its log went with the container: $(compose) run ejabberd shows it)"; exit 1; }; \
	    echo "make pg-schema: made; the server is not running"; \
	fi

# First, up.sh: an image that does not know a setting the deployment relies
# on (FEDERATION=off on an older image) is not started. The containers of a
# part that make env turned off are taken away (--remove-orphans: compose
# alone would leave them running, and on podman they keep the server's
# container from being made anew), which the line before says; a volume is
# never touched. Each container has a network of its own, so a server made
# anew is compose's to replace alone. Where one shares the server's network
# still (all did up to 20261225.1) an engine may refuse to remove the
# server's container ('has dependent containers which must be removed before
# it'), and compose up alone ended there with an error: such a deployment is
# taken down first and all of it started again, those that share the network
# before the rest: compose.yaml no longer says that they do, so compose
# would take them away in any order and meet the same error. Before that
# taking down, the images that are not on the machine are fetched: a name
# mistyped or a registry away then leaves the old containers running (the
# engine is asked, not compose, which asks for a :latest that is here too). Then,
# with CERTS=acme, once ejabberd has started: the certificate for the domain
# and conference.<domain>, push.<domain> with PUSH_SERVICE=apushd-public and mux.<domain>
# with MUX=1, asked for when ejabberd holds none for one of them (a fresh
# database volume, PUSH_SERVICE=apushd-public or MUX=1 newly given); it is kept there
# and ejabberd renews it. With SERVER=prosody the service acme asks by
# itself, and Prosody (Openfire) starts once it has one.
up:
	$(need_domain)
	$(need_env)
	@DOMAIN=$(DOMAIN) ENGINE=$(ENGINE) ./up.sh
	@rm -f $(STATE)/unstarted
	@have=$$($(compose) config --services 2>/dev/null); [ -n "$$have" ] || exit 0; \
	left=$$($(compose) ps -a --format '{{.Service}} {{.ID}}' 2>/dev/null | while read -r s i; do \
	    case $$i in ''|*[!0-9a-f]*) continue ;; esac; \
	    printf '%s\n' "$$have" | grep -qxF "$$s" || echo "$$s $$i"; done); \
	[ -n "$$left" ] || exit 0; \
	echo "make up: taking away the containers of $$(echo "$$left" | cut -d' ' -f1 | sort -u | xargs), which this deployment no longer has; what they kept (their volumes) stays"; \
	$(ENGINE) rm -f $$(echo "$$left" | cut -d' ' -f2) >/dev/null
	@if for i in $$($(compose) ps -aq 2>/dev/null); do $(ENGINE) inspect -f '{{.HostConfig.NetworkMode}}' $$i; done 2>/dev/null | grep -q '^container:' && \
	    $(compose) --dry-run up -d --remove-orphans 2>&1 | grep -Eq 'Container .*[-_]$(server)[-_]1 +Recreate'; then \
	    for i in $$($(compose) config --images | sort -u); do \
	        $(ENGINE) image inspect "$$i" >/dev/null 2>&1 || $(ENGINE) pull -q "$$i" >/dev/null || \
	            { echo "make up: the image $$i is not here and cannot be fetched: nothing is stopped. See its name (make show), or build it (make image)" >&2; exit 1; }; \
	    done; \
	    echo "make up: $(server)'s container is made anew, and some of this deployment's containers share its network (as all did up to 20261225.1): all of them are stopped first and started again; volumes are not touched"; \
	    shared=$$(for i in $$($(compose) ps -aq); do $(ENGINE) inspect -f '{{.HostConfig.NetworkMode}} {{.Id}}' $$i; done | sed -n 's/^container:[^ ]* //p'); \
	    $(ENGINE) stop $$shared >/dev/null && $(ENGINE) rm $$shared >/dev/null; \
	    $(compose) down --remove-orphans; \
	fi
	$(compose) up -d --remove-orphans
	@if grep -qx CERTS=acme $(STATE)/compose.env && [ $(server) != ejabberd ]; then \
	    echo "make up: the service acme asks for the certificate, and $(server) starts once it is there (make logs)"; \
	elif grep -qx CERTS=acme $(STATE)/compose.env; then \
	    names=$$(DOMAIN=$(DOMAIN) ./dns.sh certnames); \
	    $(compose) exec -T ejabberd ejabberdctl started || exit 1; \
	    held=$$($(compose) exec -T ejabberd ejabberdctl list_certificates) || exit 1; \
	    for n in $$names; do printf '%s\n' "$$held" | grep -q "^$$n[[:space:]]" || missing=1; done; \
	    if [ -n "$${missing:-}" ]; then \
	        echo "make up: asking Let's Encrypt for $$(echo $$names | sed 's/ \([^ ]*\)$$/ and \1/; s/ \([^ ]*\) and/, \1 and/')"; \
	        $(compose) exec -T ejabberd ejabberdctl request_certificate $$(echo $$names | tr ' ' ,); \
	    fi; \
	fi

# The deployment's images fetched anew from their registries, then make up:
# how a deployment gets a newer image of a tag that moves (a release line's:
# mux:0.3, tackygram:0.6, apushd:0.5; an exact tag such as mux:0.4.0-rc2, and a date tag of the server's never
# moves: a newer release is a newer name, given to make env). make
# up alone starts what is on this machine and fetches only what is missing.
# An image that is on this machine alone (make image, a localhost/ name)
# cannot be fetched, and the pull stops there: build it anew and make up.
.PHONY: update
update:
	$(need_domain)
	$(need_env)
	$(compose) pull
	@$(MAKE) --no-print-directory up DOMAIN=$(DOMAIN)

down:
	$(need_domain)
	$(need_env)
	$(compose) down

logs:
	$(need_domain)
	$(need_env)
	$(compose) logs -f

status:
	$(need_domain)
	$(need_env)
	$(compose) ps
	$(compose) exec $(server) $(server)ctl status
	$(if $(filter-out ejabberd,$(server)),,$(compose) exec ejabberd ejabberdctl list_cluster)
	@if grep -qx MODE=cluster $(STATE)/compose.env 2>/dev/null; then \
	    echo "--- the cluster, as this host's node sees it"; \
	    $(compose) exec -T ejabberd ejabberdctl list_cluster_detailed | ./cluster.sh; \
	fi

# This host's node leaves its cluster: stopped first (a node leaving by
# itself halts, and its restart policy starts it again into the cluster
# its mnesia still names), then taken out of the cluster by another
# running node (ejabberdctl leave_cluster there, from a one-off
# container). make up starts it into the cluster again; to start it
# alone, its database volume emptied first (docs/cluster.md).
leave:
	$(need_domain)
	$(need_env)
	$(if $(filter-out ejabberd,$(server)),$(error SERVER=$(server) has no cluster to leave))
	@node=$$(sed -n 's/^NODE=//p' $(STATE)/compose.env); \
	other=$$($(compose) exec -T ejabberd ejabberdctl list_cluster | tr -d "'\r" | grep -vxF "ejabberd@$$node" | head -1); \
	[ -n "$$other" ] || { echo "make leave: no other node of ejabberd@$$node's cluster is running"; exit 1; }; \
	$(compose) stop ejabberd && \
	$(compose) run --rm --no-deps -T -e NODE=$${other#ejabberd@} ejabberd leave_cluster "ejabberd@$$node"

# A node whose host is lost cannot leave by itself: this host's running
# node takes it out (ejabberdctl leave_cluster with the dead one's name).
# One that runs is refused: make leave on its own host.
forget:
	$(need_domain)
	$(need_env)
	$(if $(filter-out ejabberd,$(server)),$(error SERVER=$(server) has no cluster))
	$(if $(NODE),,$(error NODE=... is the lost node's private address))
	@! grep -qxF 'NODE=$(NODE)' $(STATE)/compose.env || { echo "make forget: $(NODE) is this host's own node: make leave"; exit 1; }
	@run=$$($(compose) exec -T ejabberd ejabberdctl list_cluster) || { echo "make forget: this host's node does not answer"; exit 1; }; \
	! printf '%s\n' "$$run" | tr -d "'\r" | grep -qxF 'ejabberd@$(NODE)' || { echo "make forget: ejabberd@$(NODE) runs: make leave on its own host"; exit 1; }
	$(compose) exec -T ejabberd ejabberdctl leave_cluster 'ejabberd@$(NODE)'

# The web client (WEB=1) in a real browser, two people, on networks without a
# way out: BROWSER_IMAGE, an image with node and chromium (tests/web.sh). ~4 min.
.PHONY: test-web
test-web:
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) BROWSER_IMAGE=$(BROWSER_IMAGE) tests/web.sh $(server)
