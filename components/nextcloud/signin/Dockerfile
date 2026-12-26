# xmppcheck alone: its tests, a static program, the CA roots.
FROM docker.io/library/golang:1.27-trixie@sha256:9e90ede802d84ae4c908cea5ebd9751386bd5c925d94e51c45b38844341e4e50 AS build
ENV CGO_ENABLED=0
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN go vet ./... && go test ./... \
 && go build -trimpath -ldflags='-s -w' -o /xmppcheck ./cmd/xmppcheck

FROM scratch
LABEL org.opencontainers.image.title="xmppcheck, the sign-in program beside Nextcloud" \
      org.opencontainers.image.licenses="GPL-3.0-only" \
      org.opencontainers.image.source="https://dev.another.im/another-im/anotherim-server"
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build /xmppcheck /xmppcheck
COPY LICENSE /LICENSE
# www-data of the Nextcloud image, who alone reads the token both sides show
USER 33:33
ENTRYPOINT ["/xmppcheck"]
