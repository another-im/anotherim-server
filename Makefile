# anotherim-server: ejabberd (upstream's master at a pinned commit, with the
# patches master lacks; ejabberd/Dockerfile) with the organisation's modules,
# the push daemon beside it and, when wanted, the Telegram gateway, the Delta Chat
# gateway, the people directory and the group rooms (MUX), run by compose
# (docker or podman). One image and one configuration everywhere; a
# deployment is its environment, which `make env` writes into
# state/<domain>/ (README.md).
#
#   make image                         the server's image (its eunit suites run in the build)
#   make publish                       push it to the registry (apushd's image is apushd's repository's)
#   make directory-image | directory-publish    the people directory's image: libtacky's
#                                      tackyd built at LIBTACKY_REF, directory/component/
#                                      appended (directory/Dockerfile)
#   make directory-test [LIBTACKY=...] [SUITES=test_x.tcl]   the directory's unit suites
#                                      in libtacky's build image, against a built checkout
#   make test                          the image's build, stopping at the test stage (eunit)
#   make test-login | test-guests | test-tls-sync | test-acme | test-push | test-push-dead | test-schedule | test-ping | test-client-access | test-matrix | test-tombstones | test-admin-api | test-pep-quota
#                                      live tests of the image (tests/)
#   make test-push-public              live: push.<domain> as the App Server of a stock ejabberd's and a
#                                      Prosody's accounts over federation (tests/push-public.sh; also a rig)
#   make module-deb                    mod_apush (+mod_apush_muc), mod_component_iq, mod_schedule, mod_client_access, mod_guests, mod_tombstones (+its two backends), mod_asip (+its five helper beams), mod_megolm, mod_pep_quota, the Matrix gateway fork and ejabberd-patch-captcha-pow (the patched ejabberd_captcha, mod_register_web, mod_muc_room, mod_muc, mod_muc_opt, mod_privilege, mod_stream_mgmt, ejabberd_auth_anonymous, mod_register, mod_last, mod_auth_fast, mod_scram_upgrade, mod_roster, mod_pubsub, the release's modules on mod_muc_room.hrl, the header; the xmpp library's xmpp, xmpp_config, xmpp_sasl_anonymous, xmpp_stream_in) as eleven .debs for ProcessOne's ejabberd 26.09-1
#   make test-cluster                  live: mod_schedule on a two-node cluster of the image
#   make test-sip                      live: mod_asip in ejabberd 26.09 with a real FreeSWITCH registered over
#                                      TLS, calls both ways (tests/sip/; needs libtacky's dist/tackyd, LIBTACKY)
#   make test-module-deb               live: the .debs installed beside ProcessOne's ejabberd 26.09-1 .deb, loaded and used
#   make test-matrix-deb               live: the Matrix gateway's .deb on ProcessOne's ejabberd 26.09-1 .deb, federating
#   make test-megolm                   live: Megolm MUX channels with libtacky's device, matrix-nio and Element Web
#   make env DOMAIN=chat.example IP=203.0.113.7 [CERTS=acme] [FCM_KEY=firebase-key.json]
#            [TACKYGRAM=1 TG_API_ID=... TG_API_HASH=...] [DIRECTORY=1 DIRECTORY_COUNTRY_CODE=372]
#            [DELTAGRAM=1 [LEGACY_MX=host[:port]] [SMARTHOST='host:port [user:pass]']]
#            [PUBLIC_PUSH=1 PUBLIC_PUSH_DENY=...] [MUX=1] [MATRIX_GW=1]   (MUC2=1 still read, with a warning, for one release) (rename-mux:keep)
#            [UP_GATEWAY=1 [UP_GATEWAY_OPEN=1] [UP_GATEWAY_DENY=...] [UP_GATEWAY_PORT=8091] [UP_GATEWAY_URL=https://...]]
#                                      state/<domain>/, by env.sh, which lists every setting
#   make directory-import DOMAIN=... CSV=registry.csv
#                                      a registry (jid,name,phone,code) into the running directory
#   make dns DOMAIN=chat.example IP=203.0.113.7 [IP6=2001:db8::7] [DELTAGRAM=1]
#                                      state/<domain>/dns.zone: the records the domain needs
#                                      (with DELTAGRAM=1 the mail records too: MX, SPF, DKIM, DMARC)
#   make test-deltagram                make env DELTAGRAM=1 and make dns with a stand-in gateway
#                                      image, and compose config with its file (tests/deltagram.sh)
#   make test-mux                     make env MUX=1 (and MUC2=1, the old name), make dns and compose config with compose.mux.yaml; (rename-mux:keep)
#                                      with MUX_IMAGE present, the overlay up for real (tests/mux.sh)
#   make test-up-gateway               live: the UnifiedPush gateway (UP_GATEWAY=1): a distributor registers
#                                      over XMPP, pushes POSTed to its endpoint reach it (tests/up-gateway.sh;
#                                      APUSHD_IMAGE an apushd with the gateway)
#   make certs-selfsigned DOMAIN=...   state/<domain>/certs/server.pem, for trying things out
#   make up | down | logs | status DOMAIN=...   (up with CERTS=acme: the certificate, once)
#
# IP is the server's public IPv4 address: the TURN relay's, the bytestreams
# proxy's streamhost, and the zone's.
# CERTS is files (the default: PEM files you put in state/<domain>/certs) or
# acme (Let's Encrypt by ejabberd itself). TACKYGRAM=1 adds the Telegram
# gateway as telegram.<domain>, DELTAGRAM=1 the Delta Chat gateway as
# delta.<domain> (the domain's mail on port 25), DIRECTORY=1 the people
# directory as people.<domain>, MUX=1 the group rooms as mux.<domain>,
# which other servers reach too, and anonymous logins on the domain for
# their guests. UP_GATEWAY=1 adds the UnifiedPush gateway as up.<domain>
# (apushd's second component; its HTTP endpoint on the host's loopback for
# your TLS proxy), UP_GATEWAY_OPEN=1 opens it to other servers' accounts.
# MATRIX_GW=1 turns the Matrix gateway on (off by default:
# ejabberd/matrix-gw.yml, 8448 published). PUBLIC_PUSH=1 (kept) opens push.<domain> to
# other servers' accounts. For both make dns then lists the name's records,
# certs-selfsigned always names it, and make up with CERTS=acme asks for it
# too; make dns and make up know either from compose.env when not given. The other settings (POW_DIFFICULTY, REGISTRATION_TIMEOUT,
# UPLOAD_URL, ACME_URL, the iOS and Android push keys, the gateway's API
# credentials, calls and HTTPS port, the directory's country code, DIRECTORY_LOCAL_ONLY,
# DIRECTORY_SELF_PHONE and DIRECTORY_SELF_CODE, the Delta Chat gateway's
# LEGACY_MX and SMARTHOST) are given the same way and
# are described in env.sh and the README.
.PHONY: image publish directory-image directory-publish directory-import directory-test module-deb test-module-deb test-matrix-deb test test-login test-guests test-tombstones test-tls-sync test-deltagram test-mux test-acme test-push test-push-public test-push-dead test-up-gateway test-schedule test-ping test-offline test-cluster test-client-access test-admin-api test-pep-quota test-sip test-matrix test-megolm env dns certs-selfsigned up down logs status
ENGINE   ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
COMPOSE  ?= $(ENGINE) compose
REGISTRY ?= dev.another.im/another-im
IMAGE        ?= $(REGISTRY)/anotherim-server:latest
APUSHD_IMAGE ?= $(REGISTRY)/apushd:latest
TACKYGRAM_IMAGE ?= $(REGISTRY)/tackygram:latest
DELTAGRAM_IMAGE ?= $(REGISTRY)/deltagram:latest
DIRECTORY_IMAGE ?= $(REGISTRY)/people-directory:latest
MUX_IMAGE ?= $(REGISTRY)/mux:0.2
STATE   = $(CURDIR)/state/$(DOMAIN)
# The Matrix gateway fork's version stamp: its last commit (+dirty when its
# files are changed and not committed), in federation/v1/version.
MATRIX_GW_STAMP := $(shell git log -1 --format=%h -- ejabberd/modules/mod_matrix_gw 2>/dev/null)$(shell git diff --quiet HEAD -- ejabberd/modules/mod_matrix_gw 2>/dev/null || echo .dirty)
# apt in the build's RUN steps sees no half-million descriptor table (tests/module-deb.sh)
BUILD_ARGS = --build-arg MATRIX_GW_STAMP=$(or $(MATRIX_GW_STAMP),unknown) --ulimit nofile=1024:4096
# The Delta Chat gateway (DELTAGRAM=1): the mail kept for an older MX and
# the smarthost; given (empty too) they replace deltagram/env's, else kept.
DELTAGRAM ?=
LEGACY_MX ?=
SMARTHOST ?=
need_domain = $(if $(DOMAIN),,$(error DOMAIN=<the XMPP domain> is required))
need_ip     = $(if $(IP),,$(error IP=<the server's public IPv4 address> is required))
need_env    = $(if $(wildcard $(STATE)/compose.env),,$(error no $(STATE)/compose.env: make env DOMAIN=$(DOMAIN) IP=... first))
compose     = $(COMPOSE) --env-file $(STATE)/compose.env
# PUBLIC_PUSH as given, else as make env kept it
public_push = $(or $(PUBLIC_PUSH),$(shell sed -n 's/^PUBLIC_PUSH=//p' $(STATE)/compose.env 2>/dev/null))
# MUX as given, else 1 when make env wrote it into compose.env
# rename-mux:keep-begin (MUC2 as well, the old name, for one release)
mux = $(or $(MUX),$(MUC2),$(shell grep -q '^MUX_IMAGE=' $(STATE)/compose.env 2>/dev/null && echo 1))
# rename-mux:keep-end
# UP_GATEWAY as given, else 1 when make env wrote it into compose.env; its
# OPEN the same way (the gateway's federation: make dns's SRV, the certificate)
up_gateway = $(or $(UP_GATEWAY),$(shell grep -q '^UP_GATEWAY=1' $(STATE)/compose.env 2>/dev/null && echo 1))
up_open = $(or $(UP_GATEWAY_OPEN),$(shell sed -n 's/^UP_GATEWAY_OPEN=//p' $(STATE)/compose.env 2>/dev/null))

image:
	$(ENGINE) build $(BUILD_ARGS) -t $(IMAGE) -f ejabberd/Dockerfile .

# `$(ENGINE) login dev.another.im` first. apushd's image is its repository's.
publish:
	$(ENGINE) push $(IMAGE)

# The people directory's image builds libtacky's tackyd from its source and
# appends directory/component/ to it: LIBTACKY_REF and LIBTACKY_GIT, when
# given, replace directory/Dockerfile's.
directory-image:
	$(ENGINE) build -t $(DIRECTORY_IMAGE) $(if $(LIBTACKY_REF),--build-arg LIBTACKY_REF=$(LIBTACKY_REF)) \
	    $(if $(LIBTACKY_GIT),--build-arg LIBTACKY_GIT=$(LIBTACKY_GIT)) directory

directory-publish:
	$(ENGINE) push $(DIRECTORY_IMAGE)

# A registry into the running directory, all or nothing (README.md, "People directory").
directory-import:
	$(need_domain)
	$(need_env)
	$(if $(CSV),,$(error CSV=<the registry, jid,name,phone,code> is required))
	$(compose) exec -T directory people-directory import - < $(CSV)

# The directory's unit suites (directory/tests/run.tcl) in libtacky's build
# image (its docker/run.sh), against LIBTACKY, a built libtacky checkout
# (default ../libtacky: its tacky/, _build/ext and tests/client's fakepeer);
# this checkout is mounted beside it, and DIRECTORY_RUN_EXTRA adds mounts
# (a worktree whose _build is a symlink needs its target).
DIRECTORY_LIBTACKY = $(abspath $(or $(LIBTACKY),../libtacky))
directory-test:
	cd $(DIRECTORY_LIBTACKY) && LIBTACKY_RUN_ARGS="-v $(CURDIR):$(CURDIR) $(DIRECTORY_RUN_EXTRA)" \
	    docker/run.sh bash -c 'DIRECTORY_LIBTACKY=/src tclsh9.0 $(CURDIR)/directory/tests/run.tcl $(SUITES)'

test:
	$(ENGINE) build $(BUILD_ARGS) --target build -f ejabberd/Dockerfile .

# The modules as .debs under dist/, for an ejabberd installed from
# ProcessOne's 26.09-1 .deb that does not run this image: ejabberd-mod-apush
# (mod_apush with mod_apush_muc), ejabberd-mod-component-iq,
# ejabberd-mod-schedule, ejabberd-mod-client-access, ejabberd-mod-asip
# (mod_asip with its call machine, registrar and translators),
# ejabberd-mod-matrix-gw and ejabberd-patch-captcha-pow (the patched
# ejabberd_captcha, mod_register_web, mod_muc_room, mod_muc, mod_muc_opt, mod_privilege,
# the release's other modules built on mod_muc_room.hrl and the header, over
# the release's, by dpkg-divert; mod_stream_mgmt, ejabberd_config and the
# option modules, mod_auth_fast, mod_scram_upgrade, mod_roster and mod_pubsub among them, and the
# xmpp library's xmpp, xmpp_config, xmpp_sasl_anonymous and xmpp_stream_in
# in its own ebin), each the build stage's beams (compiled with the release's
# erl, eunit passed) beside the release's own modules (the Matrix gateway's
# in a directory of its own, first on the code path by -pa), depending on
# exactly ejabberd 26.09-1; the configuration each needs is in its README
# (ejabberd/module-deb.sh). make test-matrix-deb installs the Matrix
# gateway's on the release as ProcessOne ships it and asks it its
# federation version, and with IMAGE given (make test-matrix-deb IMAGE=...)
# runs the rig's block 1 and its e2e-keys block on that image with the packages
# in place of its own beams.
module-deb:
	ejabberd/module-deb.sh $(ENGINE) dist

# The .debs of make module-deb beside ProcessOne's own ejabberd .deb (tests/module-deb.sh).
test-module-deb: module-deb
	ENGINE=$(ENGINE) FROM_DEBS=$(FROM_DEBS) tests/module-deb.sh

test-matrix-deb: module-deb
	ENGINE=$(ENGINE) $(if $(filter command line environment,$(origin IMAGE)),IMAGE=$(IMAGE)) \
	    COMPOSE_PROJECT_NAME=$(or $(COMPOSE_PROJECT_NAME),anotherim-matrix-rig) tests/matrix-deb.sh dist

# A login with a FAST token, and the password change it may not make; and
# the people directory when DIRECTORY_IMAGE is there (make directory-image).
test-login: image
	ENGINE=$(ENGINE) DIRECTORY_IMAGE=$(DIRECTORY_IMAGE) tests/login.sh $(IMAGE)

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
# as a rig for libtacky's and apushd's own tests and prints where it is. ~2 min.
test-push-public: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-public.sh

# Pushes to a phone whose connection went quiet without a goodbye (stream
# management, mod_apush's unacked check, mod_ping) and to an apushd that is away. ~5 min.
test-push-dead: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push-dead.sh

# The UnifiedPush gateway end to end (tests/up-gateway.sh): make env
# UP_GATEWAY=1, a distributor registering at up.<domain> over XMPP, pushes
# POSTed to its endpoint reaching it, the limits, a revocation kept across a
# restart. APUSHD_IMAGE must be an apushd with the gateway. ~1 min.
test-up-gateway: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/up-gateway.sh

# Guests: anonymous logins on the domain with MUX=1, what a guest may do,
# everything of it gone when it leaves; the accounts' logins and
# registration as before; with MUX_IMAGE a channel of the group rooms. ~1 min.
test-guests: image
	ENGINE=$(ENGINE) MUX_IMAGE=$(MUX_IMAGE) tests/guests.sh $(IMAGE)

# Deleted usernames end to end: mod_tombstones with real clients registering in band.
test-tombstones: image
	ENGINE=$(ENGINE) tests/tombstones.sh $(IMAGE)

# The PEP quota end to end: mod_pep_quota to the byte, with real stanzas.
test-pep-quota: image
	ENGINE=$(ENGINE) tests/pep-quota.sh $(IMAGE)

# Scheduled messages end to end: mod_schedule with real clients, a restart in between.
test-schedule: image
	ENGINE=$(ENGINE) tests/schedule.sh $(IMAGE)

# Offline delivery past max_user_offline_messages: an archived message is
# never bounced as "offline message queue is full" (anotherim-server#3). ~30 s.
test-offline: image
	ENGINE=$(ENGINE) tests/offline.sh $(IMAGE)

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

# Two nodes of the image as one ejabberd cluster: mod_schedule sends each item once.
test-cluster: image
	ENGINE=$(ENGINE) tests/cluster.sh $(IMAGE)
# The Delta Chat gateway's deployment without its image: make env
# DELTAGRAM=1 with a stand-in for postimeesd, make dns, and compose config
# with compose.deltagram.yaml (tests/deltagram.sh). No ejabberd image needed.
test-deltagram:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" tests/deltagram.sh

# The group rooms' deployment without its image: make env MUX=1, make dns,
# certs-selfsigned and compose config with compose.mux.yaml (tests/mux.sh).
test-mux:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) MUX_IMAGE=$(MUX_IMAGE) tests/mux.sh

# Matrix federation through the gateway fork (mod_matrix_gw), against a
# Synapse under a test CA, both sides driven by the rig's clients (tests/matrix/).
test-matrix: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) COMPOSE_PROJECT_NAME=$(or $(COMPOSE_PROJECT_NAME),anotherim-matrix-rig) tests/matrix.sh

