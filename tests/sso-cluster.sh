#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# One sign-on in a cluster of ejabberd, live: three nodes, one connector and
# our own Keycloak, every network closed.
#
#   tests/sso-cluster.sh [IMAGE]     `make test-sso-cluster`
#
# IMAGE (ejabberd's), APUSHD_IMAGE, SSO_IMAGE. KEEP=1 leaves it up. ~10 min.
#
# Checked: nobody registers on any node; the first visit makes an account
# that is good on each; a new password holds on each at once, the one before
# on none (each node has a cache of its own); somebody who leaves is shut:
# the session on a node the connector is not connected to ends, and no node
# lets them in; the node the connector is connected to is killed: it takes
# another, the page goes on, who leaves then is shut, and the node that comes
# back knows it; and its host gone without a word: the same.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=ssocluster.test
. "$here/cluster-rig.sh"
D=$DOMAIN
: "${SSO_IMAGE:?}"
export DOMAIN RIG=$root/state/.rig-$D LOG_DRIVER=${LOG_DRIVER:-json-file}
P=$COMPOSE_PROJECT_NAME
wipe_rig() { [ ! -e "$RIG" ] || rm -rf "$RIG" 2>/dev/null || as_root rm -rf "$RIG"; }
gone() { rig_cleanup; [ "${KEEP:-0}" = 1 ] || wipe_rig; }
on_exit gone
trap 'echo "FAIL  tests/sso-cluster.sh ended at line $LINENO"' ERR
[ ! -e "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"
wipe_rig; mkdir -p "$RIG"
(cd "$RIG"
 openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=the rig's CA" -addext keyUsage=critical,keyCertSign -keyout ca.key -out ca.pem
 openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=sso.$D" -keyout proxy.key -out proxy.csr
 openssl x509 -req -in proxy.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -out proxy.pem -extfile <(echo "subjectAltName=DNS:sso.$D,DNS:id.$D"; echo "authorityKeyIdentifier=keyid")
 chmod 0644 *) 2>/dev/null

rig_env WITH_SSO=yes SSO_PROVIDER=keycloak REGISTRATION_VIA= SSO_IMAGE="$SSO_IMAGE" TLS_CA_BUNDLE="$RIG/ca.pem"
set -a; . <(grep -E '^(SSO_|KEYCLOAK_)' "$state/compose.env"); set +a
COMPOSE="$COMPOSE --project-directory $root"
COMPOSE_FILE=$COMPOSE_FILE:components/sso/compose.yaml:components/sso/compose.keycloak.yaml:tests/sso/compose.yaml:tests/sso/compose.keycloak.yaml:tests/sso/compose.cluster.yaml
export COMPOSE_FILE=$(tr : '\n' <<<"$COMPOSE_FILE" | sed "s|^\([^/]\)|$root/\1|" | paste -sd:)
rig_up

box_of() { compose ps -aq "$1"; }
ctl() { compose exec -T sso /sso ctl "$@" 2>&1; }
browse() { local cmd=$1; shift; "$ENGINE" run --rm --network "${P}_rig" -v "$here/sso/browser.py:/b.py:ro,z" -v "$RIG:/rig:ro,z" "$PYTHON_IMAGE" python3 /b.py "$cmd" $D "$@" 2>&1 || true; }
of() { python3 -c 'import json,sys
try: print(json.loads(sys.argv[2]).get(sys.argv[1], ""))
except ValueError: pass' "$1" "$(tail -n 1 <<<"$2")"; }
show() { sed 's/^/      /' <<<"$1" | cut -c1-300; }
opens() { x mechs "ejabberd$1" 5223 "$2@$D" "$3" SCRAM-SHA-256 2>&1 | grep '^sasl SCRAM-SHA-256: accepted' >/dev/null; }   # opens NODE NAME PASSWORD
on_all() { local n; for n in ${nodes:-1 2 3}; do opens $n "$@" || { echo "      not on ejabberd$n"; return 1; }; done; }
on_none() { local n; for n in ${nodes:-1 2 3}; do ! opens $n "$@" || { echo "      on ejabberd$n"; return 1; }; done; }
told() { grep -q '"xmpp":true' <<<"$(ctl status)"; }
listed() { grep -qE "^$1 +$2" <<<"$(ctl list)"; }
at() { part_on "sso.$D" "${1:-1}"; }
realm() { [ "$("$ENGINE" inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$(box_of keycloak-setup)" 2>/dev/null)" = "exited 0" ]; }
kc() { compose exec -T keycloak /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/rigadm; }
uid() { kc get users -r main -q username=$1 -q exact=true --fields id --format csv 2>/dev/null | tr -d '"\r'; }
able() { kc update users/$(uid $1) -r main -s enabled=$2 >/dev/null 2>&1 || check "Keycloak sets $1 to enabled=$2" false; }
person() { kc create users -r main -s username=$1 -s enabled=true -s email=$1@corp.test -s firstName=$1 -s lastName=Test >/dev/null 2>&1 &&
    kc set-password -r main --username $1 --new-password "$1-pw" >/dev/null 2>&1; }
session() { : > "$work/$2.log"; (x idle "ejabberd$1" 5223 "$2@$D" "$3" answer 150 > "$work/$2.log" 2>&1 || true; date +%s >> "$work/$2.log") & bg_pids+=($!); wait_for 30 grep -q '^present' "$work/$2.log"; }     # session NODE NAME PASSWORD
ended() { grep -qE '^[0-9]{10}$' <<<"$(tail -n 1 "$work/$1.log")" && ! grep -q '^open' "$work/$1.log"; }
visit() { out=$(browse visit $1 $1-pw); show "$out"; pw=$(of password "$out"); [ "$(of address "$out")" = "$1@$D" ] && [ -n "$pw" ]; }

check "Keycloak has its realm" wait_for 400 realm
check "the connector is connected" wait_for 120 told
n0=$(at); check "to one node (ejabberd${n0:-?})" eval '[[ "$n0" =~ ^[123]$ ]]'
nets=$("$ENGINE" network ls --filter "label=com.docker.compose.project=$P" --format '{{.Name}}')
check "every network is closed" eval '[ -n "$nets" ] && for n in $nets; do [ "$("$ENGINE" network inspect -f "{{.Internal}}" "$n")" = true ] || { echo "      not $n"; exit 1; }; done'
wait_for 30 kc config credentials --server http://localhost:8080 --realm master --user admin --password "$(cat "$state/sso/admin-password")" >/dev/null 2>&1 || check "the administrator signs in to Keycloak" false
for u in ann bob cid dan eve fay; do person $u || check "Keycloak has $u" false; done
for n in 1 2 3; do
    out=$(x register "ejabberd$n" 5223 $D guest$n secret 2>&1 || true)
    check "nobody registers on ejabberd$n ($out)" grep -q "^register guest$n: no form" <<<"$out"
done

check "ann's first visit" visit ann; pa=$pw
check "her password is good on each node" on_all ann "$pa"
check "bob, cid and eve too" eval 'visit bob && pb=$pw && visit cid && pc=$pw && visit eve && pe=$pw && on_all bob "$pb" && on_all cid "$pc" && on_all eve "$pe"'
check "a wrong one on none" on_none ann wrong

out=$(browse again ann ann-pw); new=$(of password "$out")
check "a new password from the page: good on each node" eval '[ -n "$new" ] && on_all ann "$new"'
check "the one before on none" on_none ann "$pa"; pa=$new

far=$((n0 % 3 + 1))
session $far bob "$pb"; able bob false; t=$SECONDS
check "bob leaves, while he sits on ejabberd$far and the connector on ejabberd$n0: shut" wait_for 60 listed bob "shut by the provider"
check "his session there has ended ($((SECONDS - t)) s)" wait_for 15 ended bob
check "no node lets him in" on_none bob "$pb"
check "the others are in" on_all ann "$pa"
able bob true; check "let back in: on each node" eval 'wait_for 60 listed bob open && on_all bob "$pb"'

echo "the node of the connector is killed"
o1=$((n0 % 3 + 1)) o2=$(((n0 + 1) % 3 + 1)); nodes="$o1 $o2"
kill_node $n0; t=$SECONDS
elsewhere() { n1=$(at $o1); [[ "$n1" =~ ^[123]$ ]] && [ "$n1" != "$n0" ] && told; }
wait_for 90 elsewhere || true; took=$((SECONDS - t))
check "it takes another within a minute (ejabberd${n1:-?}, $took s)" eval '[[ "${n1:-}" =~ ^[123]$ ]] && [ "$n1" != "$n0" ] && [ "$took" -le 60 ]'
check "the first visit of somebody new" visit dan; pd=$pw
check "good on both that live" on_all dan "$pd"
session $o2 cid "$pc"; able cid false
check "cid leaves now: shut, and out" eval 'wait_for 60 listed cid "shut by the provider" && wait_for 15 ended cid && on_none cid "$pc"'
start_node $n0; wait_for 90 all_three || true
check "the node that is back does not let him in, and does the others" eval 'nodes=$n0; on_none cid "$pc" && on_all ann "$pa" && on_all dan "$pd"'
nodes=

echo "the nodes have lost sight of one, and the connector sees all"
n0=$(at); far=$((n0 % 3 + 1)) o2=$(((n0 + 1) % 3 + 1)) nodes=
on_all dan "$pd" || true         # each node remembers him now
session $far dan "$pd"
cut_off() { # cut_off NODE: it and the others know one another by cookies that do not match, so they stay parted. (The same
            # foreign one on both sides would match: a blip. That is tests/cluster-parted.sh's)
    local n; for n in 1 2 3; do [ $n = $1 ] || {
        echo "erlang:set_cookie('ejabberd@ejabberd$n', here), erlang:disconnect_node('ejabberd@ejabberd$n')." | erl_eval $1 >/dev/null
        echo "erlang:set_cookie('ejabberd@ejabberd$1', there), erlang:disconnect_node('ejabberd@ejabberd$1')." | erl_eval $n >/dev/null; }; done; }
cut_off $far; sleep 5
alone() { [ "$(on $far list_cluster 2>/dev/null | grep -c '^ejabberd@')" = 1 ]; }
check "ejabberd$far stands alone" wait_for 60 alone
able dan false
check "dan leaves, who sits there: shut" wait_for 60 listed dan "shut by the provider"
check "out of the node that does not see the others, and kept out" eval 'wait_for 40 ended dan && on_none dan "$pd"'
check "the others are in on each" on_all ann "$pa"
# (one lost node parts all three: the connector shuts at each by itself, and opens where it is)
able dan true; check "let back in, at the connector's node" eval 'wait_for 60 listed dan open && opens $n0 dan "$pd"'
echo "      on the node that stands alone: $(opens $far dan "$pd" && echo in || echo "not in, until it is restarted")"
# (parted nodes heal when all but one are stopped, and only then started: docs/cluster.md)
stop_node $far; stop_node $o2
echo "erlang:set_cookie('ejabberd@ejabberd$far', erlang:get_cookie())." | erl_eval $n0 >/dev/null     # (the one that ran on)
start_node $far; start_node $o2; wait_for 120 all_three || true
check "healed: the three see each other, and he is in on each" eval 'all_three && on_all dan "$pd"'

echo "the host of the connector's node is gone without a word"
wait_for 60 eval 'n0=$(at); [[ "$n0" =~ ^[123]$ ]]' || { echo "FAIL  the connector is on none of the nodes"; compose logs --tail 60 sso 2>&1 | cut -c1-300; exit 1; }
o1=$((n0 % 3 + 1)) o2=$(((n0 + 1) % 3 + 1)); nodes="$o1 $o2"
vanish_node $n0; t=$SECONDS
wait_for 120 elsewhere || true; took=$((SECONDS - t))
check "it takes another within a minute and a half (ejabberd${n1:-?}, $took s)" eval '[[ "${n1:-}" =~ ^[123]$ ]] && [ "$n1" != "$n0" ] && [ "$took" -le 90 ]'
able eve false
check "eve leaves now: shut on both that live" eval 'wait_for 90 listed eve "shut by the provider" && on_none eve "$pe"'
wait_for 120 eval 'visit fay' || true; pf=$pw
check "and somebody new gets in" eval '[ -n "$pf" ] && on_all fay "$pf"'
"$ENGINE" network connect "$net" "$(box $n0)" >/dev/null 2>&1 || true; new_node $n0; wait_for 90 all_three || true
check "that node, made anew: eve is out there too" eval 'nodes=$n0; on_none eve "$pe" && on_all fay "$pf"'

[ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; compose logs --tail 60 sso 2>&1 | cut -c1-300; }
exit $fail
