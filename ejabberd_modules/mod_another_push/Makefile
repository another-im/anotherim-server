.PHONY: deb test clean

DIST ?= $(CURDIR)/dist
ENGINE ?= $(shell command -v podman >/dev/null 2>&1 && echo podman || echo docker)
# The ejabberd package the module is compiled against and depends on exactly,
# and its SHA-256 (empty: the Dockerfile's default, 26.09-1's).
EJABBERD_VERSION ?= 26.09-1
EJABBERD_DEB_SHA256 ?=
MOD_ANOTHER_PUSH_VERSION ?= 0.6.1

deb:
	mkdir -p $(DIST)
	$(ENGINE) build --target artifact --output type=local,dest=$(DIST) \
	  --build-arg EJABBERD_VERSION=$(EJABBERD_VERSION) \
	  $(if $(EJABBERD_DEB_SHA256),--build-arg EJABBERD_DEB_SHA256=$(EJABBERD_DEB_SHA256)) \
	  --build-arg MOD_ANOTHER_PUSH_VERSION=$(MOD_ANOTHER_PUSH_VERSION) .
	sha256sum $(DIST)/ejabberd-mod-another-push_$(MOD_ANOTHER_PUSH_VERSION)+ejabberd$(EJABBERD_VERSION)_*.deb

# compile against the pinned ejabberd and run the eunit suite (deb does too)
test:
	$(ENGINE) build --target package \
	  --build-arg EJABBERD_VERSION=$(EJABBERD_VERSION) \
	  $(if $(EJABBERD_DEB_SHA256),--build-arg EJABBERD_DEB_SHA256=$(EJABBERD_DEB_SHA256)) \
	  --build-arg MOD_ANOTHER_PUSH_VERSION=$(MOD_ANOTHER_PUSH_VERSION) .

clean:
	rm -rf $(DIST)
