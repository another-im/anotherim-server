#!/usr/bin/env bash
# DOMAINS: several domains on the one server. Dry by default
# (make env, make dns, make show; no image, no container: ~15 s); with
# LIVE=1 a deployment of two domains is brought up on ejabberd and looked
# at (~3 min; IMAGE and APUSHD_IMAGE).
#
#   tests/domains.sh       `make test-domains [LIVE=1]`
#
# Dry, checked: with one domain nothing of it is written; with it the
# hosts' list and push.<first> for the others' service discovery go into
# settings.env and the list into compose.env; with GUESTS_ENABLED=1 anonymous logins
# are the first domain's alone (host_config), the method of the others the
# accounts'; make env says that uploads, push and the administrator are the
# first domain's and that a part serves the first alone; a zone is written
# for each other domain (its host, rooms and SRV records, no upload, push or
# part's name) and the first's is as without; the certificate's names are
# all of them; the first alone clears it; a name twice, what is no domain,
# another DOMAIN beside it and the list in another order are refused; the
# list of 202612.2 is taken over; Prosody and Openfire refuse it with their
# reason; WITH_MUX=yes beside it gives one MUX a domain that has rooms
# (ROOMS_DOMAINS; not given: all), each conference.<its domain> with a
# secret, an env and a store of its own and no voice, the first domain's
# keeping the voice, the guests and its secret, and taking the accounts of
# a domain without rooms as its own for making rooms; the names and zones
# follow; a quota-exempt.yml of 202612.1 in the state directory is refused.
#
# LIVE=1 (this tree's ejabberd.yml and entry point mounted over the
# image's): ejabberd starts with both hosts; an account of each, by
# ejabberdctl and in band; a message from one domain's account to the
# other's arrives; each domain's own rooms answer; the second domain's
# service discovery lists push.<first> and its own conference and uploads;
# an account of each domain uploads a file and reads it back, the first's
# at its address as with one domain, the second's at that address with its
# domain after the path and in a directory of its own, which goes when the
# account is deleted while the first's stays;
# admin@<first>
# is the administrator and admin@<second> is not, nor can a client register
# it. With MUX_IMAGE too: WITH_MUX=yes for the two
# domains, each one's own MUX connected as conference.<its domain>, the
# second without voice.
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
    images=(IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}" ${MUX_IMAGE:+MUX_IMAGE="$MUX_IMAGE"})
else
    engine=$here/compat/engine
    images=(REGISTRY=registry.example.org/im)
fi
mk() { make --no-print-directory -s "$@" ENGINE="$engine" "${images[@]}" 2>&1; }
menv() { mk env DOMAIN=$D IP=$IP "$@"; }
line() { grep -qxF "$2" "$1"; }
project anotherim-domains-test
[ "$live" != 1 ] || project_free
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.domains.yaml:$(tests/noports.sh "$state") $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$D"; return; fi
    [ "$live" != 1 ] || [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe; cd "$root/state" && rm -rf -- "p.$D" "o.$D"
}
on_exit cleanup
wipe

menv >/dev/null
check "one domain: nothing of it in settings.env or compose.env" \
    eval '! grep -q "DOMAINS\|HOST_CONFIG\|DISCO_EXTRA" "$state/settings.env" "$state/compose.env"'
zone1=$(mk dns DOMAIN=$D IP=$IP)
out=$(mk env DOMAINS="$D, $B, three.domains.test" IP=$IP)      # DOMAIN is the first of them
sed 's/^/      /' <<<"$out" | cut -c1-240
check "the hosts' list is in settings.env, the first domain first" \
    line "$state/settings.env" "EJABBERD_MACRO_XMPP_DOMAINS=[\"$D\", \"$B\", \"three.domains.test\"]"
check "push.<first> goes into every domain's service discovery" line "$state/settings.env" "EJABBERD_MACRO_DISCO_EXTRA=[\"push.$D\"]"
list=DOMAINS=$D,$B,three.domains.test
check "compose.env keeps the list, all of them" line "$state/compose.env" "$list"
check "make env says what is the first domain's" \
    eval 'grep -q "push (push.$D) is the first domain.s for all; the administrator is admin@$D alone" <<<"$out"'
