# The people directory, people.<domain>, and the personal-code lookup:
# `people-directory`, component/ (README.md) appended to a copy of
# libtacky's dist/tackyd, the interpreter with libtacky inside, which runs
# the zip's main.tcl with every argument (libtacky's embed/tackyd_main.c).
# The component uses libtacky's public component API (tacky::xmpp::component)
# and nothing of the client; until libtacky 1.3 it was libtacky's own
# `tackyd directory`. libtacky has no image of its own, so this one builds
# tackyd from libtacky's source at LIBTACKY_REF (make directory-image) with
# no media backend (the directory makes no calls) and runs it on Debian's
# slim base, the C library it was linked against.
#
# LIBTACKY_REF is the libtacky commit (a full sha, a tag or a branch) it is
# built from; LIBTACKY_GIT is where it is fetched from; another clone of
# libtacky will do (make directory-image LIBTACKY_GIT=... LIBTACKY_REF=...).
#
# The store is the volume /var/lib/directory (people.db, plain SQLite:
# README.md); the component's domain and secret and the rest come from the
# environment make env writes (DIRECTORY_DOMAIN, COMPONENT_SECRET,
# DIRECTORY_COUNTRY_CODE, DIRECTORY_LOCAL_ONLY, DIRECTORY_SELF_PHONE,
# DIRECTORY_SELF_CODE). Arguments after the image's name replace the CMD:
# `run -rate 60` for other limits, `import -` to load a registry from stdin
# into the same file, `broker ...` for the personal-code lookup.
FROM docker.io/library/debian:trixie-slim AS build
ARG LIBTACKY_GIT=https://dev.another.im/another-im/libtacky.git
ARG LIBTACKY_REF=62e7c6536b411c805a777de8699bee46b5faa077
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        build-essential pkg-config cmake ninja-build git curl ca-certificates \
        zip unzip xz-utils patch python3 tcl9.0 tcl9.0-dev tcllib zlib1g-dev \
 && rm -rf /var/lib/apt/lists/*
# Rust from rustup, pinned as libtacky's own build image pins it
# (docker/linux.Dockerfile): libtacky's crates want rustc 1.91 or newer,
# Debian's is 1.85.
ARG RUST_VERSION=1.99.1
ARG RUSTUP_VERSION=1.29.2
ARG RUSTUP_SHA256=5be191e8c70a5007074254cb74d78dbfdd25cd5a61c27de7b8e5410122ec24f4
ENV RUSTUP_HOME=/opt/rust/rustup CARGO_HOME=/opt/rust/cargo
RUN curl -fsSL -o /tmp/rustup-init \
        https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init \
 && printf '%s  %s\n' "${RUSTUP_SHA256}" /tmp/rustup-init | sha256sum -c - \
 && chmod +x /tmp/rustup-init \
 && RUSTUP_INIT_SKIP_PATH_CHECK=yes /tmp/rustup-init -y --no-modify-path \
        --profile minimal --default-toolchain ${RUST_VERSION} \
 && rm -f /tmp/rustup-init
ENV PATH=/opt/rust/cargo/bin:$PATH
RUN git init -q /src \
 && git -C /src fetch -q --depth 1 "$LIBTACKY_GIT" "$LIBTACKY_REF" \
 && git -C /src checkout -q FETCH_HEAD \
 && git -C /src log -1 --format='libtacky %H %s' | cut -c1-120
WORKDIR /src
RUN make JOBS="$(nproc)" MEDIA_BACKEND=none STRIP=1 tackyd
# The program: tackyd's own `zipfs mkzip` of component/, then the zip's
# bytes after a copy of tackyd (not `zipfs mkimg`: tackyd_main.c says why).
COPY component /component
RUN printf '%s\n' 'lassign $argv out dir' 'zipfs mkzip $out $dir $dir' > /mkzip.tcl \
 && dist/tackyd /mkzip.tcl /component.zip /component \
 && cat dist/tackyd /component.zip > /people-directory \
 && chmod 0755 /people-directory \
 && { /people-directory 2>&1 || true; } | grep -q 'people-directory run'

FROM docker.io/library/debian:trixie-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends zlib1g ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /var/lib/directory \
 && chown 65534:65534 /var/lib/directory \
 && chmod 0700 /var/lib/directory
COPY --from=build /people-directory /usr/local/bin/people-directory
RUN { /usr/local/bin/people-directory 2>&1 || true; } | grep -q 'people-directory broker'
ENV DIRECTORY_DB=/var/lib/directory/people.db DIRECTORY_HOST=127.0.0.1 DIRECTORY_PORT=5347
USER 65534:65534
VOLUME /var/lib/directory
ENTRYPOINT ["/usr/local/bin/people-directory"]
CMD ["run"]
