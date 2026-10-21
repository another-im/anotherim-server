# anotherim-server: ejabberd 26.09 with the organisation's modules, the
# push daemon beside it and, when wanted, the Telegram gateway, run by compose (docker or podman). One image and
# one configuration everywhere; a deployment is its environment, which
# `make env` writes into state/<domain>/ (README.md).
#
#   make image                         the server's image (its eunit suites run in the build)
#   make publish                       push it to the registry (apushd's image is apushd's repository's)
#   make test                          the server's build, stopping at the test stage
#   make test-login | test-acme | test-push    live tests of the image (tests/)
#   make env DOMAIN=chat.example IP=203.0.113.7 [CERTS=acme]
#            [TACKYGRAM=1 TG_API_ID=... TG_API_HASH=... TACKYGRAM_CALL_PORTS=... TACKYGRAM_CALL_IP=...
#             TACKYGRAM_CALL_STUN=...] [FCM_KEY=firebase-key.json]
#                                      state/<domain>/: settings.env, secrets.env (once), compose.env, apushd/,
#                                      tackygram/ with TACKYGRAM=1
#   make dns DOMAIN=chat.example IP=203.0.113.7 [IP6=2001:db8::7]
#                                      state/<domain>/dns.zone: the records the domain needs
#   make certs-selfsigned DOMAIN=...   state/<domain>/certs/server.pem, for trying things out
#   make up | down | logs | status DOMAIN=...   (up with CERTS=acme: the certificate, once)
#
# IP is the server's public IPv4 address: the TURN relay's, and the zone's.
# Besides DOMAIN and IP: POW_DIFFICULTY (hex digits of the registration
# hashcash), REGISTRATION_TIMEOUT (seconds per IP, or infinity), UPLOAD_URL
# (the upload bucket, path style), CERTS (files, the default: PEM files you
# put in state/<domain>/certs; or acme: Let's Encrypt by ejabberd itself, its
# directory ACME_URL), for push on iOS APNS_KEY_ID,
# APNS_TEAM_ID and IOS_BUNDLE, and for push on Android over FCM FCM_KEY, the
# Firebase service account's key, copied once and kept (push/settings.sh).
# TACKYGRAM=1 adds the Telegram gateway as telegram.<domain>, with TG_API_ID and
# TG_API_HASH from https://my.telegram.org, and the calls' UDP ports, public
# address and STUN server, TACKYGRAM_CALL_PORTS (50000-50099), _IP (IP) and
# _STUN (ejabberd's own), the range and STUN kept (tackygram/settings.sh).
.PHONY: image publish module-deb test test-login test-acme test-push env dns certs-selfsigned up down logs status
ENGINE   ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
COMPOSE  ?= $(ENGINE) compose
REGISTRY ?= dev.another.im/another-im
IMAGE        ?= $(REGISTRY)/anotherim-server:latest
APUSHD_IMAGE ?= $(REGISTRY)/apushd:latest
TACKYGRAM_IMAGE ?= $(REGISTRY)/tackygram:latest
STATE   = $(CURDIR)/state/$(DOMAIN)
POW_DIFFICULTY       ?= 6
REGISTRATION_TIMEOUT ?= 600
UPLOAD_URL           ?= https://upload.$(DOMAIN)/files/
CERTS                ?= files
ACME_URL             ?= https://acme-v02.api.letsencrypt.org/directory
TACKYGRAM            ?=
need_domain = $(if $(DOMAIN),,$(error DOMAIN=<the XMPP domain> is required))
need_ip     = $(if $(IP),,$(error IP=<the server's public IPv4 address> is required))
need_env    = $(if $(wildcard $(STATE)/compose.env),,$(error no $(STATE)/compose.env: make env DOMAIN=$(DOMAIN) IP=... first))
compose     = $(COMPOSE) --env-file $(STATE)/compose.env

image:
	$(ENGINE) build -t $(IMAGE) -f ejabberd/Dockerfile .

# `$(ENGINE) login dev.another.im` first. apushd's image is its repository's.
publish:
	$(ENGINE) push $(IMAGE)

test:
	$(ENGINE) build --target build -f ejabberd/Dockerfile .

# mod_apush as dist/ejabberd-mod-apush_<version>_amd64.deb, for an ejabberd
# installed from ProcessOne's 26.09-1 .deb that does not run this image: the
# build stage's beam (compiled with the release's erl, eunit passed) beside
# the release's own modules, depending on exactly ejabberd 26.09-1; the
# configuration it needs is in the package's README (ejabberd/module-deb.sh).
module-deb:
	ejabberd/module-deb.sh $(ENGINE) dist

# A login with a FAST token, and the password change it may not make.
test-login: image
	ENGINE=$(ENGINE) tests/login.sh $(IMAGE)

# The compose deployment with CERTS=acme, against a test ACME server (step-ca).
test-acme: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/acme.sh

# A push end to end on the compose deployment: mod_apush, apushd, real clients.
test-push: image
	ENGINE=$(ENGINE) COMPOSE="$(COMPOSE)" IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) tests/push.sh

# settings.env, compose.env and apushd's settings are rewritten every time;
# secrets.env is made once (0600) with the two secrets the server makes for
# itself. The upload store's key is added to it by hand: ejabberd refuses an
# empty macro. apushd's fcm.json is copied from FCM_KEY when it is given and
# kept when it is not.
env:
	$(need_domain)
	$(need_ip)
	$(if $(filter files acme,$(CERTS)),,$(error CERTS is files or acme))
	mkdir -p $(STATE)/certs
	printf '%s\n' '# make env: this deployment (rewritten by every make env)' \
	    EJABBERD_MACRO_XMPP_DOMAIN=$(DOMAIN) EJABBERD_MACRO_TURN_IP=$(IP) \
	    EJABBERD_MACRO_POW_DIFFICULTY=$(POW_DIFFICULTY) \
	    EJABBERD_MACRO_REGISTRATION_TIMEOUT=$(REGISTRATION_TIMEOUT) \
	    EJABBERD_MACRO_UPLOAD_URL=$(UPLOAD_URL) EJABBERD_MACRO_ACME_URL=$(ACME_URL) > $(STATE)/settings.env
	test -f $(STATE)/secrets.env || (umask 077; for m in COMPONENT_SECRET STUN_SECRET; do \
	    echo "EJABBERD_MACRO_$$m=$$(head -c 48 /dev/urandom | base64 | tr -d '/+=' | head -c 40)"; \
	    done > $(STATE)/secrets.env)
	printf '%s\n' '# make env: compose'"'"'s variables for this deployment (rewritten by every make env)' \
	    COMPOSE_PROJECT_NAME=anotherim-$(subst .,-,$(DOMAIN)) \
	    COMPOSE_FILE=compose.yaml$(if $(filter acme,$(CERTS)),:compose.acme.yaml)$(if $(TACKYGRAM),:compose.tackygram.yaml) \
	    DOMAIN=$(DOMAIN) CERTS=$(CERTS) IMAGE=$(IMAGE) APUSHD_IMAGE=$(APUSHD_IMAGE) \
	    $(if $(TACKYGRAM),TACKYGRAM_IMAGE=$(TACKYGRAM_IMAGE)) > $(STATE)/compose.env
	FCM_KEY='$(FCM_KEY)' push/settings.sh $(STATE) $(DOMAIN)
	$(if $(TACKYGRAM),ENGINE=$(ENGINE) IMAGE=$(IMAGE) IP=$(IP) tackygram/settings.sh $(STATE) $(DOMAIN))
	$(if $(TACKYGRAM),grep '^TACKYGRAM_CALL_PORTS=' $(STATE)/tackygram/env >> $(STATE)/compose.env)
	@grep -q '^EJABBERD_MACRO_S3_SECRET=.' $(STATE)/secrets.env || \
	    echo "make env: no uploads until $(STATE)/secrets.env has EJABBERD_MACRO_S3_ACCESS_KEY= and EJABBERD_MACRO_S3_SECRET= (the store's key)"

# The zone the server needs, to paste into the domain's: the host and the
# MUC service, the SRV records clients, servers and calls look up.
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
	  echo '; uploads: $(UPLOAD_URL) is the store'"'"'s, not this server'"'"'s; its host points there'; \
	} > $(STATE)/dns.zone
	@cat $(STATE)/dns.zone