# Megolm channels with real clients (tests/megolm.sh): the Matrix rig with
# MUX beside the server and libtacky's device in MUX channels in Megolm mode
# (a text channel, a voice channel's chat), the one-time keys claimed
# through mod_megolm. IMAGE (the server's, default
# localhost/anotherim-server:latest), MUX_IMAGE (default localhost/mux:megolm-0),
# TACKY_SRC/TACKY_EXT (a built libtacky, by default ../libtacky and its
# _build/ext, checked by tests/matrix.sh); nothing is built here.
test-megolm:
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" $(if $(filter command line environment,$(origin IMAGE)),IMAGE=$(IMAGE)) \
	    COMPOSE_PROJECT_NAME=$(or $(COMPOSE_PROJECT_NAME),anotherim-megolm-rig) tests/megolm.sh

# The phone gateway end to end at the signalling level: libtacky's ejabberd
# rig (the stock 26.09 image) with mod_asip's beams of this tree and an
# ejabberd_sip TLS listener, a real FreeSWITCH 1.11 registering over TLS as
# its PBX, and scripted XMPP devices calling numbers and called from it,
# every outcome both ways (tests/sip/sip.sh). LIBTACKY is libtacky's built
# checkout (default ../libtacky: its dist/tackyd runs the devices). One
# FreeSWITCH lane at a time per machine (a lock in /tmp). ~3 min.
test-sip:
	ENGINE=$(ENGINE) $(if $(LIBTACKY),LIBTACKY=$(LIBTACKY)) tests/sip/sip.sh

