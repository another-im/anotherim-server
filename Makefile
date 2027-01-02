# anotherim-server: ejabberd (upstream's release from source, with the
# patches it lacks; ejabberd/Dockerfile) with the organisation's modules,
# the push daemon beside it and, when wanted, the Telegram gateway, the Delta Chat
# gateway and the group rooms (MUX), run by compose
# (docker or podman). One image and one configuration everywhere; a
# deployment is its environment, which `make env` writes into
# state/<domain>/ (docs/settings.md).
#
# SERVER=prosody instead runs Prosody 13 with our mod_apush (prosody/,
# compose/prosody*.yaml; docs/servers.md: what it has and lacks).
# It is given at make env and kept there, and to make image and publish,
# which know no domain; every other target finds it in state/<domain>/.
# SERVER=openfire runs Openfire, built from its main branch (openfire/,
# compose/openfire*.yaml), by the same targets.
#
#   make image                         the server's image (its eunit suites run in the build)
#   make sip-image                     the telephone's image, on the one of FreeSWITCH with mod_jingle (components/sip/Dockerfile; the module's tests run in the build)
#   make sip-publish                   push it to the registry
#   make publish                       push it to the registry (apushd's image is apushd's repository's)
#   make test                          the image's build, stopping at the test stage (eunit)
#   make test-cluster                  live: three nodes of a cluster on one host (tests/cluster.sh)
#   make test-cluster-hosts            live: three hosts of a cluster made by make env ENABLE_CLUSTER=yes (tests/cluster-hosts.sh)
#   make test-login | test-guests | test-tls-sync | test-acme | test-push | test-push-dead | test-probe | test-push-ways | test-push-mux | test-offline | test-ping | test-client-access | test-db-away | test-stop | test-tombstones | test-admin-name | test-admin-api | test-account-quota | test-quota-words | test-archive-partition
#                                      live tests of the image (tests/)
#   make test-load [CLIENTS=2000 RATE=100 DURATION=60 INTERVAL=10]
#                                      bounded load smoke: logins/s, msgs/s, latency, RAM per session (tests/load.sh)
#   make fpush-image                   fpush, Monal's push service, built from source for PUSH_SERVICE=fpush
#   make s3uploads-image               the program behind UPLOAD_STORE=s3, built from components/s3uploads/proxy
#   make uploads-status | uploads-to-s3 [RATE=20] | uploads-take | uploads-confirm | uploads-anew [LOST=n] | uploads-pass [COUNT=n] DOMAIN=...
#                                      with UPLOAD_STORE=s3: what is where; move the files from before; know a bucket's files; see docs/uploads.md
#   make test-uploads-s3 [SERVER=]     live: UPLOAD_STORE=s3 (tests/uploads-s3.sh)
#   make test-push-fpush [SERVER=...] [WAY=instead|foreign]
#                                      live: Monal's fpush in apushd's place, and as another server's push service (tests/push-fpush.sh)
#   make test-ejabberd [SETTINGS="WITH_MUX=yes ..."]  live: a deployment made by make env on ejabberd, with those settings (tests/ejabberd.sh)
#   make test-prosody                  live: a deployment made by make env SERVER=prosody (tests/prosody.sh)
#   make test-prosody-mux [ROOMS=muc]  live: MUX as the rooms of a Prosody deployment; muc (the test's own word): pushes in its own (tests/prosody-mux.sh)
#   make test-prosody-combos [PUSH=both|cloud_notify|none] [OURS=...]  live: Prosody by combination of push modules and ours (tests/prosody-combos.sh)
#   make test-prosody-alone [BASE=debian:12|ubuntu:24.04] [STORAGE=] [MODULES=]  each of our Prosody modules by itself on prosody.im's own release (tests/prosody-alone.sh)
#   make test-ejabberd-alone [STORAGE=] [MODULES=] [DRY=1]  each of our ejabberd modules by itself on ProcessOne's own image (tests/ejabberd-alone.sh)
#   make test-openfire                 live: a deployment made by make env SERVER=openfire (tests/openfire.sh)
#   make test-fail2ban [WAIT=0]        live: the limit on failed logins, from a private address and from another (tests/fail2ban.sh)
#   make test-upload-quota [SERVER=] [SLOW=1]  live: the quota of files and an account's own limits by scripts/quota.sh (tests/upload-quota.sh)
#   make test-upload-quota-cluster     live: the same quota on two nodes of a cluster (tests/upload-quota-cluster.sh)
#   make test-switch [SERVER=]         live: the parts turned on and off on a deployment with data in it (tests/switch.sh)
#   make test-alone [SERVER=]          live: each container killed, all restarted in any order: all is back by itself (tests/alone.sh)
#   make test-sip [SERVER=]            live: telephone calls both ways, with sound, between libtacky's client and an operator's Asterisk (tests/sip.sh)
#   make test-sip-cluster              live: the same beside three nodes, the one the gateway is at killed in a call (tests/sip-cluster.sh)
#   make test-update [SERVER=] OLD_IMAGE=  live: a running deployment takes a newer image by make env and make up (tests/update.sh)
#   make modules [SERVER=] [OUT=dir]   our modules of that server as files, for a server of your own (scripts/modules.sh)
#   make test-livekit [SERVER=] [DRY=1]  live: WITH_LIVEKIT=yes beside MUX (tests/livekit.sh)
#   make test-megolm                   live: Megolm MUX channels with libtacky's device (tests/megolm.sh)
#   make env DOMAIN=chat.example IP=203.0.113.7 [TLS_CERTS=acme] [PUSH_FCM_KEY=firebase-key.json]
#            [WITH_TELEGRAM=yes [TELEGRAM_API_ID=... TELEGRAM_API_HASH=...]]
#            [WITH_MAIL=yes MAIL_ADMIN=ann [MAIL_SIZE=50M] [WITH_WEBMAIL=yes]]
#            [WITH_PUSH=no] [PUSH_SERVICE=fpush PUSH_FPUSH_KEYS=...]
#            [UPLOAD_STORE=s3 [S3_ENDPOINT=https://... UPLOAD_S3_BUCKET=... UPLOAD_S3_KEY_FILE=... [S3_REGION=...]]] [TLS_CA_BUNDLE=ca.pem]
#            [WITH_SIP=yes SIP_TRUNK=host[:port] SIP_USER=... SIP_PASSWORD_FILE=... [SIP_TRANSPORT=tls|tcp|udp]]
#            [SQL_HOST=db.example SQL_PASSWORD=... [SQL_PORT=5432] [SQL_DATABASE=ejabberd] [SQL_USER=ejabberd] [ENABLE_SQL_TLS=yes]]
#            [SERVER=openfire] [ENV_VARS="HEAP=1g"] [REGISTRATION=closed|open] [REGISTRATION_VIA="invite captcha lan"]
#            [ENABLE_FEDERATION=no] [FEDERATION_DOMAINS="friend.example other.example"] [WITH_MUX=yes] [DOMAINS=chat.example,b.example, in place of DOMAIN]
#            [SQL_POOL=10] [ENABLE_CLUSTER=yes CLUSTER_NODE=10.0.0.2 [CLUSTER_SEED=10.0.0.1] UPLOAD_DIR=/srv/uploads [CLUSTER_PORT=4370]]
#                                      state/<domain>/, by scripts/env.sh, which lists every setting
#   make dns DOMAIN=chat.example IP=203.0.113.7 [IP6=2001:db8::7] [WITH_MAIL=yes] [NODES="ip1 ip2 ..."]
#                                      state/<domain>/dns.zone: the records the domain needs
#                                      (with NODES a cluster's: an A record and SRV target per node)
#                                      (with WITH_MAIL=yes the mail records too: MX, SPF, DKIM, DMARC)
#   make test-deltagram                make env WITH_MAIL=yes with a stand-in for the images, compose config,
#                                      an old gateway's queue (tests/deltagram.sh)
#   make test-mail [SERVER=prosody]    live: the mail side beside a second mail server (tests/mail.sh)
#   make show [DOMAIN=chat.example]    what there is to choose; with DOMAIN, what that deployment is
#   make check DOMAIN=chat.example [IP=... IP6=... NODES="..."]
#                                      the records, ports and certificate the deployment needs against what is
#                                      there: ok, WRONG or not checkable a line each (scripts/check.sh)
#   make test-check                    make check against a stand-in resolver (tests/check.sh; no image needed)
#   make test-captcha [SERVER=prosody|openfire]  live: the proof of work before a registration and a room, its web page (tests/captcha.sh)
#   make test-captcha-image [SERVER=prosody|openfire]  live: the same by a picture of characters (tests/captcha-image.sh)
#   make test-registration [SERVER=prosody|openfire]  live: who may register, by every way and from every side; guests (tests/registration.sh)
#   make test-heir [SERVER=prosody|openfire]  live: a deleted account's name given to somebody else (tests/heir.sh)
#   make test-follow [SERVER=prosody|openfire]  live: following a room (tests/follow.sh)
#   make test-federation [SERVER=prosody]  live: federation on, a list, off, beside two other servers (tests/federation.sh)
#   make test-web [SERVER=] BROWSER_IMAGE=  live: the web client in a real browser, with no way out to the
#                                      internet (tests/web.sh)
#   make test-domains [LIVE=1]         DOMAINS: what make env writes and refuses (tests/domains.sh)
#   make test-rooms [SERVER=prosody] [LIVE=1]  WITH_MUX=yes: what make env writes and refuses (tests/rooms.sh)
#   make nextcloud-image, nextcloud-publish  the sign-in program beside Nextcloud (WITH_NEXTCLOUD=yes): components/nextcloud/signin
#   make test-nextcloud                live: Nextcloud beside the server, signed in with XMPP accounts, its quotas (tests/nextcloud.sh)
#   make test-nextcloud-web            live: the same without the internet, behind the page's nginx, in a real browser (tests/nextcloud-web.sh)
#   make test-component                a part added as a directory and nothing else (tests/component.sh; no image needed)
#   make test-debian [TESTS=...]       the dry tests on a bare Debian: dash, mawk, and what the README asks for (tests/debian.sh)
#   make test-tools                    a host with what our scripts need and nothing else, and with one of it missing (tests/tools.sh)
#   make test-old-names                every old name of a setting, at every goal that takes settings (tests/old-names.sh)
#   make test-offered                  the servers of this release, the others refused and left alone (tests/offered.sh)
#   make test-compat                   state directories made by master's make env, taken on by this one's:
#                                      the same files, modes and bytes (tests/compat.sh; no image needed)
#   make test-mux                     make env WITH_MUX=yes, make dns and compose config with compose/mux.yaml;
#                                      with MUX_IMAGE present, the overlay up for real (tests/mux.sh)
#   make certs-selfsigned DOMAIN=...   state/<domain>/certs/server.pem, for trying things out
#   make pg-schema DOMAIN=...          ejabberd/sql/ (ejabberd/sql/init.sh) into the PostgreSQL: the
#                                      operator's (SQL_HOST) before ejabberd first starts, or the bundled one
#   make up | down | logs | status DOMAIN=...   (up with TLS_CERTS=acme: the certificate, once)
#   make update DOMAIN=...             the deployment's images fetched anew, then make up: the way to a newer
#                                      image of the same tag (make up alone fetches only what is missing)
#   make leave DOMAIN=...              this host's node leaves its cluster (docs/cluster.md)
#   make forget DOMAIN=... CLUSTER_NODE=...    on another host: a node that is gone for good is taken out of the cluster
#
# Every setting of make env (IP, TLS_CERTS, WITH_TELEGRAM, MUX, ...) is described in
# scripts/env.sh and docs/settings.md; make env keeps every setting not
# given (a part is turned off with WITH_TELEGRAM=no). The names of
# 202612.1 and .2 are understood until 2027.02 (scripts/old-names).
.PHONY: image publish test test-login test-guests test-tombstones test-tls-sync test-deltagram test-mux test-acme test-push test-push-dead test-probe test-push-ways test-push-mux test-ping test-offline test-client-access test-db-away test-stop test-admin-api test-account-quota test-quota-words test-cluster test-cluster-hosts test-cluster-frozen test-megolm setup env dns certs-selfsigned pg-schema up down logs status leave forget test-archive-partition test-load image-name
# a program these commands call and this host has not (scripts/tools.sh): said before one of them is asked anything
no_tool := $(shell scripts/tools.sh)
$(if $(no_tool),$(error $(no_tool)))
ENGINE   ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
COMPOSE  ?= $(ENGINE) compose
REGISTRY ?= dev.another.im/another-im
# DOMAINS=a,b,c, several on the one server: the first is DOMAIN, by which every command knows the deployment
comma   := ,
ifeq ($(strip $(DOMAIN)),)
DOMAIN  := $(firstword $(subst $(comma), ,$(DOMAINS)))
endif
STATE   = $(CURDIR)/state/$(DOMAIN)
# ejabberd, prosody or openfire: SERVER as given, else as make env kept it
server     := $(or $(SERVER),$(shell sed -n 's/^SERVER=//p' '$(STATE)/compose.env' 2>/dev/null),ejabberd)
IMAGE_NAME  = anotherim-server$(if $(filter-out ejabberd,$(server)),-$(server))
# The release: a tag YYYY.N, N from 1 to 99 (2027.1; before it YYYY.MM-N, 2026.12-3
# to 2026.12-10, and 202612.1 and 202612.2), with nothing behind it. The server's image is named by it, never by :latest:
# IMAGE's default is <name>:<VERSION>, the tag itself at a release, and
# elsewhere what git describe says (or `dev` where no such tag is reached),
# which is the name make image builds under. make publish pushes at a
# release tag alone, that one name. :latest is not moved here, but by hand
# after a release.
VERSION      ?= $(shell git describe --tags --match '20[0-9][0-9].[1-9]' --match '20[0-9][0-9].[1-9][0-9]' --match '[0-9][0-9][0-9][0-9].[0-9][0-9]-[0-9]*' --match '[0-9][0-9][0-9][0-9][0-9][0-9].[0-9]*' 2>/dev/null)
IMAGE        ?= $(REGISTRY)/$(IMAGE_NAME):$(or $(VERSION),dev)
# apushd's and the parts' defaults name their release lines (tags that
# follow the line's patches: make update brings those), never :latest, so
# that a tree with a newer line says so to a deployment on the older one
APUSHD_IMAGE ?= $(REGISTRY)/apushd:0.6
TACKYGRAM_IMAGE ?= $(REGISTRY)/tackygram:0.7
DELTAGRAM_IMAGE ?= $(REGISTRY)/deltagram:0.1
MAILHOST_IMAGE ?= $(REGISTRY)/deltagram-mail:0.1
WEBMAIL_IMAGE ?= $(REGISTRY)/deltagram-webmail:0.1
# (the tests' default. A deployment's is its description's, components/mux/component)
MUX_IMAGE ?= $(REGISTRY)/mux:0.4
NEXTCLOUD_SIGNIN_IMAGE ?= $(REGISTRY)/nextcloud-signin:0.1
# the bundled PostgreSQL (compose/postgres.yaml): 17.12
POSTGRES_IMAGE ?= docker.io/library/postgres@sha256:97fb53376be3e4fb1a8a61421daa69dcc3bf2fa39bda3259f5245f9a455af1a9
# the TURN server with SERVER=prosody and openfire (compose/prosody.yaml): eturnal 1.12.3
TURN_IMAGE ?= ghcr.io/processone/eturnal@sha256:88258657ba5e82bd52e58ad3735899ee1b4bddcec08a33aa73dee1671eb2c949
# the S3 store of the parts that keep files (components/rustfs): RustFS 1.1.0. Its security notices are many, look often
RUSTFS_IMAGE ?= docker.io/rustfs/rustfs@sha256:2b7ab5b97481d4670de29826b09999ec809ad94e1825cec39642023477742620
# apt in the build's RUN steps sees no half-million descriptor table
BUILD_ARGS = --ulimit nofile=1024:4096
# The mail side (WITH_MAIL=yes): the Delta Chat gateway and the mail server
WITH_MAIL ?=
# The Matrix gateway, matrigram (WITH_MATRIX=yes); its image's default is its description's (components/matrigram/component)
WITH_MATRIX ?=
MATRIGRAM_IMAGE ?=
# The telephone (WITH_SIP=yes): FreeSWITCH, made here (make sip-image). The tag is
# its release line, as components/sip/component's image_default
WITH_SIP ?=
SIP_IMAGE ?= $(REGISTRY)/anotherim-server-sip:0.2
need_domain = $(if $(DOMAIN),,$(error DOMAIN=<the XMPP domain> is required))$(if $(word 2,$(DOMAIN)),$(error DOMAIN is a domain in small letters (letters, digits, dots and dashes), not '$(DOMAIN)'))
# the servers this release offers (the file scripts/offered)
need_server = $(if $(filter $(server),$(or $(SERVERS),$(shell awk '$$2 == "here" { print $$1 }' scripts/offered))),,$(error SERVER=$(server) is not in this release$(shell awk -v s=$(server) '$$1 == s { print ": it comes with", $$2 }' scripts/offered)))
need_ip     = $(if $(IP),,$(error IP=<the server's public IPv4 address> is required))
need_env    = $(if $(wildcard $(STATE)/compose.env),@DOMAIN=$(DOMAIN) scripts/gone.sh,$(error no $(STATE)/compose.env: make env DOMAIN=$(DOMAIN) IP=... first))
compose     = $(COMPOSE) --env-file $(STATE)/compose.env

# the server's image as this tree names it
image-name:
	@echo $(IMAGE)

image:
	$(need_server)
	args=$$(scripts/upstream.sh args $(server)) && $(ENGINE) build $(BUILD_ARGS) $$args $(foreach a,PATCHES PLUGIN,$(if $($a),--build-arg $a=$($a))) -t $(IMAGE) -f $(server)/Dockerfile .

# One sign-on's connector (WITH_SSO=yes at make env), its tests run in the build
SSO_IMAGE ?= $(REGISTRY)/sso:0.1
.PHONY: image-sso
image-sso:
	$(ENGINE) build $(BUILD_ARGS) -t $(SSO_IMAGE) components/sso/connector

# The telephone's image, on FreeSWITCH's (https://dev.narayana.im/narayana/freeswitch): ~3 min,
# the tests. Another one below: FREESWITCH=<image>.
.PHONY: sip-image sip-publish test-sip test-sip-cluster
sip-image:
	$(ENGINE) build $(BUILD_ARGS) $(if $(FREESWITCH),--build-arg FREESWITCH=$(FREESWITCH)) -t $(SIP_IMAGE) components/sip
sip-publish:
	$(ENGINE) push $(SIP_IMAGE)
test-sip:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) SIP_IMAGE=$(SIP_IMAGE) tests/sip.sh $(server)
test-sip-cluster:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) SIP_IMAGE=$(SIP_IMAGE) tests/sip-cluster.sh $(IMAGE)

