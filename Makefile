# anotherim-server: ejabberd 26.09 with the organisation's modules, as one
# image whose configuration is the same everywhere; a deployment is its
# environment, written here (README.md).
#
#   make image                         localhost/anotherim-server:ejabberd (the modules compiled in, their eunit suites run)
#   make test                          the same build, stopping at the test stage
#   make test-push                     the image and apushd's, a push end to end: tests/push.sh
#   make test-login                    FAST tokens and who may change the password: tests/login.sh
#   make env DOMAIN=chat.example IP=203.0.113.7
#                                      state/<domain>/settings.env, and secrets.env the first time
#   make dns DOMAIN=chat.example IP=203.0.113.7 [IP6=2001:db8::7]
#                                      state/<domain>/dns.zone: the records the domain needs
#   make certs-selfsigned DOMAIN=...   state/<domain>/certs/server.pem for a rehearsal
#   make up DOMAIN=... IP=...          start the container (podman or docker) on the host's ports
#   make down DOMAIN=... | logs | status
#
# IP is the server's public IPv4 address: the TURN relay's, and the zone's.
# Besides DOMAIN and IP: POW_DIFFICULTY (hex digits of the registration
# hashcash), REGISTRATION_TIMEOUT (seconds per IP, or infinity) and
# UPLOAD_URL (the upload bucket, path style).
.PHONY: image test test-push test-login env dns certs-selfsigned up down logs status
ENGINE ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
IMAGE  ?= localhost/anotherim-server:ejabberd
NAME   ?= anotherim-server-$(DOMAIN)
STATE   = $(CURDIR)/state/$(DOMAIN)
POW_DIFFICULTY       ?= 6
REGISTRATION_TIMEOUT ?= 600
UPLOAD_URL           ?= https://upload.$(DOMAIN)/files/
need_domain = $(if $(DOMAIN),,$(error DOMAIN=<the XMPP domain> is required))
need_ip     = $(if $(IP),,$(error IP=<the server's public IPv4 address> is required))

image:
	$(ENGINE) build -t $(IMAGE) -f ejabberd/Dockerfile .

test:
	$(ENGINE) build --target build -f ejabberd/Dockerfile .

# A push from bob to ann, offline, opened with her device's key: tests/push.sh.
# APUSHD_IMAGE=<apushd's image> (its `make image`; localhost/apushd).
test-push: image
	ENGINE=$(ENGINE) tests/push.sh $(IMAGE)

# A login with a FAST token, and the password change it may not make.
test-login: image
	ENGINE=$(ENGINE) tests/login.sh $(IMAGE)

# settings.env is rewritten every time; secrets.env is made once (0600) with
# the two secrets the server makes for itself. The upload store's key is
# added to it by hand: ejabberd refuses an empty macro.
env:
	$(need_domain)
	$(need_ip)
	mkdir -p $(STATE)
	printf '%s\n' '# make env: this deployment (rewritten by every make env)' \
	    EJABBERD_MACRO_XMPP_DOMAIN=$(DOMAIN) EJABBERD_MACRO_TURN_IP=$(IP) \
	    EJABBERD_MACRO_POW_DIFFICULTY=$(POW_DIFFICULTY) \
	    EJABBERD_MACRO_REGISTRATION_TIMEOUT=$(REGISTRATION_TIMEOUT) \
	    EJABBERD_MACRO_UPLOAD_URL=$(UPLOAD_URL) > $(STATE)/settings.env
	test -f $(STATE)/secrets.env || (umask 077; for m in COMPONENT_SECRET STUN_SECRET; do \
	    echo "EJABBERD_MACRO_$$m=$$(head -c 48 /dev/urandom | base64 | tr -d '/+=' | head -c 40)"; \
	    done > $(STATE)/secrets.env)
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
	    -subj "/CN=$(DOMAIN)" -addext "subjectAltName=DNS:$(DOMAIN),DNS:conference.$(DOMAIN),DNS:pubsub.$(DOMAIN),DNS:push.$(DOMAIN),DNS:upload.$(DOMAIN)" \
	    -keyout $(STATE)/certs/key.pem -out $(STATE)/certs/cert.pem 2>/dev/null
	cat $(STATE)/certs/cert.pem $(STATE)/certs/key.pem > $(STATE)/certs/server.pem
	chmod 0644 $(STATE)/certs/server.pem

# The ports: c2s 5222/5223, s2s 5269, the WebSocket and well-known 5443,
# STUN/TURN 3478 udp+tcp and the relay range. 5347 (components) and 5280
# (the API) stay inside: the push daemon joins this container's network
# namespace (--network container:$(NAME)) or a pod.
up: env
	test -f $(STATE)/certs/server.pem || { echo "no $(STATE)/certs/server.pem: make certs-selfsigned DOMAIN=$(DOMAIN), or certbot's fullchain+privkey"; exit 1; }
	$(ENGINE) run -d --name $(NAME) --env-file $(STATE)/settings.env --env-file $(STATE)/secrets.env \
	    -v $(STATE)/certs/server.pem:/opt/ejabberd/conf/server.pem:ro,Z \
	    -v $(NAME)-database:/opt/ejabberd/database:Z -v $(NAME)-logs:/opt/ejabberd/logs:Z \
	    -p 5222:5222 -p 5223:5223 -p 5269:5269 -p 5443:5443 \
	    -p 3478:3478/udp -p 3478:3478 -p 49160-49199:49160-49199/udp \
	    $(IMAGE)

down:
	$(need_domain)
	-$(ENGINE) rm -f $(NAME)

logs:
	$(need_domain)
	$(ENGINE) logs -f $(NAME)

status:
	$(need_domain)
	$(ENGINE) exec $(NAME) ejabberdctl status
