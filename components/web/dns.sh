# make check for the web client (WEB_ENABLED=yes): the operator's proxy gives the page
# at https://web.<domain>/, and at https://<domain>/.well-known/host-meta, for
# every domain, where the WebSocket is. From 1.5.0 on the page finds the server
# by its own site.json, and the latter is for other web clients alone: `--`, not
# WRONG. An older page lets nobody in without it. It asks another name, so the
# answer must allow that (CORS). Until the operator has set up the first, that
# is no fault of the server's either.
web_check_dns() {
    echo "--- the web client"
    _to="your TLS proxy to 127.0.0.1:$(saved compose.env WEB_PORT || echo 5446) (docs/web.md)"
    case $(fetch "web.$DOMAIN" /healthz | sed -n 1p) in
        *' 200'*) say ok "https://web.$DOMAIN/" "the page is there" ;;
        '') say -- "https://web.$DOMAIN/" "not set up yet: the web client waits for $_to; or WEB_ENABLED=no at make env"
            return 0 ;;
        *) say WRONG "https://web.$DOMAIN/" "something else than the web client answers; needed: $_to" ;;
    esac
    _bad=-- _who="other web clients cannot find the server"
    case $(saved compose.env WEB_IMAGE || :) in *anotherim-js-web:0.*) _bad=WRONG _who="the web client cannot find the server" ;; esac
    for _d in $DOMAIN $more; do
        _at=https://$_d/.well-known/host-meta
        _o=$(fetch "$_d" /.well-known/host-meta | tr -d '\r')
        _ws=$(printf '%s\n' "$_o" | grep -o 'wss://[^"'\'' <>]*' | head -1 || :)
        if [ -z "$_o" ]; then say $_bad "$_at" "nothing answers there, so $_who; needed: $_to"
        elif [ -z "$_ws" ]; then say $_bad "$_at" "it names no WebSocket (wss://), so $_who; needed: $_to, or the file state/$DOMAIN/web/host-meta on that website"
        elif ! printf '%s\n' "$_o" | grep -qi '^access-control-allow-origin: *\*'; then say $_bad "$_at" "names $_ws, but not for other sites; needed: the header Access-Control-Allow-Origin: * (docs/web.md)"
        else say ok "$_at" "$_ws"; fi
    done
}