# `$(ENGINE) login dev.another.im` first. apushd's image is its repository's.
publish:
	$(need_server)
	@v='$(VERSION)'; printf '%s\n' "$$v" | grep -qxE '20[0-9]{2}\.[1-9][0-9]?|20[0-9]{2}\.(0[1-9]|1[0-2])-[1-9][0-9]?' || { echo "make publish: this tree is not at a release tag, YYYY.N (VERSION is '$$v'): an image is published under its release's tag alone, and :latest is not moved" >&2; exit 1; }
	$(ENGINE) push $(REGISTRY)/$(IMAGE_NAME):$(VERSION)

test:
	args=$$(scripts/upstream.sh args ejabberd) && $(ENGINE) build $(BUILD_ARGS) $$args --target build -f ejabberd/Dockerfile .

# Our modules as files, for a server somebody keeps without us (scripts/modules.sh).
.PHONY: modules
modules:
	$(need_server)
	scripts/modules.sh $(server) $(ENGINE) $(IMAGE) $(or $(OUT),dist/$(server))

# A login with a FAST token, and the password change it may not make.
test-login: image
	ENGINE=$(ENGINE) tests/login.sh $(IMAGE)

# scripts/tls-sync.sh, the Telegram gateway's copy of the server's certificate, on
# the layouts a server keeps it in (one file, certbot's, several, ACME's).
test-tls-sync: image
	ENGINE=$(ENGINE) tests/tls-sync.sh $(IMAGE)

