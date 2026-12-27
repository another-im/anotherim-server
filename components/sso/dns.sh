# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# One sign-on's part of make dns and make check, read by scripts/dns.sh.
sso_zone() {
    [ "${SSO_PROVIDER:-$(saved compose.env SSO_PROVIDER || echo keycloak)}" = keycloak ] || return 0
    echo "; id.$DOMAIN: our own Keycloak (SSO_PROVIDER=keycloak), your TLS proxy to 127.0.0.1:KEYCLOAK_PORT, 5448 by default (docs/sso.md)"
    a id
}
sso_check_dns() {
    echo "--- one sign-on"
    if fetch "sso.$DOMAIN" / | grep -q 'href="/start"'; then say ok "https://sso.$DOMAIN" "the page people sign in at answers"
    else say WRONG "https://sso.$DOMAIN" "the page does not answer there; needed: your TLS proxy to 127.0.0.1:$(saved compose.env SSO_PORT) (docs/sso.md)"; fi
    _iss=$(saved sso/env OIDC_ISSUER) _h=${_iss#https://} _p=/
    case $_h in */*) _p=/${_h#*/} _h=${_h%%/*} ;; esac
    # (a provider in the company's network may be out of this host's sight; the connector's word counts, below)
    _d=$(fetch "$_h" "${_p%/}/.well-known/openid-configuration" | tr -d ' \n\r')
    case $_d in
        *"\"issuer\":\"$_iss\""*) say ok "the provider" "$_iss answers, and that is its name"
            case $_d in *offline_access*) ;; *) [ "$_iss" = https://accounts.google.com ] || say -- "the provider" "does not say that it knows offline_access, without which nobody can sign in here: look whether it is allowed for the client" ;; esac ;;
        *'"issuer"'*) say WRONG "the provider" "it calls itself $(echo "$_d" | sed -n 's/.*"issuer":"\([^"]*\)".*/\1/p'), and OIDC_ISSUER is $_iss: they must be the same to the letter" ;;
        *) say WRONG "the provider" "nothing at $_iss/.well-known/openid-configuration$([ "$(saved compose.env SSO_PROVIDER)" != keycloak ] || echo "; needed: your TLS proxy to 127.0.0.1:$(saved compose.env KEYCLOAK_PORT) (docs/sso.md)")" ;;
    esac
    if [ -z "${ENGINE:-}" ] || ! _s=$("$here/components/sso/ctl.sh" "$DOMAIN" status 2>/dev/null) || [ -z "$_s" ]; then
        say -- "the connector" "it does not run here, so it cannot be asked"; return
    fi
    case $_s in *'"xmpp":true'*) say ok "the connector" "it is connected to the server" ;;
        *) say WRONG "the connector" "it has no connection to the server: components/sso/ctl.sh $DOMAIN logs" ;; esac
    _b=$(echo "$_s" | sed -n 's/.*"making":\([0-9]*\).*/\1/p')
    [ "${_b:-0}" = 0 ] || say -- "accounts begun" "$_b: the server has not said yet whether they were made; asked again every five minutes"
    _b=$(echo "$_s" | sed -n 's/.*"before":\([0-9]*\).*/\1/p')
    [ "${_b:-0}" = 0 ] || say -- "the provider before" "$_b of its people have not linked their account at the present one yet: nobody asks whether they have left (docs/sso.md, \"Another provider\")"
    _b=$(echo "$_s" | sed -n 's/.*"unasked":\([0-9]*\).*/\1/p')
    [ "${_b:-0}" = 0 ] || say -- "whom you linked or opened" "$_b of them have not signed in on the page since: nobody asks whether they have left (components/sso/ctl.sh $DOMAIN list; docs/sso.md)"
    _b=$(echo "$_s" | sed -n 's/.*"limits":"\(.*\)","old_key".*/\1/p' | sed 's/\\"/"/g')
    [ -z "$_b" ] || say WRONG "the provider's limits" "$_b"
    _t=$(echo "$_s" | sed -n 's/.*"trouble":"\(.*\)","last_good".*/\1/p')
    if [ -n "$_t" ]; then say WRONG "who has left" "$_t"
    else case $_s in *'"last_good":"0001-'*) say -- "who has left" "not asked yet since the connector started: every five minutes" ;;
        *) say ok "who has left" "the provider was asked about everybody at $(echo "$_s" | sed -n 's/.*"last_good":"\([0-9-]*\)T\([0-9:]*\).*/\1 \2/p') UTC" ;; esac; fi
}
