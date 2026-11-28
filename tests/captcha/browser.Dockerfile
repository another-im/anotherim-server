# The browser of tests/module-deb.sh's web CAPTCHA checks: Playwright's
# headless Chromium (the image tests/matrix/element.Dockerfile pins) and the
# playwright package, driven by tests/captcha/solve.mjs, which is mounted.
ARG PLAYWRIGHT_IMAGE=mcr.microsoft.com/playwright@sha256:2f05f8a734509a7b3f26a912639488ee08f58a7b292d14d62271bcff9038768f
FROM ${PLAYWRIGHT_IMAGE}
RUN mkdir -p /opt/pw && cd /opt/pw && npm init -y >/dev/null \
 && npm install --no-audit --no-fund playwright@1.64.1 >/dev/null
ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright
WORKDIR /opt/pw