# The compose deployment with TLS_CERTS=acme, against a test ACME server (step-ca).
test-acme: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/acme.sh

# A push end to end on the compose deployment: mod_apush, apushd, real clients.
test-push: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push.sh

# fpush, Monal's push service, built from its source at the commit named in
# components/fpush/Dockerfile, for PUSH_SERVICE=fpush. ~10 min.
.PHONY: fpush-image
fpush-image:
	$(ENGINE) build $(BUILD_ARGS) -t $(or $(FPUSH_IMAGE),$(REGISTRY)/$(shell sed -n 's/^image_default=//p' components/fpush/component)) components/fpush

# Monal's push App Server, fpush, in apushd's place, and on another server, on any of
# the three servers (SERVER=), against stand-ins for Apple and Google
# (tests/push-fpush.sh). IMAGE is the server's. fpush is built from source the
# first time, ~10 min; then ~6 min for each of the two ways.
.PHONY: test-push-fpush
test-push-fpush:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-fpush.sh $(server) $(WAY)

# The program that keeps the uploads' content in S3 (UPLOAD_STORE=s3), built and
# tested from components/s3uploads/proxy. ~1 min.
.PHONY: s3uploads-image uploads-status uploads-to-s3 uploads-take uploads-confirm uploads-anew uploads-pass test-uploads-s3
s3uploads-image:
	$(ENGINE) build $(BUILD_ARGS) -t $(or $(S3UPLOADS_IMAGE),$(REGISTRY)/$(shell sed -n 's/^image_default=//p' components/s3uploads/component)) components/s3uploads

