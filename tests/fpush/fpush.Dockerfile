# fpush, Monal's push service (https://github.com/monal-im/fpush, MIT), built
# from its source at one commit, nothing of it changed (tests/push-fpush.sh). It
# runs as nobody on a read-only file system and writes nothing.
#
#   -v <directory>:/etc/fpush:ro   settings.json and the key files it names
#
# TEST_ROOTS=1 is for tests/push-fpush.sh alone and never published: fpush has
# no setting for Apple's address, and the library it reaches Apple by (a2)
# trusts the public authorities compiled into it and nothing else; then one
# call in a2 is replaced, and it trusts the file SSL_CERT_FILE names and
# nothing else, so that such an image cannot talk to Apple. Google's side
# reads the system's authorities (SSL_CERT_FILE) by itself.
FROM docker.io/library/rust@sha256:618466f4caae45cd6b7b6adfa98764ad462aacf67e7149c6d277c625da9f1282 AS build
RUN apt-get update -qq && apt-get install -qqy --no-install-recommends git curl pkg-config libssl-dev ca-certificates >/dev/null
ARG FPUSH_COMMIT=9c69814d60d22eb4c7fe6ce97f409b40ae1e61fc
RUN git init -q /fpush && cd /fpush && git fetch -q --depth 1 https://github.com/monal-im/fpush "$FPUSH_COMMIT" && \
    git checkout -q FETCH_HEAD && [ "$(git rev-parse HEAD)" = "$FPUSH_COMMIT" ]
ARG TEST_ROOTS=0
RUN [ "$TEST_ROOTS" = 1 ] || exit 0; curl -sfLo /a2.crate https://static.crates.io/crates/a2/a2-0.10.0.crate && \
    echo "f279fc8b1f1a64138f0f4b9cda9be488ae35bc2f8556c7ffe60730f1c07d005a  /a2.crate" | sha256sum -c && \
    tar xzf /a2.crate && mv a2-0.10.0 /a2 && \
    sed -i '/rustls::client::ClientConfig::builder()/,/with_client_auth_cert/ s/\.with_webpki_roots()/.with_root_certificates(test_roots()?)/' /a2/src/client.rs && \
    printf '%s\n' '' 'fn test_roots() -> Result<rustls::RootCertStore, Error> {' \
        '    let file = std::env::var("SSL_CERT_FILE").map_err(|_| io::Error::new(io::ErrorKind::NotFound, "SSL_CERT_FILE"))?;' \
        '    let pem = std::fs::read(file)?;' \
        '    let mut roots = rustls::RootCertStore::empty();' \
        '    roots.add_parsable_certificates(rustls_pemfile::certs(&mut pem.as_slice()).filter_map(|c| c.ok()));' \
        '    Ok(roots)' '}' >> /a2/src/client.rs && \
    grep -q 'with_root_certificates(test_roots()?)' /a2/src/client.rs
ARG JOBS=4
# (--locked: the crates fpush's own Cargo.lock names; with a2 replaced the lock file has to say so)
RUN cd /fpush && if [ "$TEST_ROOTS" = 1 ]; then cargo build --release -j "$JOBS" --config 'patch.crates-io.a2.path="/a2"'; \
    else cargo build --release --locked -j "$JOBS"; fi && cp target/release/fpush /usr/local/bin/fpush

FROM docker.io/library/debian@sha256:110eb7328fd5fe79e6ffe98b9049db1d444f645f6978f5b3575aefdf998d4dea
RUN apt-get update -qq && apt-get install -qqy --no-install-recommends libssl3t64 ca-certificates >/dev/null && rm -rf /var/lib/apt/lists/*
COPY --from=build /usr/local/bin/fpush /usr/local/bin/fpush
COPY --from=build /fpush/LICENSE /usr/share/doc/fpush/LICENSE
# its connections and its errors; not a line a push, which names the phone's token
ENV RUST_LOG=warn,fpush=info,fpush_push=warn
USER 65534:65534
CMD ["fpush", "/etc/fpush/settings.json"]
