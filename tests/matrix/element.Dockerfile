# The rig's Element Web (tests/matrix/element.sh, tests/megolm.sh): a pinned
# Element Web release, served as static files on the container's loopback
# (tests/matrix/element.mjs serve), and Playwright's headless Chromium
# driving it (element.mjs USER STEP...). Chromium opens Element at
# http://localhost:8080, a secure context, so Element's WebCrypto and its
# Rust crypto (WASM) run as in a real browser; Element talks to the rig's
# Synapse at http://synapse.test:8008 (config.json, written at start). The
# driver itself is mounted, not copied, so a change to it needs no rebuild.
ARG PLAYWRIGHT_IMAGE=mcr.microsoft.com/playwright@sha256:2f05f8a734509a7b3f26a912639488ee08f58a7b292d14d62271bcff9038768f
FROM ${PLAYWRIGHT_IMAGE}
ARG ELEMENT_VERSION=v1.12.35
ARG ELEMENT_SHA256=5aaff32e348eba976aea8da11cd50f9ca7f824f235aa66e24d1176f829e6bba5
RUN mkdir -p /opt/element /opt/pw \
 && curl -fsSL -o /tmp/element.tgz https://github.com/element-hq/element-web/releases/download/${ELEMENT_VERSION}/element-${ELEMENT_VERSION}.tar.gz \
 && echo "${ELEMENT_SHA256}  /tmp/element.tgz" | sha256sum -c - \
 && tar xzf /tmp/element.tgz -C /opt/element --strip-components=1 && rm /tmp/element.tgz \
 && cd /opt/pw && npm init -y >/dev/null && npm install --no-audit --no-fund playwright@1.64.1 >/dev/null
ENV NODE_PATH=/opt/pw/node_modules PLAYWRIGHT_BROWSERS_PATH=/ms-playwright
