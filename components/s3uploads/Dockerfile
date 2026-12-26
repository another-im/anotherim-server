# s3uploads: files of XEP-0363 in an S3 store (docs/uploads.md). Our own
# program, Go's standard library alone, built and tested here.
FROM docker.io/library/golang:1.27-trixie@sha256:9e90ede802d84ae4c908cea5ebd9751386bd5c925d94e51c45b38844341e4e50 AS build
USER nobody
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-buildvcs=false HOME=/tmp
COPY proxy /src
WORKDIR /src
RUN test -z "$(gofmt -l .)" && go vet . && go test . && go build -trimpath -ldflags='-s -w' -o /tmp/s3uploads .
RUN mkdir /tmp/root && mkdir -m 1777 /tmp/root/tmp

# nothing in it but the program, the public CAs and /tmp; uid 9000 is the server's in each of our images
FROM scratch
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY --from=build --chown=0:0 /tmp/root /
COPY --from=build /tmp/s3uploads /s3uploads
USER 9000:9000
ENTRYPOINT ["/s3uploads"]
