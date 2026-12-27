# The web client's part of make env (WEB_ENABLED=yes), read by scripts/env.sh.
#
#   compose.env   WEB_PORT, its port on the host's loopback (5446), kept
#   state/<domain>/web/host-meta, host-meta.json   where the server's
#                 WebSocket is (XEP-0156), rewritten: the client reads them
#                 at https://<domain>/.well-known/, which the operator's proxy
#                 passes to the client's container (docs/web.md). One for
#                 every domain of the deployment: the address is the first's,
#                 whose certificate the server has, and it takes them all.
#   state/<domain>/web/site.json   the deployment's domains, DOMAIN first, each with
#                 that address: what the page proposes to who signs in or
#                 makes an account (compose/web-site.yaml: /site.json)

web_check() {
    web_port=$(keep compose.env WEB_PORT 5446)
    case $web_port in ''|0*|*[!0-9]*) die "WEB_PORT is a port, not '$web_port'" ;; esac
    [ "$web_port" -le 65535 ] || die "WEB_PORT is a port, not '$web_port'"
    [ "$web_port" != "$upload_port" ] || die "WEB_PORT=$web_port is the uploads' port (UPLOAD_PORT)"
}

web_compose() { echo "WEB_PORT=$web_port"; }

web_files() { echo compose/web-site.yaml; }

web_write() {
    mkdir -p "$state/web"
    chmod 0755 "$state/web"      # the container's user reads it; nobody else of the host enters state/<domain>/
    web_ws=wss://$DOMAIN:5443/$(cget web "websocket_$SERVER")
    (umask 022
     printf '%s\n' '<?xml version="1.0" encoding="utf-8"?>' '<XRD xmlns="http://docs.oasis-open.org/ns/xri/xrd-1.0">' \
        "  <Link rel=\"urn:xmpp:alt-connections:websocket\" href=\"$web_ws\"/>" '</XRD>' > "$state/web/host-meta"
     printf '{"links":[{"rel":"urn:xmpp:alt-connections:websocket","href":"%s"}]}\n' "$web_ws" > "$state/web/host-meta.json"
     # (in place, never by a new file: the container has this one)
     printf '[%s]\n' "$(for d in $DOMAIN $more; do printf '{"domain":"%s","websocket":"%s"}\n' "$d" "$web_ws"; done | paste -sd, -)" > "$state/web/site.json")
    echo "make env: the web client: $(web_show)" >&2
}

# for make env, make setup's end and make show: what it waits for
web_show() {
    echo "https://web.$DOMAIN/ is there once you have set it up: its DNS record (make dns), a certificate for it and one for $DOMAIN, and in your TLS proxy the two servers of docs/web.md, both to 127.0.0.1:$(saved compose.env WEB_PORT || echo 5446)"
}
