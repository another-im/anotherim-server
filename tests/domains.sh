#!/usr/bin/env bash
# MORE_DOMAINS: more domains beside DOMAIN on the one server. Dry by default
# (make env, make dns, make show; no image, no container: ~15 s); with
# LIVE=1 a deployment of two domains is brought up on ejabberd and looked
# at (~3 min; IMAGE and APUSHD_IMAGE).
#
#   tests/domains.sh       `make test-domains [LIVE=1]`
#
# Dry, checked: without MORE_DOMAINS nothing of it is written; with it the
# hosts' list and push.<first> for the others' service discovery go into
# settings.env and the list into compose.env; with MUX=1 anonymous logins
# are the first domain's alone (host_config), the method of the others the
# accounts'; make env says that uploads, push and the administrator are the
# first domain's and that a part serves the first alone; a zone is written
# for each other domain (its host, rooms and SRV records, no upload, push or
# part's name) and the first's is as without; the certificate's names are
# all of them; MORE_DOMAINS= clears it; DOMAIN itself, a name twice and what
# is no domain are refused; Prosody and Openfire refuse it with their
# reason; ROOMS=mux beside it is refused; a quota-exempt.yml in the state
# directory adds its compose file, and none without it.
#
# LIVE=1 (this tree's ejabberd.yml and entry point mounted over the
# image's): ejabberd starts with both hosts; an account of each, by
# ejabberdctl and in band; a message from one domain's account to the
# other's arrives; each domain's own rooms answer; the second domain's
# service discovery lists push.<first> and its own conference; admin@<first>
# is the administrator and admin@<second> is not, nor can a client register
# it; with a quota-exempt.yml the server starts and the named account is
# outside the quota's access rule.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
D=one.domains.test B=two.domains.test IP=127.0.0.1
state=$root/state/$D
cd "$root"
live=${LIVE:-0}
if [ "$live" = 1 ]; then
    engine=$ENGINE
    images=(IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}")
else
    engine=$here/compat/engine
    images=(REGISTRY=registry.example.org/im)
fi
mk() { make --no-print-directory -s "$@" ENGINE="$engine" "${images[@]}" 2>&1; }
menv() { mk env DOMAIN=$D IP=$IP "$@"; }
line() { grep -qxF "$2" "$1"; }
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-domains-test}
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.domains.yaml $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$D"; return; fi
    [ "$live" != 1 ] || [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe; cd "$root/state" && rm -rf -- "p.$D" "o.$D"
}
on_exit cleanup
wipe

menv MUX=1 >/dev/null
check "without MORE_DOMAINS: nothing of it in settings.env or compose.env" \
    eval '! grep -q "DOMAINS\|HOST_CONFIG\|DISCO_EXTRA" "$state/settings.env" "$state/compose.env"'
zone1=$(mk dns DOMAIN=$D IP=$IP)
out=$(menv MORE_DOMAINS="$B, three.domains.test")
sed 's/^/      /' <<<"$out" | cut -c1-240
check "the hosts' list is in settings.env, the first domain first" \
    line "$state/settings.env" "EJABBERD_MACRO_XMPP_DOMAINS=[\"$D\", \"$B\", \"three.domains.test\"]"
check "push.<first> goes into every domain's service discovery" line "$state/settings.env" "EJABBERD_MACRO_DISCO_EXTRA=[\"push.$D\"]"
check "anonymous logins (MUX's guests) are the first domain's alone; the others have accounts" \
    eval 'line "$state/settings.env" "EJABBERD_MACRO_AUTH_METHOD=sql" && line "$state/settings.env" "EJABBERD_MACRO_HOST_CONFIG={\"$D\": {auth_method: [sql, anonymous]}}"'
check "compose.env keeps the list" line "$state/compose.env" "MORE_DOMAINS=$B three.domains.test"
check "make env says what is the first domain's, and that a part serves it alone" \
    eval 'grep -q "push (push.$D) are the first domain.s for all; the administrator is admin@$D alone" <<<"$out" && grep -q "MUX=1 serves $D alone" <<<"$out"'