# What is where; move the files from before UPLOAD_STORE=s3; know the files a
# bucket holds (a lost volume, another program's bucket); what is missing here
# may go from the bucket too; the store is lost for good, begin with an empty
# one (docs/uploads.md, "In an S3 store").
uploads-status uploads-take uploads-confirm uploads-to-s3 uploads-anew uploads-pass:
	$(need_domain)
	$(need_env)
	@$(compose) exec -T s3uploads /s3uploads $(@:uploads-%=%) $(if $(filter uploads-to-s3,$@),$(RATE)) $(if $(filter uploads-anew,$@),$(LOST)) $(if $(filter uploads-pass,$@),$(COUNT))

# UPLOAD_STORE=s3 on a deployment of each server (SERVER=), with RustFS (tests/uploads-s3.sh).
# (With a Garage behind TLS: tests/uploads-s3-take.sh.)
test-uploads-s3:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) S3UPLOADS_IMAGE=$(S3UPLOADS_IMAGE) tests/uploads-s3.sh $(server)

# A deployment with SERVER=prosody as make env writes it: login, invitations,
# messages, rooms, uploads, a sealed push, a component, TURN, certificate
# reload and ACME, a restart; MUX and the Telegram gateway when their images
# are there (tests/prosody.sh). ~5 min.
.PHONY: test-prosody
test-prosody:
	$(MAKE) --no-print-directory image SERVER=prosody
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) \
	    DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) MAILHOST_IMAGE=$(MAILHOST_IMAGE) IMAGE=$(if $(filter command line environment,$(origin IMAGE)),$(IMAGE),$(REGISTRY)/anotherim-server-prosody:$(or $(VERSION),dev)) tests/prosody.sh

# The group rooms inside a Prosody deployment, as a person with a stock
# client meets them (tests/prosody-mux.sh). And
# Prosody by combination: which push modules, which of ours, one run each
# (tests/prosody-combos.sh).
.PHONY: test-prosody-mux test-prosody-combos test-prosody-alone test-ejabberd-alone
# Each of ejabberd/modules by itself on ProcessOne's own image; DRY=1: their .spec files and READMEs alone
test-ejabberd-alone:
	ENGINE=$(ENGINE) BASE=$(BASE) STORAGE="$(STORAGE)" DRY=$(DRY) tests/ejabberd-alone.sh $(MODULES)
test-prosody-alone:
	ENGINE=$(ENGINE) BASE=$(BASE) STORAGE="$(STORAGE)" tests/prosody-alone.sh $(MODULES)
test-prosody-mux:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/prosody-mux.sh $(ROOMS)
test-prosody-combos:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/prosody-combos.sh $(PUSH) $(OURS)

# Switching and updating
# (tests/switch.sh, update.sh; each file's head says what it checks). The parts' images come from the
# environment as the Makefile names them; OLD_IMAGE is the image a
# deployment runs before.
.PHONY: test-upload-quota test-upload-quota-cluster test-switch test-update test-alone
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

# The limit on failed logins, live from both sides: a client from a private
# address is never shut out, one from another is after 20 wrong passwords,
# for ten minutes (tests/fail2ban.sh; it waits those ten minutes once,
# WAIT=0 skips that).
.PHONY: test-fail2ban
test-fail2ban:
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) WAIT=$(WAIT) tests/fail2ban.sh

# A deployment on ejabberd as make env writes it, with the settings of
# SETTINGS (make env's own: SETTINGS="WITH_MUX=yes WITH_TELEGRAM=yes", ...;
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
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) MAILHOST_IMAGE=$(MAILHOST_IMAGE) \
	    IMAGE=$(if $(filter command line environment,$(origin IMAGE)),$(IMAGE),$(REGISTRY)/anotherim-server-openfire:$(or $(VERSION),dev)) tests/openfire.sh

# What a component learns by asking whether an account exists, and what the
# asking stores or wakes (tests/probe.sh). ~5 min.
test-probe: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/probe.sh

# The ways to have push side by side: our app's registration, a
# Conversations-like one and one with no form; with mod_apush, without it,
# on ProcessOne's image (tests/push-ways.sh). ~9 min.
test-push-ways: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-ways.sh

