#!/usr/bin/env bash
# A rolling upgrade: three nodes on the older image (OLD_IMAGE, ours on
# 26.09) with accounts, rooms, archives, push registrations, FAST tokens
# and remembered clients, then one node at a time to IMAGE, its volume
# kept, while tests/cluster-loss.py's people write.
#
#   OLD_IMAGE=... tests/cluster-roll.sh [IMAGE]
#
# At every step: the cluster holds (each node lists the three), a chat and
# a room across an old node and a new one, an affiliation set on a new
# node read by a room that then starts on an old one, a push for a
# registration made before, the errors in the nodes' logs. At the end:
# the token logs in, the archives, the remembered clients and the rooms'
# affiliations are there, and mnesia's tables are those of a cluster
# made new on IMAGE (FRESH=0 skips that).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=roll.test
. "$here/cluster-rig.sh"
OLD_IMAGE=${OLD_IMAGE:?the image to upgrade from}
each=${SECONDS_EACH:-30}
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
export IMAGE1=$OLD_IMAGE IMAGE2=$OLD_IMAGE IMAGE3=$OLD_IMAGE
rig_env
# what 202612.2 reads under its own names (until 2027.02): on a deployment its own tree wrote them for it, and the newer image goes
# by the new names beside them
printf 'EJABBERD_MACRO_%s\n' POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity ANONYMOUS_POW=auto >>"$state/settings.env"
rig_up
version() { on "$1" status 2>/dev/null | sed -n 's/^ejabberd \([^ ]*\) is running.*/\1/p'; }
versions() { echo "$(version 1) $(version 2) $(version 3)"; }
show() { sed 's/^/      /' <<<"$out"; }
# the tables of a node's mnesia, their columns with them
tables() { echo 'lists:sort([{T, mnesia:table_info(T, attributes), mnesia:table_info(T, storage_type), mnesia:table_info(T, type)} || T <- mnesia:system_info(tables)]).' | erl_eval "$1" | tr -d ' \n'; }
# errors N: what node N's log calls an error or a crash since it was last asked
errors() {
    local l n was; was=$(cat "$work/read.$1" 2>/dev/null || echo 0)
    l=$("$ENGINE" logs "$(box "$1")" 2>&1); n=$(wc -l <<<"$l")
    [ "$n" -ge "$was" ] || was=0        # a new container
    tail -n +$((was + 1)) <<<"$l" | sed 's/\x1b\[[0-9;]*m//g' | grep -E '\[(error|critical)\]|CRASH' || true
    echo "$n" >"$work/read.$1"
}
errors_all() {
    for n in 1 2 3; do
        l=$(errors $n); c=$(grep -c . <<<"$l" || true)
        echo "      ejabberd$n: $c errors in its log"
        [ "$c" = 0 ] || sed 's/^[-0-9 :.]*//; s/<[0-9.]*>/<pid>/g' <<<"$l" | cut -c1-230 | sort | uniq -c | sort -rn | head -4 | sed 's/^/        /'
    done
}

echo "the older cluster"
old=$(version 1)
check "three nodes on $old ($(versions))" [ "$(versions)" = "$old $old $old" ]
accounts ann bob carol dave pa >/dev/null
tok=$(x token ejabberd1 5223 "ann@$DOMAIN" secret-ann phone 2>&1 | sed -n 's/^token //p')
check "ann's phone has a FAST token" [ -n "$tok" ]
clients() { x iqto ejabberd$1 5223 "ann@$DOMAIN" secret-ann "ann@$DOMAIN" get "<list xmlns='urn:xmpp:cam:0'/>" 2>&1 | tr ' ' '\n' | grep -cx client || true; }
clients_old=$(clients 1)
out=$(x push ejabberd2 5223 "pa@$DOMAIN" secret-pa "bob@$DOMAIN" Bob "push.$DOMAIN" tok-pa pushModule=demo \
    "apushEncryptionPublicKey=$(head -c 32 /dev/urandom | base64)" 2>&1 || true)
check "pa's phone registers for pushes" has enabled
rings() { compose logs --no-log-prefix apushd1 apushd2 apushd3 2>&1 | grep -c "msg=pushed .*#$(printf %s tok-pa | sha256sum | cut -c1-8).* kind=message" || true; }
out=$(x xmuc 5223 "old@conference.$DOMAIN" "ann@$DOMAIN" secret-ann ejabberd1 "bob@$DOMAIN" secret-bob ejabberd2 "carol@$DOMAIN" secret-carol ejabberd3 2>&1 || true)
tag=$(sed -n 's/^tag //p' <<<"$out")
check "a room with a history" has "three gets two's message: yes"
# member ROOM WHO: WHO made a member of ROOM by ann, its owner, through node N
member() {
    x iqto "ejabberd$1" 5223 "ann@$DOMAIN" secret-ann "$2@conference.$DOMAIN" set \
        "<query xmlns='http://jabber.org/protocol/muc#admin'><item affiliation='member' jid='$3@$DOMAIN'/></query>" 2>&1 || true
}
# members N ROOM: who is a member, asked through node N
members() {
    x iqto "ejabberd$1" 5223 "ann@$DOMAIN" secret-ann "$2@conference.$DOMAIN" get \
        "<query xmlns='http://jabber.org/protocol/muc#admin'><item affiliation='member'/></query>" 2>&1 || true
}
out=$(member 1 old bob)
check "bob a member of it ($out)" grep -q '^iq: result' <<<"$out"
errors_all

