# The connector alone: its tests, a static program, the CA roots.
# make image-sso
FROM docker.io/library/golang:1.27-trixie@sha256:9e90ede802d84ae4c908cea5ebd9751386bd5c925d94e51c45b38844341e4e50 AS build
ENV CGO_ENABLED=0
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN go vet ./... && go test ./... \
 && go build -trimpath -ldflags='-s -w' -o /sso . \
 && mkdir -m 0700 /store

FROM scratch
LABEL org.opencontainers.image.title="sso, one sign-on for anotherim-server" \
      org.opencontainers.image.licenses="MPL-2.0" \
      org.opencontainers.image.source="https://dev.another.im/another-im/anotherim-server"
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build /sso /sso
COPY --from=build --chown=65532:65532 /store /var/lib/sso
USER 65532:65532
VOLUME /var/lib/sso
EXPOSE 8080
ENTRYPOINT ["/sso"]