# Everything a deployment is, in state/<domain>/; secrets and keys are made
# once and kept (env.sh). Settings given on make's command line reach it.
env:
	$(need_domain)
	$(need_ip)
# rename-mux:keep-begin (MUC2 passed on, the old name, for one release)
	DOMAIN=$(DOMAIN) IP=$(IP) CERTS=$(CERTS) TACKYGRAM=$(TACKYGRAM) DELTAGRAM=$(DELTAGRAM) \
	    DIRECTORY=$(DIRECTORY) MUX=$(MUX) MUC2=$(MUC2) MATRIX_GW=$(MATRIX_GW) UP_GATEWAY=$(UP_GATEWAY) ENGINE=$(ENGINE) \
	    IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE) \
	    DELTAGRAM_IMAGE=$(DELTAGRAM_IMAGE) DIRECTORY_IMAGE=$(DIRECTORY_IMAGE) MUX_IMAGE=$(MUX_IMAGE) ./env.sh
# rename-mux:keep-end

# The zone the server needs, to paste into the domain's: the host and the
# MUC service, the SRV records clients, servers and calls look up; with
# DELTAGRAM=1 the domain's mail too: the MX (this host, whose A/AAAA are
# above), SPF, the DKIM key make env made (its record as dkim-keygen printed
# it, a whole line or the TXT value alone), DMARC, and the PTR to ask the
# hosting provider for; with PUBLIC_PUSH=1 push.<domain>'s too, with
# MUX=1 mux.<domain>'s, which other servers look up, and with UP_GATEWAY=1
# up.<domain>'s A (the endpoints' host) and, with UP_GATEWAY_OPEN=1, its SRV.
dns:
	$(need_domain)
	$(need_ip)
	@mkdir -p $(STATE)
	@{ \
	  echo '; make dns DOMAIN=$(DOMAIN) IP=$(IP)$(if $(IP6), IP6=$(IP6))'; \
	  echo '$$ORIGIN $(DOMAIN).'; \
	  echo '$$TTL 3600'; \
	  for h in @ conference; do \
	    printf '%-30s IN A     %s\n' $$h $(IP); \
	    $(if $(IP6),printf '%-30s IN AAAA  %s\n' $$h $(IP6);) \
	  done; \
	  printf '%-30s IN SRV   0 5 %s $(DOMAIN).\n' \
	    _xmpp-client._tcp 5222 _xmpps-client._tcp 5223 \
	    _xmpp-server._tcp 5269 _xmpp-server._tcp.conference 5269 \
	    _stun._udp 3478 _stun._tcp 3478 _turn._udp 3478 _turn._tcp 3478; \
	  if [ '$(public_push)' = 1 ]; then \
	    echo '; push.$(DOMAIN): the App Server of other servers'"'"' accounts (PUBLIC_PUSH=1), reached on 5269;'; \
	    echo '; its A record is for the certificate'"'"'s HTTP-01 with CERTS=acme'; \
	    printf '%-30s IN A     %s\n' push $(IP); \
	    $(if $(IP6),printf '%-30s IN AAAA  %s\n' push $(IP6);) \
	    printf '%-30s IN SRV   0 5 5269 $(DOMAIN).\n' _xmpp-server._tcp.push; \
	  else \
	    echo '; push.$(DOMAIN) needs no record while only this server'"'"'s accounts push there (PUBLIC_PUSH=1 adds them)'; \
	  fi; \
	  if [ '$(mux)' = 1 ]; then \
	    echo '; mux.$(DOMAIN): the group rooms (MUX=1), which other servers reach on 5269;'; \
	    echo '; its A record is for the certificate'"'"'s HTTP-01 with CERTS=acme'; \
	    printf '%-30s IN A     %s\n' mux $(IP); \
	    $(if $(IP6),printf '%-30s IN AAAA  %s\n' mux $(IP6);) \
	    printf '%-30s IN SRV   0 5 5269 $(DOMAIN).\n' _xmpp-server._tcp.mux; \
	    echo '; sfu.$(DOMAIN): the voice signalling, your TLS proxy to 127.0.0.1:7880 (README, "Group rooms (MUX)")'; \
	    printf '%-30s IN A     %s\n' sfu $(IP); \
	    $(if $(IP6),printf '%-30s IN AAAA  %s\n' sfu $(IP6);) \
	  fi; \
	  if [ '$(up_gateway)' = 1 ]; then \
	    echo '; up.$(DOMAIN): the UnifiedPush gateway (UP_GATEWAY=1): its endpoints, your TLS proxy to 127.0.0.1:UP_GATEWAY_PORT, 8091 by default (README, "UnifiedPush gateway")'; \
	    printf '%-30s IN A     %s\n' up $(IP); \
	    $(if $(IP6),printf '%-30s IN AAAA  %s\n' up $(IP6);) \
	    if [ '$(up_open)' = 1 ]; then \
	      echo '; other servers'"'"' accounts register there over federation (UP_GATEWAY_OPEN=1), on 5269'; \
	      printf '%-30s IN SRV   0 5 5269 $(DOMAIN).\n' _xmpp-server._tcp.up; \
	    fi; \
	  fi; \
	  echo '; proxy.$(DOMAIN), the bytestreams proxy, needs no record: clients reach $(IP):7777 by address;'; \
	  echo '; to have the name resolve too: proxy IN A $(IP)$(if $(IP6), and proxy IN AAAA $(IP6))'; \
	  if [ -n '$(UPLOAD_URL)' ]; then \
	    echo '; uploads: $(UPLOAD_URL), your TLS proxy to 127.0.0.1:UPLOAD_PORT, 5445 by default (README, "Uploads")'; \
	  else \
	    echo '; upload.$(DOMAIN): the uploads (https://upload.$(DOMAIN)/files/), your TLS proxy to 127.0.0.1:UPLOAD_PORT, 5445 by default (README, "Uploads")'; \
	    printf '%-30s IN A     %s\n' upload $(IP); \
	    $(if $(IP6),printf '%-30s IN AAAA  %s\n' upload $(IP6);) \
	  fi; \
	  $(if $(filter 1,$(DELTAGRAM)),$(dns_mail)) \
	} > $(STATE)/dns.zone
	@cat $(STATE)/dns.zone

