# tests/push-fpush.sh's fpush: components/fpush/Dockerfile's image built with
# TEST_ROOTS=1 (BASE), and beside it, in the same container, the stand-ins for
# Apple and Google and the look at the wire (stand.go). Published nowhere.
ARG BASE
FROM docker.io/library/golang@sha256:54b6b88db6fe375c6676625d87d668273f85c6d09153635d0cbba89cba7a207a AS stand
COPY stand.go /src/stand.go
RUN cd /src && go mod init stand >/dev/null 2>&1 && CGO_ENABLED=0 go build -o /stand stand.go

FROM ${BASE}
COPY --from=stand /stand /usr/local/bin/stand
ENV SSL_CERT_FILE=/rig/ca.pem
CMD ["sh", "-c", "stand & exec fpush /etc/fpush/settings.json"]