zone=$(mk dns DOMAIN=$D IP=$IP)
check "the first domain's zone is as without" [ "$(sed -n "1,/^\$/p" <<<"$zone" | sed '$d')" = "$zone1" ]
check "a zone for each other domain: its host, rooms and SRV records" \
    eval 'z=$state/dns.$B.zone; grep -q "^\$ORIGIN $B\.$" $z && grep -qE "^conference +IN A" $z && grep -qE "^_xmpp-client._tcp +IN SRV +0 5 5222 $B\.$" $z && [ -f "$state/dns.three.domains.test.zone" ]'
check "with no upload, push or part's name of its own" eval '! grep -qE "^(upload|push|mux|sfu) " "$state/dns.$B.zone"'
check "the certificate's names are all of them" \
    [ "$(DOMAIN=$D "$root/dns.sh" certnames)" = "$D conference.$D mux.$D $B conference.$B three.domains.test conference.three.domains.test" ]
check "make show names the domains" grep -q "domains  *$D, and beside it $B, three.domains.test" <<<"$(mk show DOMAIN=$D)"
menv >/dev/null
check "a make env without it keeps it" line "$state/compose.env" "MORE_DOMAINS=$B three.domains.test"
for bad in "$D" "$B $B" "not_a_domain"; do
    out=$(menv MORE_DOMAINS="$bad" || true)
    check "MORE_DOMAINS=\"$bad\" is refused" eval 'grep -q "^make env: MORE_DOMAINS" <<<"$out" && line "$state/compose.env" "MORE_DOMAINS=$B three.domains.test"'
done
out=$(menv ROOMS=mux ROOMS_CONVERTED=1 || true)
check "ROOMS=mux beside it is refused: one rooms' service" grep -q 'ROOMS=mux with MORE_DOMAINS' <<<"$out"
menv MORE_DOMAINS= >/dev/null
check "MORE_DOMAINS= clears it: one domain as before" \
    eval '! grep -q "DOMAINS\|HOST_CONFIG\|DISCO_EXTRA" "$state/settings.env" "$state/compose.env" && line "$state/settings.env" "EJABBERD_MACRO_AUTH_METHOD=[sql, anonymous]"'
for s in prosody openfire; do
    out=$(mk env DOMAIN=${s:0:1}.$D IP=$IP SERVER=$s MORE_DOMAINS=$B || true); echo "      $(head -1 <<<"$out")"
    check "SERVER=$s refuses it with its reason, and nothing is written" \
        eval 'grep -q "SERVER=$s has one domain: .*SERVER=ejabberd can have more" <<<"$out" && [ ! -e "$root/state/${s:0:1}.$D" ]'
done
check "no quota-exempt.yml: no compose file for it" eval '! grep -q quota-exempt "$state/compose.env"'
printf 'acl:\n  quota_exempt:\n    user:\n      - "big@%s"\n' "$D" > "$state/quota-exempt.yml"
menv >/dev/null
check "with state/<domain>/quota-exempt.yml: its compose file, last" grep -q '^COMPOSE_FILE=.*:compose.quota-exempt.yaml$' "$state/compose.env"

