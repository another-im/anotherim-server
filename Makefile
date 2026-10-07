# anotherim-server: ejabberd 26.09 with the organisation's two modules, as one
# image and one rendered configuration, ready to start (README.md).
#
#   make image                         localhost/anotherim-server:ejabberd (the modules compiled in, their eunit suites run)
#   make test                          the same build, stopping at the test stage
#   make test-carbons                  the image, started, with clients on it: tests/carbons.sh
#   make test-push                     the image and apushd's, a push end to end: tests/push.sh
#   make render DOMAIN=chat.example    state/chat.example/{ejabberd.yml,ejabberd.env}
#   make certs-selfsigned DOMAIN=...   state/<domain>/certs/server.pem for a rehearsal
#   make up DOMAIN=...                 start the container (podman or docker) on the host's ports
#   make down DOMAIN=... | logs | status
.PHONY: image test test-carbons test-push render certs-selfsigned up down logs status clean
ENGINE ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
IMAGE  ?= localhost/anotherim-server:ejabberd
NAME   ?= anotherim-server-$(DOMAIN)
STATE   = $(CURDIR)/state/$(DOMAIN)
need_domain = $(if $(DOMAIN),,$(error DOMAIN=<the XMPP domain> is required))

image:
	$(ENGINE) build -t $(IMAGE) -f ejabberd/Dockerfile .

test:
	$(ENGINE) build --target build -f ejabberd/Dockerfile .

# A throwaway server on carbons.test and tests/xmpp-client.py in a Python
# container on its network: what each of three sessions receives (the
# script's header). IMAGE=<another build> runs it against that one.
test-carbons: image
	ENGINE=$(ENGINE) tests/carbons.sh $(IMAGE)

# A push from bob to ann, offline, opened with her device's key: tests/push.sh.
# APUSHD_IMAGE=<apushd's image> (its `make image`; localhost/apushd).
test-push: image
	ENGINE=$(ENGINE) tests/push.sh $(IMAGE)

render:
	$(need_domain)
	ejabberd/render.sh $(DOMAIN) $(POW_DIFFICULTY) $(REGISTRATION_TIMEOUT) $(TURN_IP)

certs-selfsigned:
	$(need_domain)
	mkdir -p $(STATE)/certs
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 \
	    -subj "/CN=$(DOMAIN)" -addext "subjectAltName=DNS:$(DOMAIN),DNS:conference.$(DOMAIN),DNS:pubsub.$(DOMAIN),DNS:push.$(DOMAIN)" \
	    -keyout $(STATE)/certs/key.pem -out $(STATE)/certs/cert.pem 2>/dev/null
	cat $(STATE)/certs/cert.pem $(STATE)/certs/key.pem > $(STATE)/certs/server.pem
	chmod 0644 $(STATE)/certs/server.pem

# The ports: c2s 5222/5223, s2s 5269, the WebSocket and well-known 5443,
# STUN/TURN 3478 udp+tcp and the relay range. 5347 (components) and 5280
# (the API) stay inside: the push daemon joins this container's network
# namespace (--network container:$(NAME)) or a pod.
up: render
	test -f $(STATE)/certs/server.pem || { echo "no $(STATE)/certs/server.pem: make certs-selfsigned DOMAIN=$(DOMAIN), or certbot's fullchain+privkey"; exit 1; }
	$(ENGINE) run -d --name $(NAME) --env-file $(STATE)/ejabberd.env \
	    -v $(STATE)/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,Z \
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

clean:
	rm -rf dist