# make dns's mail records, with DELTAGRAM=1 (a shell fragment inside its braces)
dns_mail = \
	  echo '; mail (DELTAGRAM=1): the Delta Chat gateway on port 25 of this host'; \
	  printf '%-30s IN MX    10 %s\n' @ $(DOMAIN).; \
	  printf '%-30s IN TXT   "%s"\n' @ 'v=spf1 a mx -all'; \
	  if [ -s $(STATE)/deltagram/dkim.txt ]; then \
	      if grep -q '^deltagram\._domainkey' $(STATE)/deltagram/dkim.txt; then cat $(STATE)/deltagram/dkim.txt; \
	      else v=$$(cat $(STATE)/deltagram/dkim.txt); \
	          case $$v in \"*) ;; *) v=$$(printf %s "$$v" | fold -w 250 | sed 's/.*/"&"/' | tr '\n' ' '); esac; \
	          printf '%-30s IN TXT   %s\n' deltagram._domainkey "$$v"; fi; \
	  else echo '; deltagram._domainkey IN TXT: no DKIM key yet, make env DOMAIN=$(DOMAIN) ... DELTAGRAM=1 first'; fi; \
	  printf '%-30s IN TXT   "%s"\n' _dmarc 'v=DMARC1; p=reject; adkim=s; aspf=s'; \
	  echo '; PTR: ask the hosting provider to point $(IP)$(if $(IP6), and $(IP6)) back at $(DOMAIN). (reverse DNS; receivers check it)';

