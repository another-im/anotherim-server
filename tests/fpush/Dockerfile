# fpush, Monal's push App Server (github.com/monal-im/fpush, MIT), at one
# commit, beside stand-ins for Apple and Google (stand.go), for
# tests/push-fpush.sh. Built and run here alone, published nowhere.
#
# fpush's own code is as it is upstream. It has no setting for Apple's
# address, and the library it reaches Apple by (a2) trusts the public
# authorities compiled into it and nothing else, so one call in a2 is
# replaced: it trusts the file SSL_CERT_FILE names, the test's own
# authority, and nothing else. This fpush therefore cannot talk to Apple,
# whatever it is given. Google's side reads SSL_CERT_FILE by itself.
FROM docker.io/library/golang:1.25 AS stand
COPY stand.go /src/stand.go
RUN cd /src && go mod init stand >/dev/null 2>&1 && CGO_ENABLED=0 go build -o /stand stand.go

FROM docker.io/library/rust:1.90-slim-trixie AS fpush
ARG FPUSH_COMMIT=9c69814d60d22eb4c7fe6ce97f409b40ae1e61fc
ARG JOBS=2
RUN apt-get update -qq && apt-get install -qqy --no-install-recommends git curl pkg-config libssl-dev ca-certificates >/dev/null
RUN git init -q /fpush && cd /fpush && git fetch -q --depth 1 https://github.com/monal-im/fpush "$FPUSH_COMMIT" && git checkout -q FETCH_HEAD
RUN curl -sfLo /a2.crate https://static.crates.io/crates/a2/a2-0.10.0.crate && \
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
RUN cd /fpush && cargo build --release -j "$JOBS" --config 'patch.crates-io.a2.path="/a2"' && cp target/release/fpush /usr/local/bin/fpush

FROM docker.io/library/debian:trixie-slim
RUN apt-get update -qq && apt-get install -qqy --no-install-recommends libssl3t64 >/dev/null && rm -rf /var/lib/apt/lists/*
COPY --from=stand /stand /usr/local/bin/stand
COPY --from=fpush /usr/local/bin/fpush /usr/local/bin/fpush
ENV RUST_LOG=info SSL_CERT_FILE=/rig/ca.pem
CMD ["sh", "-c", "stand & exec fpush /rig/settings.json"]