# Who, away from a group room (MUX), is rung by its messages and mentions,
# an encrypted channel's too (tests/push-mux.sh; WITH_MUX=yes). ~5 min.
test-push-mux: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/push-mux.sh

# Pushes to a phone whose connection went quiet without a goodbye (stream
# management, mod_apush's unacked check, mod_ping) and to an apushd that is away. ~5 min.
test-push-dead: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-dead.sh

# Guests: anonymous logins on the domain with WITH_MUX=yes, what a guest may do,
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

# The word a person gets when 80 and 95 per cent of the space for messages are used, on the server SERVER= names. ~5 min.
test-quota-words: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/quota-words.sh $(server)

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
# the bundled PostgreSQL joining by CLUSTER_SEED, a login on another node than the
# registration's (tests/cluster.sh). ~2 min.
test-cluster: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) POSTGRES_IMAGE=$(POSTGRES_IMAGE) tests/cluster.sh $(IMAGE)

# Two hosts of a cluster on one machine, each made as an operator makes one
# (make env ENABLE_CLUSTER=yes, make pg-schema for the operator's PostgreSQL,
# make up, status, dns, leave) in a copy of the repository of its own
# (tests/cluster-hosts.sh). ~3 min.
test-cluster-hosts: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) POSTGRES_IMAGE=$(POSTGRES_IMAGE) tests/cluster-hosts.sh $(IMAGE)

# A message on its way to somebody whose node is killed: made certain by
# holding the session still (tests/cluster-frozen.sh). ~5 min.
test-cluster-frozen: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) tests/cluster-frozen.sh $(IMAGE)

# Server pings: a client that stops answering is offline (or, with stream
# management, held for resumption and then offline) within minutes. ~4 min.
test-ping: image
	ENGINE=$(ENGINE) tests/ping.sh $(IMAGE)

# XEP-0494 client access management end to end: mod_client_access with real clients.
test-client-access: image
	ENGINE=$(ENGINE) tests/client-access.sh $(IMAGE)

# PostgreSQL stopped, and silent, under a running ejabberd or, with SERVER=prosody
# or openfire, another: what a login is told, that nobody is shut out for it and that
# Prosody runs on (tests/db-away.sh, tests/db-away-openfire.sh). ~14 min, Prosody ~2.
test-db-away: image
	ENGINE=$(ENGINE) $(if $(filter openfire,$(SERVER)),IMAGE=$(IMAGE) tests/db-away-openfire.sh,tests/db-away.sh $(if $(filter prosody,$(SERVER)),prosody,ejabberd) $(IMAGE))

# ejabberd stopped under load: it ends in its time, and what it had taken is
# kept, also for phones that are away (tests/stop.sh). ~3 min.
test-stop: image
	ENGINE=$(ENGINE) tests/stop.sh $(IMAGE)

# The admin API: the admin's OAuth token alone, no password, nothing for the
# loopback's address (tests/admin-api.sh). ~30 s.
test-admin-api: image
	ENGINE=$(ENGINE) tests/admin-api.sh $(IMAGE)

# The mail side, live, on each server (tests/mail.sh): a second mail server
# with a real Delta Chat beside it, on a network with no way out. The parts'
# images, RIG_TOOLS= an image with Delta Chat's core (else built: tests/mail/).
.PHONY: test-mail
test-mail:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) \
	    MAILHOST_IMAGE=$(MAILHOST_IMAGE) WEBMAIL_IMAGE=$(WEBMAIL_IMAGE) tests/mail.sh $(server)

# From deltagram 0.0.6 with mails in its queue, on ejabberd
# (tests/mail-old.sh): OLD_IMAGE, OLD_DELTAGRAM_IMAGE and OLD_REF, the tree
# they are run by.
.PHONY: test-mail-old
test-mail-old:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) \
	    MAILHOST_IMAGE=$(MAILHOST_IMAGE) OLD_IMAGE=$(OLD_IMAGE) OLD_DELTAGRAM_IMAGE=$(or $(OLD_DELTAGRAM_IMAGE),$(REGISTRY)/deltagram:0.0.6) tests/mail-old.sh

# The mail side without its images: the keys make env makes with a stand-in
# for postimeesd, compose config on the three servers, and make up's look
# into an old gateway's queue (tests/deltagram.sh). No server's image needed.
test-deltagram:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" tests/deltagram.sh

# An existing deployment goes on: state directories as master's make env
# (and, for Prosody, the commit it came with) made them, taken on by this
# tree's, compared file by file (tests/compat.sh). No image, no container. ~1 min.
# the servers a release offers, and that a deployment on another is left as it is (tests/offered.sh)
# (and every old name of a setting does what the new one does, at every goal: tests/old-names.sh)
.PHONY: test-offered test-old-names test-debian
test-debian:
	ENGINE=$(ENGINE) tests/debian.sh $(TESTS)
test-old-names:
	tests/old-names.sh
test-tools:
	tests/tools.sh
test-offered:
	tests/offered.sh

.PHONY: test-compat
test-compat:
	tests/compat.sh

# The group rooms' deployment without its image: make env WITH_MUX=yes, make dns,
# certs-selfsigned and compose config with compose/mux.yaml (tests/mux.sh).
test-mux:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/mux.sh

# LiveKit as a part of its own beside MUX (tests/livekit.sh); DRY=1 without starting anything, TACKY_SRC= two people in a call
.PHONY: test-livekit
test-livekit:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/livekit.sh $(server)

# The UnifiedPush server's deployment, dry (tests/ntfy.sh). No image.
.PHONY: test-ntfy test-setup
test-ntfy:
	COMPOSE="$(COMPOSE)" tests/ntfy.sh

# make setup from nothing to its end, live, on each server (tests/setup.sh)
test-setup:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/setup.sh $(server) $(ADMIN_USERNAME)

# Pushes through it, live, to a phone that hangs on it (tests/push-ntfy.sh)
.PHONY: test-push-ntfy
test-push-ntfy:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-ntfy.sh $(SERVER)

# One sign-on's settings on the three servers, dry (tests/sso-env.sh). ~1 min.
.PHONY: test-sso-env
test-sso-env:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" tests/sso-env.sh

# One sign-on live, with our own Keycloak; WITH=ldap: people from an OpenLDAP;
# WITH=dex: a provider of another make (tests/sso.sh). ~10 min.
.PHONY: test-sso
test-sso:
	$(ENGINE) build -q -t localhost/sso-ldap:test tests/sso/ldap
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) SSO_IMAGE=$(SSO_IMAGE) tests/sso.sh $(server) $(or $(WITH),keycloak)