certs-selfsigned:
	$(need_domain)
	mkdir -p $(STATE)/certs
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 \
	    -subj "/CN=$(DOMAIN)" -addext "subjectAltName=DNS:$(DOMAIN),DNS:conference.$(DOMAIN),DNS:push.$(DOMAIN),DNS:mux.$(DOMAIN),DNS:up.$(DOMAIN)" \
	    -keyout $(STATE)/certs/key.tmp -out $(STATE)/certs/cert.tmp 2>/dev/null
	cat $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp > $(STATE)/certs/server.pem
	rm -f $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp
	chmod 0644 $(STATE)/certs/server.pem

# With CERTS=acme, once ejabberd has started: the certificate for the domain
# and conference.<domain>, push.<domain> with PUBLIC_PUSH=1, mux.<domain>
# with MUX=1 and up.<domain> with UP_GATEWAY_OPEN=1 (its federation; the
# endpoints' HTTPS is the TLS proxy's own certificate), asked for when ejabberd holds none for one of them (a fresh
# database volume, PUBLIC_PUSH=1 or MUX=1 newly given); it is kept there
# and ejabberd renews it.
up:
	$(need_domain)
	$(need_env)
	$(compose) up -d
	@if grep -qx CERTS=acme $(STATE)/compose.env; then \
	    names="$(DOMAIN) conference.$(DOMAIN)$(if $(filter 1,$(public_push)), push.$(DOMAIN))$(if $(filter 1,$(mux)), mux.$(DOMAIN))$(if $(filter 1,$(up_gateway)),$(if $(filter 1,$(up_open)), up.$(DOMAIN)))"; \
	    $(compose) exec -T ejabberd ejabberdctl started || exit 1; \
	    held=$$($(compose) exec -T ejabberd ejabberdctl list_certificates) || exit 1; \
	    for n in $$names; do printf '%s\n' "$$held" | grep -q "^$$n[[:space:]]" || missing=1; done; \
	    if [ -n "$${missing:-}" ]; then \
	        echo "make up: asking Let's Encrypt for $$(echo $$names | sed 's/ \([^ ]*\)$$/ and \1/; s/ \([^ ]*\) and/, \1 and/')"; \
	        $(compose) exec -T ejabberd ejabberdctl request_certificate $$(echo $$names | tr ' ' ,); \
	    fi; \
	fi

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
	$(compose) exec ejabberd ejabberdctl status