people_start
phase older; sleep "$each"
for n in 3 2 1; do
    echo "ejabberd$n to $IMAGE"
    phase "to-new-$n"; pushlog "apushd$n"; t=$(date +%s)
    stop_node "$n"
    export "IMAGE$n=$IMAGE"
    start_node "$n"
    wait_for 90 all_three || true
    echo 0 >"$work/read.$n"
    echo "      ejabberd$n away $(($(date +%s) - t)) s"
    check "each node lists the three ($(versions))" all_three
    everybody_home; sleep "$each"
    o=$((n % 3 + 1)) p=$(((n + 1) % 3 + 1))
    out=$(x xchat 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob "ejabberd$n" "ejabberd$o" "ejabberd$p" 2>&1 || true)
    check "a chat across ejabberd$n, ejabberd$o and ejabberd$p, both archived" \
        eval 'has "bob (ejabberd$o) got alice'"'"'s (ejabberd$n) message: yes" "alice (ejabberd$n) got bob'"'"'s message: yes" "alice'"'"'s device on ejabberd$p got its carbon: yes" && grep -q "a2b b2a in" <<<"$out"'
    [ "$fail" = 0 ] || show
    for m in "$n" "$o" "$p"; do
        r=made$n$m
        out=$(x xmuc 5223 "$r@conference.$DOMAIN" "ann@$DOMAIN" secret-ann "ejabberd$m" "bob@$DOMAIN" secret-bob "ejabberd$o" "carol@$DOMAIN" secret-carol "ejabberd$n" 2>&1 || true)
        check "a room made through ejabberd$m (it runs on ejabberd$(room_on $r $n)): everybody hears everybody" \
            has "three gets two's message: yes" "owner gets two's message: yes" "two gets three's message: yes"
        has "three gets two's message: yes" || show
    done
    # an affiliation set through this node, the room then started anew on another
    r=made$n$n
    out=$(member "$n" $r dave)
    check "dave a member of a room, set through ejabberd$n ($out)" grep -q '^iq: result' <<<"$out"
    echo "case mod_muc:find_online_room(<<\"$r\">>, <<\"conference.$DOMAIN\">>) of {ok, P} -> mod_muc_room:shutdown(P); E -> E end." | erl_eval "$n" >/dev/null 2>&1 || true
    sleep 2
    check "the room's process ended" [ -z "$(room_on $r $n)" ]
    out=$(members "$o" $r)
    check "the room started again through ejabberd$o ($(version $o)), on ejabberd$(room_on $r $n || true): dave is a member ($(cut -c1-90 <<<"$out"))" grep -q '^iq: result query item' <<<"$out"
    b=$(rings)
    x send "ejabberd$o" 5223 "bob@$DOMAIN" secret-bob "pa@$DOMAIN" "step $n" >/dev/null
    wait_for 15 eval '[ "$(rings)" -gt "$b" ]' || true; sleep 2
    check "pa's phone, registered before, rung once ($(($(rings) - b)))" [ "$(($(rings) - b))" = 1 ]
    errors_all
done
phase newer; sleep "$each"
people_end

echo "the newer cluster"
new=$(version 1)
# (two releases of ours can have one version of ejabberd: the image says which this is)
images=$(for n in 1 2 3; do "$ENGINE" inspect -f '{{.Image}}' "$(box $n)"; done | sort -u)
check "three nodes on $new ($(versions)), of the newer image" eval '[ "$(versions)" = "$new $new $new" ] &&
    [ "$images" = "$("$ENGINE" image inspect -f "{{.Id}}" "$IMAGE")" ] && [ "$images" != "$("$ENGINE" image inspect -f "{{.Id}}" "$OLD_IMAGE")" ]'
out=$(x tokenlogin ejabberd3 5223 "ann@$DOMAIN" "$tok" phone 2>&1 || true)
check "ann's token of before logs in ($out)" has "token login: accepted"
check "ann's clients, remembered before, are listed ($clients_old before, $(clients 2) now)" eval '[ "$clients_old" -gt 0 ] && [ "$(clients 2)" -ge "$clients_old" ]'
out=$(x archive ejabberd2 5223 "bob@$DOMAIN" secret-bob "old@conference.$DOMAIN" 2>&1 || true)
check "the old room's history" has "archived: m2 $tag" "archived: m3 $tag"
out=$(members 3 old)
check "and its member ($(cut -c1-90 <<<"$out"))" grep -q '^iq: result query item' <<<"$out"
errors_all
if [ "${FRESH:-1}" = 1 ]; then
    for n in 1 2 3; do tables $n >"$work/tables.$n"; done
    compose down -v >/dev/null 2>&1 || true
    compose up -d >/dev/null 2>&1 || true
    for n in 1 2 3; do started $n || true; done
    wait_for 120 all_three || true
    tables 1 >"$work/tables.fresh"
    for n in 1 2 3; do
        check "ejabberd$n's mnesia has the tables of a cluster made new on $new" cmp -s "$work/tables.$n" "$work/tables.fresh"
        cmp -s "$work/tables.$n" "$work/tables.fresh" ||
            diff <(sed 's/},{/},\n{/g' "$work/tables.$n") <(sed 's/},{/},\n{/g' "$work/tables.fresh") | cut -c1-250 | head -20 | sed 's/^/        /' || true
    done
fi

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
