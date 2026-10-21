# The people directory, people.<domain>: libtacky's tackyd, which carries
# the directory as one of its programs (`tackyd directory run`, libtacky's
# tacky/xmpp/directory/README.md). libtacky has no image of its own, so this
# one builds tackyd from libtacky's source at LIBTACKY_REF (make
# directory-image) with no media backend (the directory makes no calls) and
# runs it on Debian's slim base, the C library it was linked against.
#
# LIBTACKY_REF is libtacky's develop at d0dbc0b6 (not on the forge yet) until
# libtacky tags v1.1.0-beta1, which the release pins instead. LIBTACKY_GIT is
# where it is fetched from; another clone of libtacky will do (make
# directory-image LIBTACKY_GIT=... LIBTACKY_REF=...).
#
# The store is the volume /var/lib/directory (people.db, plain SQLite: the
# README's "People directory"); the component's domain and secret and the
# rest come from the environment make env writes (DIRECTORY_DOMAIN,
# COMPONENT_SECRET, DIRECTORY_COUNTRY_CODE, DIRECTORY_LOCAL_ONLY,
# DIRECTORY_SELF_PHONE, DIRECTORY_SELF_CODE). Arguments after the image's
# name replace the CMD: `run -rate 60` for other limits, `import -` to load
# a registry from stdin into the same file.
FROM docker.io/library/debian:trixie-slim AS build
ARG LIBTACKY_GIT=https://dev.another.im/another-im/libtacky.git
ARG LIBTACKY_REF=d0dbc0b6e94e04125591510fd2eb860626a62d1a
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        build-essential pkg-config cmake ninja-build git curl ca-certificates \
        zip unzip xz-utils patch python3 rustc cargo tcl9.0 tcl9.0-dev tcllib zlib1g-dev \
 && rm -rf /var/lib/apt/lists/*
RUN git init -q /src \
 && git -C /src fetch -q --depth 1 "$LIBTACKY_GIT" "$LIBTACKY_REF" \
 && git -C /src checkout -q FETCH_HEAD \
 && git -C /src log -1 --format='libtacky %H %s' | cut -c1-120
WORKDIR /src
RUN make JOBS="$(nproc)" MEDIA_BACKEND=none STRIP=1 tackyd \
 && dist/tackyd directory 2>&1 | grep -q 'tackyd directory run'

FROM docker.io/library/debian:trixie-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends zlib1g \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /var/lib/directory \
 && chown 65534:65534 /var/lib/directory \
 && chmod 0700 /var/lib/directory
COPY --from=build /src/dist/tackyd /usr/local/bin/tackyd
RUN /usr/local/bin/tackyd directory 2>&1 | grep -q 'tackyd directory run'
ENV DIRECTORY_DB=/var/lib/directory/people.db DIRECTORY_HOST=127.0.0.1 DIRECTORY_PORT=5347
USER 65534:65534
VOLUME /var/lib/directory
ENTRYPOINT ["/usr/local/bin/tackyd", "directory"]
CMD ["run"]
