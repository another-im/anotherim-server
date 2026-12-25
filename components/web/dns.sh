# make check for the web client (WEB=1): the operator's proxy gives the page
# at https://web.<domain>/, and at https://<domain>/.well-known/host-meta, for
# every domain, where the WebSocket is. Without the latter nobody can sign in
# with an address alone. The page of web.<domain> asks another name, so the
# answer must allow that (CORS).
web_check_dns() {
    echo "--- the web client"
    _to="your TLS proxy to 127.0.0.1:$(saved compose.env WEB_PORT || echo 5446) (docs/web.md)"
    case $(fetch "web.$DOMAIN" /healthz | sed -n 1p) in
        *' 200'*) say ok "https://web.$DOMAIN/" "the page is there" ;;
        '') say WRONG "https://web.$DOMAIN/" "nothing answers there; needed: $_to" ;;
        *) say WRONG "https://web.$DOMAIN/" "something else than the web client answers; needed: $_to" ;;
    esac
    for _d in $DOMAIN $more; do
        _at=https://$_d/.well-known/host-meta
        _o=$(fetch "$_d" /.well-known/host-meta | tr -d '\r')
        _ws=$(printf '%s\n' "$_o" | grep -o 'wss://[^"'\'' <>]*' | head -1 || :)
        if [ -z "$_o" ]; then say WRONG "$_at" "nothing answers there, so the web client cannot find the server; needed: $_to"
        elif [ -z "$_ws" ]; then say WRONG "$_at" "it names no WebSocket (wss://), so the web client cannot find the server; needed: $_to, or the file state/$DOMAIN/web/host-meta on that website"
        elif ! printf '%s\n' "$_o" | grep -qi '^access-control-allow-origin: *\*'; then say WRONG "$_at" "names $_ws, but not for other sites; needed: the header Access-Control-Allow-Origin: * (docs/web.md)"
        else say ok "$_at" "$_ws"; fi
    done
}