# One sign-on in a cluster: three nodes, one connector (tests/sso-cluster.sh). ~10 min.
.PHONY: test-sso-cluster
test-sso-cluster:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) SSO_IMAGE=$(SSO_IMAGE) tests/sso-cluster.sh $(IMAGE)

# Megolm channels with real clients (tests/megolm.sh): WITH_MUX=yes and libtacky's device in MUX channels in Megolm mode
# (a text channel, a voice channel's chat); the server names no claim
# service, so the one-time keys are asked of the devices themselves, and one
# that is off is reached with its fallback key. IMAGE (the server's, default
# localhost/anotherim-server:latest), MUX_IMAGE (default localhost/mux:megolm-0),
# TACKY_SRC/TACKY_EXT (a built libtacky, by default ../libtacky and its
# _build/ext); nothing is built here.
test-megolm:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" $(if $(filter command line environment,$(origin IMAGE)),IMAGE=$(IMAGE)) \
	    COMPOSE_PROJECT_NAME=$(or $(COMPOSE_PROJECT_NAME),anotherim-megolm-rig) tests/megolm.sh

# The migration (docs/migrate.md): an ejabberd, a Prosody on PostgreSQL and
# one on files, filled with made-up data, into a cluster of two.
.PHONY: test-migrate test-migrate-hostile test-migrate-size test-migrate-page test-migrate-config test-migrate-rooms test-migrate-undo test-migrate-mnesia test-migrate-counts test-migrate-breaks
test-migrate:
	ENGINE=$(ENGINE) $(if $(SOURCES),SOURCES="$(SOURCES)") tests/migrate.sh $(IMAGE)

test-migrate-hostile:
	ENGINE=$(ENGINE) tests/migrate-hostile.sh $(IMAGE)

test-migrate-size:
	ENGINE=$(ENGINE) $(if $(MESSAGES),MESSAGES=$(MESSAGES)) tests/migrate-size.sh $(IMAGE)

test-migrate-page:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) tests/migrate-page.sh $(IMAGE)

test-migrate-config:
	tests/migrate-config.sh

test-migrate-rooms:
	tests/migrate-rooms.sh

test-migrate-undo:
	tests/migrate-undo.sh

test-migrate-mnesia:
	ENGINE=$(ENGINE) tests/migrate-mnesia.sh $(IMAGE)

test-migrate-counts:
	ENGINE=$(ENGINE) tests/migrate-counts.sh $(IMAGE)

# the database goes away in the middle of each command (STEPS=0: at every step)
test-migrate-breaks:
	ENGINE=$(ENGINE) $(if $(STEPS),STEPS=$(STEPS)) tests/migrate-breaks.sh $(IMAGE)