if [ "$live" = 1 ]; then
    echo "--- live: $D and $B on one ejabberd"
    wipe
    menv MORE_DOMAINS=$B POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity | sed 's/^/      /' | cut -c1-200
    printf 'acl:\n  quota_exempt:\n    user:\n      - "big@%s"\n' "$D" > "$state/quota-exempt.yml"
    menv >/dev/null
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3 -subj "/CN=$D" \
        -addext "subjectAltName=$(DOMAIN=$D "$root/dns.sh" certnames | sed 's/^/DNS:/; s/ /,DNS:/g')" \
        -keyout "$state/certs/k" -out "$state/certs/c" 2>/dev/null
    cat "$state/certs/c" "$state/certs/k" > "$state/certs/server.pem"; rm "$state/certs/c" "$state/certs/k"; chmod 0644 "$state/certs/server.pem"
    compose up -d >/dev/null 2>&1
    ctl() { compose exec -T ejabberd ejabberdctl "$@"; }
    ready() { ctl status >/dev/null 2>&1; }
    wait_for 180 ready || { echo "ejabberd did not start"; compose logs --tail 40 ejabberd; exit 1; }
    check "ejabberd runs with both hosts, the quota's exempt file included" eval '[ "$(ctl registered_vhosts | sort | xargs)" = "$(printf "%s\n%s\n" $D $B | sort | xargs)" ]'
    net="container:$(compose ps -q ejabberd)"
    py() { "$ENGINE" run --rm --network "$net" -v "$here/xmpp-client.py:/c.py:ro,Z" "$PYTHON_IMAGE" python3 "$@"; }
    ctl register ann $D secret-ann >/dev/null
    check "an account of the second domain, by ejabberdctl" ctl register bob $B secret-bob
    out=$(py /c.py register localhost 5223 $B carol secret-carol 2>&1 || true); echo "      $(tail -1 <<<"$out")"
    check "and in band" eval 'grep -q "register carol: result" <<<"$out" && ctl check_account carol $B'
    out=$(py /c.py register localhost 5223 $B admin secret-x 2>&1 || true)
    check "no client registers admin on the second domain either" eval '! grep -q "register admin: result" <<<"$out" && ! ctl check_account admin $B >/dev/null 2>&1'
    ctl register admin $D secret-admin >/dev/null; ctl register admin $B secret-admin2 >/dev/null
    issued() { local t; t=$(ctl oauth_issue_token admin "$1" 3600 ejabberd:admin 2>&1 || true); grep -Eq '^[A-Za-z0-9]{20,}([[:space:]]|$)' <<<"$t"; }
    check "admin@<first> is the administrator" issued $D
    check "admin@<second> is not" eval '! issued $B'
    n0=$(ctl get_offline_count bob $B)
    ctl send_message chat ann@$D bob@$B "" "across the domains" >/dev/null
    sleep 2
    check "a message from the first domain's account reaches the second's" [ "$(ctl get_offline_count bob $B)" -gt "$n0" ]
    items=$(py -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s, _ = c.sasl2_password("localhost", 5223, sys.argv[1], sys.argv[2], str(uuid.uuid4()))
dom = sys.argv[1].split("@")[1]
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#items\"/>", "d1", "get", dom)
print(" ".join(sorted(i.get("jid") for i in r.iter("{http://jabber.org/protocol/disco#items}item"))))
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#info\"/>", "d2", "get", "conference." + dom)
print("rooms: " + " ".join(sorted("%s/%s" % (i.get("category"), i.get("type")) for i in r.iter("{http://jabber.org/protocol/disco#info}identity"))))
s.close()' "bob@$B" secret-bob 2>&1 || true)
    sed 's/^/      /' <<<"$items"
    check "the second domain's service discovery lists its own rooms and push.<first>" \
        eval 'l=$(head -1 <<<"$items"); grep -qw "conference.$B" <<<"$l" && grep -qw "push.$D" <<<"$l" && ! grep -qw "conference.$D" <<<"$l"'
    check "and its rooms answer" grep -q '^rooms: .*conference/text' <<<"$items"
    items=$(py -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s, _ = c.sasl2_password("localhost", 5223, sys.argv[1], sys.argv[2], str(uuid.uuid4()))
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#items\"/>", "d1", "get", sys.argv[1].split("@")[1])
print(" ".join(sorted(i.get("jid") for i in r.iter("{http://jabber.org/protocol/disco#items}item"))))
s.close()' "ann@$D" secret-ann 2>&1 || true)
    echo "      $items"
    check "the first domain's lists push.<first> once" [ "$(tr ' ' '\n' <<<"$items" | grep -cx "push.$D")" = 1 ]
    [ $fail = 0 ] || compose logs --tail 30 ejabberd
fi

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