zone=$(mk dns DOMAIN=$D IP=$IP)
check "the first domain's zone is as without" [ "$(sed -n "1,/^\$/p" <<<"$zone" | sed '$d')" = "$zone1" ]
check "a zone for each other domain: its host, rooms and SRV records" \
    eval 'z=$state/dns.$B.zone; grep -q "^\$ORIGIN $B\.$" $z && grep -qE "^conference +IN A" $z && grep -qE "^_xmpp-client._tcp +IN SRV +0 5 5222 $B\.$" $z && [ -f "$state/dns.three.domains.test.zone" ]'
check "with no upload, push or part's name of its own" eval '! grep -qE "^(upload|push|sfu) " "$state/dns.$B.zone"'
check "the certificate's names are all of them" \
    [ "$(DOMAIN=$D "$root/scripts/dns.sh" certnames)" = "$D conference.$D $B conference.$B three.domains.test conference.three.domains.test" ]
check "make show names the domains" grep -q "domains  *$D, and beside it $B, three.domains.test" <<<"$(mk show DOMAIN=$D)"
menv WITH_WEB=1 >/dev/null
check "the web client proposes each of them, the first domain first, at the one address" \
    [ "$(cat "$state/web/site.json")" = "[$(for d in $D $B three.domains.test; do printf '{"domain":"%s","websocket":"wss://%s:5443/websocket"},' $d $D; done | sed 's/,$//')]" ]
menv WITH_WEB=0 >/dev/null
check "make env DOMAIN=<the first> alone keeps it" line "$state/compose.env" "$list"
for bad in "$D,$B,$D" "$D $B $B" "$D,not_a_domain"; do
    out=$(menv DOMAINS="$bad" || true)
    check "DOMAINS=\"$bad\" is refused" eval 'grep -q "^make env: DOMAINS" <<<"$out" && line "$state/compose.env" "$list"'
done
check "DOMAIN beside DOMAINS is the first of them, or refused" grep -q "DOMAIN=$D is not the first of DOMAINS=$B,$D\." <<<"$(menv DOMAINS=$B,$D || true)"
out=$(mk env DOMAINS=$B,$D,three.domains.test IP=$IP || true); echo "      $(head -1 <<<"$out")"
check "the list in another order, which would be another deployment: refused, naming this one" \
    eval 'grep -q "$D has a deployment of its own, state/$D\. .*DOMAINS=$D,\.\.\. Nothing was written" <<<"$out" && [ ! -e "$root/state/$B" ]'
check "and one of the others on its own" eval 'grep -q "$B is a domain of the deployment state/$D," <<<"$(mk env DOMAIN=$B IP=$IP || true)" && [ ! -e "$root/state/$B" ]'
check "every other command takes DOMAINS too" grep -q "domains  *$D, and beside it $B" <<<"$(mk show DOMAINS=$D,$B)"
# the names it had
sum=$(cksum < "$state/compose.env")
sed -i "s/^DOMAINS=.*/MORE_DOMAINS=$B three.domains.test/" "$state/compose.env"
check "a compose.env of 202612.2 (MORE_DOMAINS) is read" grep -q "domains  *$D, and beside it $B, three.domains.test" <<<"$(mk show DOMAIN=$D)"
menv >/dev/null
check "  and is DOMAINS after the next make env, the first domain in front" [ "$(cksum < "$state/compose.env")" = "$sum" ]
out=$(menv DOMAIN_MORE="$B three.domains.test")
check "the old name given is taken, and the new one said" eval 'line "$state/compose.env" "$list" && grep -q "DOMAIN_MORE=$B three.domains.test is $list now; the old name is understood until 2027.02" <<<"$out"'
# WITH_MUX=yes with more domains: one MUX a domain that has rooms
T=three.domains.test
key() { sed -n 's/^COMPONENT_SECRET=//p' "$1"; }
out=$(menv WITH_MUX=yes ENABLE_GUESTS=1 ROOMS_DOMAINS="$D $B")
first=$(key "$state/mux/env")
sed 's/^/      /' <<<"$out" | grep 'rooms' | cut -c1-260
check "WITH_MUX=yes with it: anonymous logins (the guests) are the first domain's alone; the others have accounts" \
    eval 'line "$state/settings.env" "EJABBERD_MACRO_AUTH_METHOD=sql" && line "$state/settings.env" "EJABBERD_MACRO_HOST_CONFIG={\"$D\": {auth_method: [sql, anonymous]}}"'
check "and a MUX of its own for the second domain, its env and a secret of its own" \
    eval 'e=$state/mux-$B/env; line $e "MUX_DOMAIN=conference.$B" && line $e "MUX_SERVER=$B" && [ -n "$(key $e)" ] && [ "$(key $e)" != "$first" ]'
check "the first domain's MUX is conference.<first>" line "$state/mux/env" "MUX_DOMAIN=conference.$D"
check "the server's component map names both, each with its own secret" \
    line "$state/secrets.env" "EJABBERD_MACRO_MUX_COMPONENT={conference.$D: {password: $first}, conference.$B: {password: $(key "$state/mux-$B/env")}}"
r=$state/compose.rooms.yaml
check "compose.rooms.yaml is among compose's files, last of MUX's" grep -q "^COMPOSE_FILE=.*:compose/mux.yaml:state/$D/compose.rooms.yaml" "$state/compose.env"
check "it has the second domain's MUX: its own env and store, no voice" \
    eval 'grep -q "^  mux-two-domains-test:" $r && grep -q "state/$D/mux-$B/env" $r && grep -q "mux-two-domains-test:/var/lib/mux" $r && grep -q "\"-voice\", \"off\"" $r'
check "it is written out: the image, the server, and takes nothing by extends" eval 'grep -qF "image: \${MUX_IMAGE:?}" $r && grep -q "MUX_HOST: ejabberd" $r && ! grep -q "extends:" $r'
check "and the first one's creation policy: the accounts of the domain without rooms are local to it" \
    grep -q "\"-policy-local\", \"$D $T\"" $r
check "make env says who has rooms, who has none and where its accounts make theirs" \
    eval 'grep -q "one of its own is conference.$B" <<<"$out" && grep -q "$T has no rooms of its own: its accounts make theirs on conference.$D" <<<"$out" && grep -q "no voice and no guests there" <<<"$out"'
check "the certificate's names: rooms for the two, none for the third" \
    [ "$(DOMAIN=$D "$root/scripts/dns.sh" certnames)" = "$D conference.$D $B conference.$B $T" ]
mk dns DOMAIN=$D IP=$IP >/dev/null
check "the zones: conference for the second, none for the third" \
    eval 'grep -qE "^conference +IN A" "$state/dns.$B.zone" && ! grep -q conference "$state/dns.$T.zone" && grep -qE "^_xmpp-client" "$state/dns.$T.zone"'
second=$(key "$state/mux-$B/env")
menv >/dev/null
check "a second make env keeps every secret and the list" \
    eval '[ "$(key "$state/mux-$B/env")" = "$second" ] && [ "$(key "$state/mux/env")" = "$first" ] && line "$state/compose.env" "ROOMS_DOMAINS=$D $B"'
out=$(menv ROOMS_DOMAINS="$B" || true)
check "ROOMS_DOMAINS without the first domain is refused" grep -q "ROOMS_DOMAINS leaves out $D" <<<"$out"
out=$(menv ROOMS_DOMAINS="$D elsewhere.test" || true)
check "and one that names a domain that is not the deployment's" grep -q 'elsewhere.test is not a domain of this deployment' <<<"$out"
menv ROOMS_DOMAINS= >/dev/null
check "ROOMS_DOMAINS= : every domain has its MUX, and nobody's accounts are added to the first's policy" \
    eval '[ -f "$state/mux-$T/env" ] && ! grep -q policy-local $r && grep -q "^  mux-three-domains-test:" $r && [ "$(key "$state/mux-$B/env")" = "$second" ]'
menv WITH_MUX=no >/dev/null
listeners=$({ cat ejabberd/ejabberd.yml components/*/ejabberd.yml 2>/dev/null || true; } | grep -v "^ *#" | grep "module: ejabberd_service")
check "every component's listener gives it its own name alone (global_routes: false; $(wc -l <<<"$listeners") listeners)" \
    eval '[ "$(wc -l <<<"$listeners")" -ge 5 ] && ! grep -v "global_routes: false" <<<"$listeners"'
check "back to the server's own rooms: no MUX among compose's files and no guests" \
    eval '! grep -q compose.rooms "$state/compose.env" && ! grep -q compose.mux "$state/compose.env" && ! grep -q "HOST_CONFIG" "$state/settings.env"'
out=$(menv ROOMS_DOMAINS="$D" || true)
check "ROOMS_DOMAINS without WITH_MUX=yes is refused" grep -q 'ROOMS_DOMAINS is for WITH_MUX=yes with several DOMAINS' <<<"$out"
menv DOMAINS=$D >/dev/null
check "the first alone takes the others out: one domain as before" \
    eval '! grep -q "DOMAINS\|HOST_CONFIG\|DISCO_EXTRA" "$state/settings.env" "$state/compose.env" && line "$state/settings.env" "EJABBERD_MACRO_AUTH_METHOD=sql"'
for s in prosody openfire; do
    out=$(mk env DOMAIN=${s:0:1}.$D IP=$IP SERVER=$s DOMAINS=${s:0:1}.$D,x.domains.test || true); echo "      $(head -1 <<<"$out")"
    check "SERVER=$s refuses it with its reason, and nothing is written" \
        eval 'grep -q "SERVER=$s has one domain: .*SERVER=ejabberd can have more" <<<"$out" && [ ! -e "$root/state/${s:0:1}.$D" ]'
done
printf 'acl:\n  quota_exempt:\n    user:\n      - "big@%s"\n' "$D" > "$state/quota-exempt.yml"
check "with a quota-exempt.yml of 202612.1 make env stops and names quota.sh" grep -q "quota-exempt.yml is not read any more. .*quota.sh $D set <name> messages unlimited" <<<"$(menv || true)"
rm "$state/quota-exempt.yml"

if [ "$live" = 1 ]; then
    echo "--- live: $D and $B on one ejabberd"
    wipe
    menv DOMAINS=$D,$B REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity | sed 's/^/      /' | cut -c1-200
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3 -subj "/CN=$D" \
        -addext "subjectAltName=$(DOMAIN=$D "$root/scripts/dns.sh" certnames | sed 's/^/DNS:/; s/ /,DNS:/g')" \
        -keyout "$state/certs/k" -out "$state/certs/c" 2>/dev/null
    cat "$state/certs/c" "$state/certs/k" > "$state/certs/server.pem"; rm "$state/certs/c" "$state/certs/k"; chmod 0644 "$state/certs/server.pem"
    compose up -d >/dev/null 2>&1
    ctl() { compose exec -T ejabberd ejabberdctl "$@"; }
    ready() { ctl status >/dev/null 2>&1; }
    wait_for 180 ready || { echo "ejabberd did not start"; compose logs --tail 40 ejabberd; exit 1; }
    check "ejabberd runs with both hosts" eval '[ "$(ctl registered_vhosts | sort | xargs)" = "$(printf "%s\n%s\n" $D $B | sort | xargs)" ]'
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
    check "the second domain's service discovery lists its own rooms and uploads, and push.<first>" \
        eval 'l=$(head -1 <<<"$items"); grep -qw "conference.$B" <<<"$l" && grep -qw "push.$D" <<<"$l" && grep -qw "upload.$B" <<<"$l" && ! grep -qw "conference.$D" <<<"$l" && ! grep -qw "upload.$D" <<<"$l"'
    out=$(py /c.py upload localhost 5223 bob@$B secret-bob upload.$B http://localhost:5445 2>&1 || true); sed 's/^/      /' <<<"$out" | cut -c1-200
    out1=$(py /c.py upload localhost 5223 ann@$D secret-ann upload.$D http://localhost:5445 2>&1 || true)
    check "an account of the first domain uploads and reads its file back, as with one domain" \
        eval 'grep -q "^put: 201" <<<"$out1" && grep -q "^get through .*: 200 same" <<<"$out1" && grep -q "^put https://upload.$D/files/" <<<"$out1"'
    check "an account of the second domain uploads to its own service, on the first's name with the domain after the path, and reads its file back" \
        eval 'grep -q "^put: 201" <<<"$out" && grep -q "^get through .*: 200 same" <<<"$out" && grep -q "^put https://upload.$D/files/$B/" <<<"$out"'
    dirs() { compose exec -T ejabberd sh -c "ls /opt/ejabberd/upload/$1 2>/dev/null | grep -c '^[0-9a-f]\{40\}\$'" 2>/dev/null || true; }
    check "its file is in the second domain's own directory, the first's in the first's" eval '[ "$(dirs $B)" = 1 ] && [ "$(dirs "")" = 1 ]'
    ctl unregister bob $B >/dev/null
    sleep 2
    check "the account of the second domain deleted: its files are gone, the first domain's untouched" eval '[ "$(dirs $B)" = 0 ] && [ "$(dirs "")" = 1 ]'
    check "and its rooms answer" grep -q '^rooms: .*conference/text' <<<"$items"
    items=$(py -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s, _ = c.sasl2_password("localhost", 5223, sys.argv[1], sys.argv[2], str(uuid.uuid4()))
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#items\"/>", "d1", "get", sys.argv[1].split("@")[1])
print(" ".join(sorted(i.get("jid") for i in r.iter("{http://jabber.org/protocol/disco#items}item"))))
s.close()' "ann@$D" secret-ann 2>&1 || true)
    echo "      $items"
    check "the first domain's lists push.<first> and upload.<first> once each, and not the second's uploads" \
        eval '[ "$(tr " " "\n" <<<"$items" | grep -cx "push.$D")" = 1 ] && [ "$(tr " " "\n" <<<"$items" | grep -cx "upload.$D")" = 1 ] && ! grep -qw "upload.$B" <<<"$items"'
    hooks_whole compose exec -T ejabberd
    [ $fail = 0 ] || compose logs --tail 30 ejabberd
    if [ -n "${MUX_IMAGE:-}" ]; then
        echo "--- live: WITH_MUX=yes, a MUX for each of the two domains"
        compose down -v >/dev/null 2>&1 || true
        wipe
        menv DOMAINS=$D,$B WITH_MUX=yes REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 | sed 's/^/      /' | grep rooms | cut -c1-220
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3 -subj "/CN=$D" \
            -addext "subjectAltName=$(DOMAIN=$D "$root/scripts/dns.sh" certnames | sed 's/^/DNS:/; s/ /,DNS:/g')" \
            -keyout "$state/certs/k" -out "$state/certs/c" 2>/dev/null
        cat "$state/certs/c" "$state/certs/k" > "$state/certs/server.pem"; rm "$state/certs/c" "$state/certs/k"; chmod 0644 "$state/certs/server.pem"
        compose up -d >/dev/null 2>&1
        wait_for 180 ready || { echo "ejabberd did not start"; compose logs --tail 40 ejabberd; exit 1; }
        logged() { local l; l=$(compose logs --no-log-prefix "$1" 2>&1) && grep -- "$2" <<<"$l" >/dev/null; }
        wait_for 120 logged mux "connected as conference.$D" || true
        check "the first domain's MUX is connected as conference.$D" logged mux "connected as conference.$D"
        wait_for 120 logged mux-two-domains-test "connected as conference.$B" || true
        check "the second domain's own MUX is connected as conference.$B" logged mux-two-domains-test "connected as conference.$B"
        # (what goes to the wrong MUX is answered bad-request there, or not at all: many questions, since it was a share of them)
        ctl register ann $D secret-ann >/dev/null; ctl register bob $B secret-bob >/dev/null
        net="container:$(compose ps -q ejabberd)"       # (another one than before)
        for who in "ann@$D secret-ann" "bob@$B secret-bob"; do
            out=$(py -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s, _ = c.sasl2_password("localhost", 5223, sys.argv[1], sys.argv[2], str(uuid.uuid4()))
n = 0
for i in range(20):
    for dom in sys.argv[3:]:
        r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#info\"/>", "q%d%s" % (i, dom), "get", "conference." + dom)
        n += r.get("type") == "result" and r.get("from") == "conference." + dom
print("answered", n)
s.close()' $who $D $B 2>&1 || true)
            check "${who%% *} asks the rooms of both domains 20 times each, and each time theirs answer" eval 'grep -x "answered 40" <<<"$out" >/dev/null || { tail -n 3 <<<"$out"; false; }'
        done
        check "and runs without voice" eval '! logged mux-two-domains-test "livekit: started"'
        check "the first one has it" logged mux "livekit: started"
        hooks_whole compose exec -T ejabberd
        [ $fail = 0 ] || { compose ps; compose logs --tail 20 mux mux-two-domains-test; }
    fi
fi

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