certs-selfsigned:
	$(need_domain)
	mkdir -p $(STATE)/certs
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 \
	    -subj "/CN=$(DOMAIN)" -addext "subjectAltName=DNS:$(DOMAIN),DNS:conference.$(DOMAIN)" \
	    -keyout $(STATE)/certs/key.tmp -out $(STATE)/certs/cert.tmp 2>/dev/null
	cat $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp > $(STATE)/certs/server.pem
	rm -f $(STATE)/certs/cert.tmp $(STATE)/certs/key.tmp
	chmod 0644 $(STATE)/certs/server.pem

# With CERTS=acme, once ejabberd has started: the certificate for the domain
# and conference.<domain>, asked for when ejabberd holds none (a fresh
# database volume); it is kept there and ejabberd renews it.
up:
	$(need_domain)
	$(need_env)
	$(compose) up -d
	@if grep -qx CERTS=acme $(STATE)/compose.env; then \
	    $(compose) exec -T ejabberd ejabberdctl started && \
	    if $(compose) exec -T ejabberd ejabberdctl list_certificates | grep -q .; then :; else \
	        echo "make up: asking Let's Encrypt for $(DOMAIN) and conference.$(DOMAIN)"; \
	        $(compose) exec -T ejabberd ejabberdctl request_certificate $(DOMAIN),conference.$(DOMAIN); \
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