# Everything a deployment is, in state/<domain>/; secrets and keys are made
# once and kept (scripts/env.sh). Settings given on make's command line reach it.
# The settings given empty on this command line (WITH_NTFY=): those that are yes or no are no then. make alone can tell
# them from ones that stand empty in the caller's environment, which are not given (scripts/frame.sh, switches_given)
GIVEN_EMPTY = $(strip $(foreach v,$(sort $(shell awk -F= '/^yesno=|^switch=/ { print $$2 }' scripts/choices components/*/component; awk '/^[A-Z]/ { print $$1 }' scripts/old-names)),$(if $(findstring command,$(origin $v)),$(if $(strip $($v)),,$v))))
define choices_given
GIVEN_EMPTY='$(GIVEN_EMPTY)' SERVER=$(SERVER) TURN_IMAGE=$(TURN_IMAGE) RUSTFS_IMAGE=$(RUSTFS_IMAGE) \
	    DOMAIN=$(DOMAIN) IP=$(IP) TLS_CERTS=$(TLS_CERTS) WITH_TELEGRAM='$(WITH_TELEGRAM)' WITH_MAIL='$(WITH_MAIL)' \
	    WITH_MUX='$(WITH_MUX)' WITH_MATRIX='$(WITH_MATRIX)' WITH_SIP='$(WITH_SIP)' SIP_IMAGE=$(if $(filter command line environment,$(origin SIP_IMAGE)),$(SIP_IMAGE)) ENGINE=$(ENGINE) REGISTRY=$(REGISTRY) \
	    IMAGE=$(if $(filter command line environment,$(origin IMAGE)),$(IMAGE)) IMAGE_DEFAULT=$(IMAGE) \
	    APUSHD_IMAGE=$(if $(filter command line environment,$(origin APUSHD_IMAGE)),$(APUSHD_IMAGE)) APUSHD_IMAGE_DEFAULT=$(APUSHD_IMAGE) \
	    TACKYGRAM_IMAGE=$(if $(filter command line environment,$(origin TACKYGRAM_IMAGE)),$(TACKYGRAM_IMAGE)) \
	    DELTAGRAM_IMAGE=$(if $(filter command line environment,$(origin DELTAGRAM_IMAGE)),$(DELTAGRAM_IMAGE)) MAILHOST_IMAGE=$(if $(filter command line environment,$(origin MAILHOST_IMAGE)),$(MAILHOST_IMAGE)) WEBMAIL_IMAGE=$(if $(filter command line environment,$(origin WEBMAIL_IMAGE)),$(WEBMAIL_IMAGE)) MATRIGRAM_IMAGE=$(MATRIGRAM_IMAGE) MUX_IMAGE=$(if $(filter command line environment,$(origin MUX_IMAGE)),$(MUX_IMAGE)) \
	    POSTGRES_IMAGE=$(POSTGRES_IMAGE)
endef
env:
	$(need_domain)
	$(need_ip)
	$(choices_given) scripts/env.sh

# A new deployment, from its choices to the running server and its
# administrator, once (scripts/setup.sh says how).
setup:
	$(need_domain)
	$(need_ip)
	@$(choices_given) IP6=$(IP6) COMPOSE="$(COMPOSE)" scripts/setup.sh

# The zone the server needs, to paste into the domain's (scripts/dns.sh, which
# says what is in it; a part adds its names by its description).
dns:
	$(need_domain)
	$(need_ip)
	@DOMAIN=$(DOMAIN) IP=$(IP) IP6=$(IP6) NODES='$(NODES)' UPLOAD_URL='$(UPLOAD_URL)' SERVER=$(SERVER) GIVEN_EMPTY='$(GIVEN_EMPTY)' scripts/dns.sh zone

# What the deployment needs of DNS, its ports and its certificate, against
# what is there (scripts/check.sh, which says what is asked and of whom): ok, WRONG
# or not checkable, a line each; fails when a line is WRONG.
.PHONY: check test-check
check:
	$(need_domain)
	@[ ! -f $(STATE)/compose.env ] || DOMAIN=$(DOMAIN) scripts/gone.sh
	@DOMAIN=$(DOMAIN) IP=$(IP) IP6=$(IP6) NODES='$(NODES)' UPLOAD_URL='$(UPLOAD_URL)' ENGINE=$(ENGINE) GIVEN_EMPTY='$(GIVEN_EMPTY)' scripts/dns.sh check; rc=$$?; \
	if grep -qx ENABLE_CLUSTER=1 $(STATE)/compose.env 2>/dev/null; then \
	    echo "--- the cluster, as this host's node sees it"; \
	    $(compose) exec -T ejabberd ejabberdctl list_cluster_detailed | scripts/cluster.sh || rc=1; \
	    $(compose) exec -T ejabberd ejabberdctl status >/dev/null || { $(compose) exec -T ejabberd ejabberdctl status | sed -n '3,$$s/^/WRONG  /p'; rc=1; }; \
	    scripts/once.sh $(STATE) $(compose) exec -T ejabberd || rc=1; \
	fi; exit $$rc

# make check against a stand-in resolver and stand-in ports (tests/check.sh). No image, no network.
test-check:
	tests/check.sh

# Federation with all, a list and nobody beside two other servers under a test CA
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
.PHONY: test-captcha test-captcha-image
test-captcha:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/captcha.sh $(server)

# The same by a picture, CAPTCHA_TYPE=image (tests/captcha-image.sh). OLD_IMAGE: a server's without it. ~9 min.
test-captcha-image:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) OLD_IMAGE=$(OLD_IMAGE) tests/captcha-image.sh $(server)

# A deleted account's name given to somebody else: what is found (tests/heir.sh).
.PHONY: test-heir
test-heir:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/heir.sh $(server)

# Following a room, MUC/Sub (tests/follow.sh); SERVER=prosody for the other.
.PHONY: test-follow
test-follow:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/follow.sh $(server)

# Who may register, live: every way of REGISTRATION_VIA, whose address counts
# as the operator's network, guests on and off (tests/registration.sh). With
# Docker on a machine of its own: tests/docker.sh run tests/registration.sh. ~8 min.
.PHONY: test-registration
test-registration:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/registration.sh $(server)

# DOMAINS: what make env writes and refuses, a zone a domain, the
# quota's exempt file (tests/domains.sh; dry, no image). LIVE=1 with IMAGE
# and APUSHD_IMAGE brings two domains up on ejabberd.
.PHONY: test-domains
test-domains:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" LIVE=$(LIVE) $(if $(LIVE),IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE)) tests/domains.sh

# WITH_MUX no or yes: what make env writes and refuses, the zone, make show
# (tests/rooms.sh; dry, no image). LIVE=1 with IMAGE, APUSHD_IMAGE and
# MUX_IMAGE brings the deployment up with WITH_MUX=yes. SERVER=prosody for Prosody.
.PHONY: test-rooms
test-rooms:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" LIVE=$(LIVE) $(if $(LIVE),IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE)) tests/rooms.sh $(server)

# A part added as a directory, docs/components.md's example, in a copy of
# the tree (tests/component.sh). No image.
.PHONY: test-component test-rustfs nextcloud-image nextcloud-publish test-nextcloud test-nextcloud-web test-nextcloud-uploads test-nextcloud-cluster
# The store of the parts that keep files, each key and its bucket (tests/rustfs.sh). DRY=1: no image.
test-rustfs:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" DRY=$(DRY) tests/rustfs.sh
test-component:
	tests/component.sh
	tests/out-of-standard.sh
	tests/upstream.sh

# Nextcloud (WITH_NEXTCLOUD=yes, a trial): the program that asks the XMPP server
# for a password; Nextcloud's own image is the official one. The test takes
# the server's image as given, SERVER=prosody or openfire for the others;
# DRY=1 is make env's part alone, SHORT=1 up, sign-in and three files.
nextcloud-image:
	$(ENGINE) build $(BUILD_ARGS) -t $(NEXTCLOUD_SIGNIN_IMAGE) components/nextcloud/signin
nextcloud-publish:
	$(ENGINE) push $(NEXTCLOUD_SIGNIN_IMAGE)
test-nextcloud:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" DRY=$(DRY) SHORT=$(SHORT) MEASURE=$(MEASURE) $(if $(DRY),,IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE)) tests/nextcloud.sh $(server)
test-nextcloud-web:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/nextcloud-web.sh $(server)
# beside the chat's files in one store: S3UPLOADS_IMAGE= too
test-nextcloud-uploads:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) S3UPLOADS_IMAGE=$(S3UPLOADS_IMAGE) NEXTCLOUD_SIGNIN_IMAGE=$(NEXTCLOUD_SIGNIN_IMAGE) tests/nextcloud-uploads.sh $(server)
test-nextcloud-cluster:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" APUSHD_IMAGE=$(APUSHD_IMAGE) NEXTCLOUD_SIGNIN_IMAGE=$(NEXTCLOUD_SIGNIN_IMAGE) tests/nextcloud-cluster.sh $(IMAGE)

# What there is to choose; with DOMAIN, what that deployment is (scripts/show.sh).
.PHONY: show
show:
	@DOMAIN=$(DOMAIN) ENGINE=$(ENGINE) REGISTRY=$(REGISTRY) IMAGE_DEFAULT=$(IMAGE) APUSHD_IMAGE_DEFAULT=$(APUSHD_IMAGE) scripts/show.sh

certs-selfsigned:
	$(need_domain)
	@[ ! -f $(STATE)/compose.env ] || DOMAIN=$(DOMAIN) scripts/gone.sh
	mkdir -p $(STATE)/certs
	chmod 0700 $(STATE)
	printf '%s\n' '[req]' 'distinguished_name=dn' '[dn]' \
	    '[ca]' 'basicConstraints=critical,CA:TRUE,pathlen:0' 'keyUsage=critical,keyCertSign,cRLSign' 'subjectKeyIdentifier=hash' \
	    '[leaf]' 'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature' 'extendedKeyUsage=serverAuth' \
	    'subjectKeyIdentifier=hash' 'authorityKeyIdentifier=keyid' \
	    "subjectAltName=$$(DOMAIN=$(DOMAIN) scripts/dns.sh certnames all | sed 's/^/DNS:/; s/ /,DNS:/g')" > $(STATE)/certs/ext.tmp
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 -config $(STATE)/certs/ext.tmp -extensions ca \
	    -subj "/O=$(DOMAIN)/CN=make certs-selfsigned" -keyout $(STATE)/certs/cakey.tmp -out $(STATE)/ca.pem 2>/dev/null
	openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -config $(STATE)/certs/ext.tmp \
	    -subj "/CN=$(DOMAIN)" -keyout $(STATE)/certs/key.tmp -out $(STATE)/certs/csr.tmp 2>/dev/null
	openssl x509 -req -in $(STATE)/certs/csr.tmp -CA $(STATE)/ca.pem -CAkey $(STATE)/certs/cakey.tmp -set_serial 0x$$(openssl rand -hex 8) \
	    -days 365 -extfile $(STATE)/certs/ext.tmp -extensions leaf -out $(STATE)/certs/cert.tmp 2>/dev/null
	cat $(STATE)/certs/cert.tmp $(STATE)/ca.pem $(STATE)/certs/key.tmp > $(STATE)/certs/server.pem
	rm -f $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp $(STATE)/certs/cakey.tmp $(STATE)/certs/csr.tmp $(STATE)/certs/ext.tmp
	chmod 0644 $(STATE)/certs/server.pem
	@echo "make certs-selfsigned: state/$(DOMAIN)/certs/server.pem, good for a year; an app that is to trust it is given state/$(DOMAIN)/ca.pem"

# ejabberd/sql/ into the PostgreSQL (ejabberd/sql/init.sh; each file
# idempotent): the bundled one through its service (its first start did
# it already; again after an update that adds a file), the operator's
# (SQL_HOST) from this host with psql in POSTGRES_IMAGE, the password from
# secrets.env, before ejabberd first starts on it. Prosody makes its tables
# itself.
pg-schema:
	$(need_domain)
	$(need_env)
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

# First, scripts/up.sh: an image that does not know a setting the deployment relies
# on (ENABLE_FEDERATION=no on an older image) is not started. The containers of a
# part that make env turned off are taken away (--remove-orphans: compose
# alone would leave them running, and on podman they keep the server's
# container from being made anew), which the line before says; a volume is
# never touched. Each container has a network of its own, so a server made
# anew is compose's to replace alone. Where one shares the server's network
# (a component of the operator's own may) an engine may refuse to remove the
# server's container ('has dependent containers which must be removed before
# it'), and compose up alone ended there with an error: such a deployment is
# taken down first and all of it started again, those that share the network
# before the rest: compose/ejabberd.yaml no longer says that they do, so compose
# would take them away in any order and meet the same error. Before that
# taking down, the images that are not on the machine are fetched: a name
# mistyped or a registry away then leaves the old containers running (the
# engine is asked, not compose, which asks for a :latest that is here too). Then,
# with TLS_CERTS=acme, once ejabberd has started: the certificate for the domain
# and conference.<domain>, asked for when ejabberd holds none for one of
# them (a fresh database volume: scripts/ask-cert.sh); it is kept there
# and ejabberd renews it. With SERVER=prosody the service acme asks by
# itself, and Prosody (Openfire) starts once it has one.
up:
	$(need_domain)
	$(need_env)
	@DOMAIN=$(DOMAIN) ENGINE=$(ENGINE) REGISTRY=$(REGISTRY) scripts/up.sh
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
	    echo "make up: $(server)'s container is made anew, and some of this deployment's containers share its network: all of them are stopped first and started again; volumes are not touched"; \
	    shared=$$(for i in $$($(compose) ps -aq); do $(ENGINE) inspect -f '{{.HostConfig.NetworkMode}} {{.Id}}' $$i; done | sed -n 's/^container:[^ ]* //p'); \
	    $(ENGINE) stop $$shared >/dev/null && $(ENGINE) rm $$shared >/dev/null; \
	    $(compose) down --remove-orphans; \
	fi
	$(compose) up -d --remove-orphans
	@if grep -qx TLS_CERTS=acme $(STATE)/compose.env && [ $(server) != ejabberd ]; then \
	    echo "make up: the service acme asks for the certificate, and $(server) starts once it is there (make logs)"; \
	elif grep -qx TLS_CERTS=acme $(STATE)/compose.env; then \
	    COMPOSE='$(compose)' scripts/ask-cert.sh $$(DOMAIN=$(DOMAIN) scripts/dns.sh certnames); \
	fi

# The deployment's images fetched anew from their registries, then make up:
# how a deployment gets a newer image of a tag that moves (a release line's:
# mux:0.4, tackygram:0.7, apushd:0.6; an exact tag such as mux:0.4-rc9, and the server's release tag never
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
	@rc=0; $(compose) exec -T $(server) $(server)ctl status || rc=$$?; \
	$(if $(filter-out ejabberd,$(server)),,$(compose) exec -T ejabberd ejabberdctl list_cluster || rc=1;) \
	if grep -qx ENABLE_CLUSTER=1 $(STATE)/compose.env 2>/dev/null; then \
	    echo "--- the cluster, as this host's node sees it"; \
	    $(compose) exec -T ejabberd ejabberdctl list_cluster_detailed | scripts/cluster.sh || rc=1; \
	    scripts/once.sh $(STATE) $(compose) exec -T ejabberd || rc=1; \
	fi; \
	DOMAIN=$(DOMAIN) scripts/status.sh $(compose) || rc=1; exit $$rc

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
	@node=$$(sed -n 's/^CLUSTER_NODE=//p' $(STATE)/compose.env); \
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
	$(if $(CLUSTER_NODE),,$(error CLUSTER_NODE=... is the lost node's private address$(if $(NODE), (NODE is its old name))))
	$(if $(findstring command,$(origin NODE)),$(error NODE is the old name of CLUSTER_NODE$(comma) and both are given: leave NODE out))
	@! grep -qxF 'CLUSTER_NODE=$(CLUSTER_NODE)' $(STATE)/compose.env || { echo "make forget: $(CLUSTER_NODE) is this host's own node: make leave"; exit 1; }
	@run=$$($(compose) exec -T ejabberd ejabberdctl list_cluster) || { echo "make forget: this host's node does not answer"; exit 1; }; \
	! printf '%s\n' "$$run" | tr -d "'\r" | grep -qxF 'ejabberd@$(CLUSTER_NODE)' || { echo "make forget: ejabberd@$(CLUSTER_NODE) runs: make leave on its own host"; exit 1; }
	$(compose) exec -T ejabberd ejabberdctl leave_cluster 'ejabberd@$(CLUSTER_NODE)'

# The web client (WITH_WEB=yes) in a real browser, two people, on networks without a
# way out: BROWSER_IMAGE, an image with node and chromium (tests/web.sh). ~4 min.
.PHONY: test-web
test-web:
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) BROWSER_IMAGE=$(BROWSER_IMAGE) tests/web.sh $(server)
