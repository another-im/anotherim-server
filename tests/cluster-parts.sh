#!/usr/bin/env bash
# What runs beside a cluster, on the three nodes of
# tests/compose.cluster-test.yaml: the group rooms (MUX), its guests and
# the Telegram gateway, one instance each on a host of its own
# (tests/compose.cluster-parts.yaml), and what each node serves by itself
# (uploads, certificates, a plain push registration).
#
#   MUX_IMAGE=... TACKYGRAM_IMAGE=... tests/cluster-parts.sh [IMAGE]
#   PARTS="uploads certs push rooms guests telegram loss"   these alone (all)
#
# uploads  put on each node, read through each: nine pairs.
# certs    a renewed certificate in state/<domain>/certs: what each node
#          serves without a restart, before and after ejabberdctl
#          reload_config, a session open meanwhile kept.
# push     a plain XEP-0357 registration made on one node, the message
#          through another, the App Server's component on a third: one push.
# rooms    users on the three nodes in one MUX room, and seen in a channel of it
#          (made here; it takes encrypted messages alone), the room's history read through each node; the node MUX is
#          connected to stopped: it connects to another by itself, how
#          long that takes, and the history is there.
# guests   a guest on each node in turn in a MUX room with a member on the
#          next; nothing of it left when it leaves; twenty logins an
#          address on each node (the bound is a node's); a guest whose
#          node is killed: its session goes, what it left stays (said).
# telegram the gateway (no Telegram behind it) answers users of every
#          node, disco and the registration form; its privilege reaches a
#          session on another node (a stand-in in its place); its node
#          stopped, it connects to another.
# mail     (DELTAGRAM_IMAGE, MAILHOST_IMAGE) the mail side: its two names
#          connected and granted, found by users of every node; a password
#          asked about; then mails are sent while the node the gateway
#          is connected to is killed: each one the mail server took is in
#          the mailbox and in the archive once, and people sign in all
#          the while.
# loss     tests/cluster-loss.py's people write while the node MUX is
#          connected to is stopped, comes back, and another is killed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=parts3.test
. "$here/cluster-rig.sh"
each=${SECONDS_EACH:-30}
PARTS=${PARTS:-uploads certs push rooms guests telegram mail loss}
wants() { case " $PARTS " in *" $1 "*) ;; *) return 1 ;; esac; }
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
rig_env
rig_up
accounts ann bob carol dave fay >/dev/null
show() { sed 's/^/      /' <<<"$out"; }
# moved NAME FROM: the component is connected to one node, not FROM
moved() { local n; n=$(part_on "$1" "$(($2 % 3 + 1))"); [ -n "$n" ] && [ "$n" != "$2" ]; }

if wants uploads; then
    echo "uploads"
    for n in 1 2 3; do
        out=$(x upload ejabberd$((n % 3 + 1)) 5223 "fay@$DOMAIN" secret-fay "upload.$DOMAIN" \
            http://ejabberd$n:5445 http://ejabberd1:5445 http://ejabberd2:5445 http://ejabberd3:5445 2>&1 || true)
        check "a slot of ejabberd$((n % 3 + 1))'s, put on ejabberd$n" has "put: 201"
        for m in 1 2 3; do check "and read through ejabberd$m" has "get through http://ejabberd$m:5445: 200 same"; done
    done
fi

if wants certs; then
    echo "certificates"
    old=$(x cert 5223 "$DOMAIN" ejabberd1 | cut -d' ' -f2)
    holdlog=$work/hold
    x hold ejabberd2 5223 "dave@$DOMAIN" secret-dave 90 >"$holdlog" 2>&1 & bg_pids+=($!)
    wait_for 20 grep -qxF ready "$holdlog" || true
    cp "$state/certs/server.pem" "$work/old.pem"
    mv "$state/certs/server.pem" "$work/moved.pem"
    certs                                           # another of the same names, in the same file
    chmod 0644 "$state/certs/server.pem"
    new=$(openssl x509 -in "$state/certs/server.pem" -outform DER | sha256sum | cut -c1-16)
    check "another certificate in state/$DOMAIN/certs ($old, now $new)" [ "$old" != "$new" ]
    sleep 15
    out=$(x cert 5223 "$DOMAIN" ejabberd1 ejabberd2 ejabberd3); show
    echo "      by itself after 15 s: $(grep -c "$new" <<<"$out" || true) of 3 nodes serve it"
    on 1 reload_config >/dev/null; sleep 3
    out=$(x cert 5223 "$DOMAIN" ejabberd1 ejabberd2 ejabberd3); show
    echo "      after ejabberdctl reload_config on ejabberd1 alone: $(grep -c "$new" <<<"$out" || true) of 3"
    on 2 reload_config >/dev/null; on 3 reload_config >/dev/null; sleep 3
    out=$(x cert 5223 "$DOMAIN" ejabberd1 ejabberd2 ejabberd3); show
    check "reload_config on every node: each serves the new one, no restart" [ "$(grep -c "$new" <<<"$out")" = 3 ]
    check "a session open since before is still there" eval 'grep -q "^dave@$DOMAIN/" <<<"$(on 1 connected_users)"'
fi

if wants push; then
    echo "a plain push registration"
    # (the gateway has the same name: with both connected the server gives each push to one of the two)
    if [ -n "${TACKYGRAM_IMAGE:-}" ]; then
        compose stop tackygram >/dev/null 2>&1
        wait_for 60 eval '[ -z "$(part_on "telegram.$DOMAIN" 2)" ]' || true
    fi
    x appserver ejabberd3 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" 60 >"$work/app" 2>&1 & bg_pids+=($!)
    wait_for 20 grep -qxF ready "$work/app" || true
    check "the App Server is connected to ejabberd3, and nothing else by that name" \
        eval 'grep -qxF ready "$work/app" && [ "$(part_on "telegram.$DOMAIN" 2)" = 3 ]'
    out=$(x push ejabberd1 5223 "carol@$DOMAIN" secret-carol "bob@$DOMAIN" Bob "telegram.$DOMAIN" plain-1 - 2>&1 || true)
    check "carol registers through ejabberd1, no form" has enabled
    x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "carol@$DOMAIN" "hello" >/dev/null
    wait_for 15 grep -q '^publish plain-1 ' "$work/app" || true
    sleep 5
    check "bob's message through ejabberd2, the App Server on ejabberd3: one push ($(grep -c '^publish plain-1 ' "$work/app" || true))" \
        [ "$(grep -c '^publish plain-1 ' "$work/app")" = 1 ]
    wait_for 60 eval '[ -z "$(part_on "telegram.$DOMAIN")" ]' || true
    [ -z "${TACKYGRAM_IMAGE:-}" ] || compose start tackygram >/dev/null 2>&1
fi

if wants rooms && [ -n "${MUX_IMAGE:-}" ]; then
    echo "MUX ($MUX_IMAGE, $mux)"
    wait_for 60 eval '[ "$(mux_said "connected as $mux")" -gt 0 ]' || true
    at=$(part_on "$mux")
    check "one MUX connected, to one node (ejabberd${at:-?})" eval '[[ "$at" =~ ^[123]$ ]]'
    out=$(x muxroom ejabberd1 5223 "ann@$DOMAIN" secret-ann "$mux" town 2>&1 || true); show
    check "a room made through ejabberd1" has "created town@$mux"
    room=town@$mux
    out=$(x iqto ejabberd2 5223 "ann@$DOMAIN" secret-ann "$room" set \
        "<create-channel xmlns='https://ns.another.im/mux/0'><x xmlns='jabber:x:data' type='submit'><field var='slug'><value>dev</value></field><field var='name'><value>dev</value></field><field var='kind'><value>text</value></field></x></create-channel>" 2>&1 || true); show
    check "a channel made through ejabberd2" grep -q '^iq: result' <<<"$out"
    talk() { out=$(x xmuc 5223 "$1" "ann@$DOMAIN" secret-ann ejabberd1 "bob@$DOMAIN" secret-bob ejabberd2 "carol@$DOMAIN" secret-carol ejabberd3 2>&1 || true); }
    talk "$room"; show
    check "$room: users on the three nodes see and hear each other" \
        has "two (ejabberd2) sees three's (ejabberd3) presence: yes" "three gets two's message: yes" \
        "owner gets two's message: yes" "two gets three's message: yes"
    tag=$(sed -n 's/^tag //p' <<<"$out")
    for n in 1 2 3; do
        out=$(x archive ejabberd$n 5223 "bob@$DOMAIN" secret-bob "$room" 2>&1 || true)
        check "its history through ejabberd$n" has "archived: m2 $tag" "archived: m3 $tag"
    done
    # a channel beside the room's own takes encrypted messages alone (MUX's design), which this client has not
    talk "town.dev@$mux"
    check "town.dev@$mux: they see each other in the channel" has "two (ejabberd2) sees three's (ejabberd3) presence: yes" "owner (ejabberd1) sees three's presence: yes"
    if [[ "$at" =~ ^[123]$ ]]; then
        o1=$((at % 3 + 1)) o2=$(((at + 1) % 3 + 1))
        stop_node "$at" & sp=$!; t=$(date +%s)
        wait_for 90 moved "$mux" "$at" || true
        took=$(($(date +%s) - t)); wait $sp || true
        now=$(part_on "$mux" $o1)
        check "ejabberd$at stopped: MUX connects to another node by itself (ejabberd${now:-?}, $took s after the stop began)" \
            eval '[[ "$now" =~ ^[123]$ ]] && [ "$now" != "$at" ]'
        out=$(x mucafter 5223 "$room" "$tag" "bob@$DOMAIN" secret-bob ejabberd$o1 "carol@$DOMAIN" secret-carol ejabberd$o2 2>&1 || true); show
        check "the room's history, and a message across" eval 'has "the room'"'"'s archive through ejabberd$o1: m2 m3" "three (ejabberd$o2) gets two'"'"'s (ejabberd$o1) message: yes"'
        start_node "$at"; wait_for 60 all_three || true
        out=$(x mucafter 5223 "$room" "$tag" "bob@$DOMAIN" secret-bob "ejabberd$at" "carol@$DOMAIN" secret-carol ejabberd$o2 2>&1 || true)
        check "ejabberd$at back: its users in the room again" has "three (ejabberd$o2) gets two's (ejabberd$at) message: yes"
        check "and MUX connected once ($(part_on "$mux" $o1))" [ "$(part_on "$mux" $o1)" = "$now" ]
    fi
fi

if wants guests && [ -n "${MUX_IMAGE:-}" ]; then
    echo "guests"
    room=salon@$mux
    x muxroom ejabberd1 5223 "ann@$DOMAIN" secret-ann "$mux" salon >/dev/null 2>&1 || true
    left() { sql "select (select count(*) from vcard where username = '$1') + (select count(*) from private_storage where username = '$1') + (select count(*) from last where username = '$1')"; }
    for n in 1 2 3; do
        m=$((n % 3 + 1))
        out=$(x xguest 5223 "$DOMAIN" ejabberd$n "$room" "ann@$DOMAIN" secret-ann ejabberd$m 0 2>&1 || true); show
        check "a guest on ejabberd$n and a member on ejabberd$m hear each other" \
            has "guest (ejabberd$n) in the room: echoed" "member (ejabberd$m) hears the guest: yes" "guest hears the member: yes"
        g=$(sed -n 's/^guest: \([0-9]*\)@.*/\1/p' <<<"$out")
        sleep 3
        check "and nothing of it is left when it has gone ($(left "${g:-0}") rows)" eval '[ -n "$g" ] && [ "$(left "$g")" = 0 ]'
    done
    sleep 61        # the login window
    out=$(x anonflood ejabberd1 5223 "$DOMAIN" 22; x anonflood ejabberd2 5223 "$DOMAIN" 22); show
    check "one address: twenty logins on ejabberd1, and twenty more on ejabberd2 (the bound is a node's)" \
        [ "$(grep -c '^accepted 20 refused 2$' <<<"$out")" = 2 ]
    sleep 61
    x xguest 5223 "$DOMAIN" ejabberd2 "$room" "ann@$DOMAIN" secret-ann ejabberd3 120 >"$work/guest" 2>&1 & bg_pids+=($!)
    wait_for 60 grep -qxF ready "$work/guest" || true
    g=$(sed -n 's/^guest: \([0-9]*\)@.*/\1/p' "$work/guest")
    before=$(left "${g:-0}")
    kill_node 2; sleep 15
    echo "      its node killed: $before rows before, $(left "${g:-0}") after 15 s"
    check "its session is gone from the cluster" eval '[ -n "$g" ] && ! grep -q "^$g@" <<<"$(on 1 connected_users)"'
    start_node 2; wait_for 60 all_three || true; sleep 10
    # by design (docs/guests.md): in a cluster only a node that starts alone sweeps
    echo "      its node back: $(left "${g:-0}") rows of it stay, until a node starts with no other running"
fi

if wants telegram && [ -n "${TACKYGRAM_IMAGE:-}" ]; then
    echo "the Telegram gateway ($TACKYGRAM_IMAGE)"
    tg=telegram.$DOMAIN
    wait_for 90 eval '[ -n "$(part_on "$tg")" ]' || true
    at=$(part_on "$tg")
    check "one gateway connected, to one node (ejabberd${at:-?})" eval '[[ "$at" =~ ^[123]$ ]]'
    granted() { grep -q 'the server grants the roster' <<<"$(compose logs --no-log-prefix tackygram 2>&1)"; }
    wait_for 30 granted || true
    check "it is granted the roster" granted
    asks() {    # asks WHEN N...: users on the nodes N get its answers
        local w=$1 n; shift
        for n; do
            out=$(x info ejabberd$n 5223 "bob@$DOMAIN" secret-bob "$tg" 2>&1 || true)
            check "$w: a user on ejabberd$n finds it ($out)" grep -q '^info: result' <<<"$out"
            out=$(x iqto ejabberd$n 5223 "bob@$DOMAIN" secret-bob "$tg" get "<query xmlns='jabber:iq:register'/>" 2>&1 || true)
            check "and gets its registration form ($(cut -c1-90 <<<"$out"))" grep -q '^iq: result query ' <<<"$out"
        done
    }
    asks "at first" 1 2 3
    if [[ "$at" =~ ^[123]$ ]]; then
        o1=$((at % 3 + 1)) o2=$(((at + 1) % 3 + 1))
        stop_node "$at" & sp=$!; t=$(date +%s)
        wait_for 90 moved "$tg" "$at" || true
        took=$(($(date +%s) - t)); wait $sp || true
        now=$(part_on "$tg" $o1)
        check "ejabberd$at stopped: the gateway connects to another node by itself (ejabberd${now:-?}, $took s after the stop began)" \
            eval '[[ "$now" =~ ^[123]$ ]] && [ "$now" != "$at" ]'
        asks "after that" $o1 $o2
        start_node "$at"; wait_for 60 all_three || true
        asks "ejabberd$at back" "$at"
    fi
    compose stop tackygram >/dev/null 2>&1
    for n in 2 3; do
        out=$(x xroster 5223 "$tg" "$(own TELEGRAM_COMPONENT)" 5350 ejabberd1 "dave@$DOMAIN" secret-dave ejabberd$n "contact$n@$tg" 2>&1 || true); show
        check "the gateway's privilege, the gateway on ejabberd1, the user's session on ejabberd$n: a roster push" \
            has "roster set by the component: result" "the session on ejabberd$n got the roster push: yes"
    done
fi

if wants mail && [ -n "${DELTAGRAM_IMAGE:-}" ]; then
    echo "the mail side ($DELTAGRAM_IMAGE)"
    dg=delta.$DOMAIN
    mail() { "$ENGINE" run --rm --network "$net" --cpus 0.25 -v "$here/cluster-mail.py:/m.py:ro,z" "$PYTHON_IMAGE" python3 /m.py "$@" 2>&1; }
    healthy() { compose exec -T mailhost /usr/local/bin/health >/dev/null 2>&1; }
    check "the mail server is up" wait_for 120 healthy
    both() { [ -n "$(part_on "$dg" "${1:-1}")" ] && [ -n "$(part_on "email.$DOMAIN" "${1:-1}")" ]; }
    check "the gateway's two names are connected" wait_for 120 both
    dg_granted() { grep -q 'the server grants the roster' <<<"$(compose logs --no-log-prefix deltagram 2>&1)"; }
    check "it is granted the roster" wait_for 30 dg_granted
    for n in 1 2 3; do
        out=$(x info ejabberd$n 5223 "bob@$DOMAIN" secret-bob "$dg" 2>&1 || true)
        check "a user on ejabberd$n finds it ($out)" grep '^info: result' <<<"$out" >/dev/null
    done
    out=$(mail login mailhost "bob@$DOMAIN" secret-bob); check "bob's mailbox takes his password ($out)" grep '^yes' <<<"$out" >/dev/null
    out=$(mail login mailhost "bob@$DOMAIN" wrong); check "  and no wrong one ($out)" grep '^no' <<<"$out" >/dev/null
    at=$(part_on "$dg"); at=${at%% *}
    if [[ "$at" =~ ^[123]$ ]]; then
        o1=$((at % 3 + 1)) o2=$(((at + 1) % 3 + 1))
        mark=m$$
        mail send mailhost "ann@$DOMAIN" secret-ann "bob@$DOMAIN" $mark 15 > "$work/sent" & sending=$!
        sleep 8; echo "      $(grep -c '^took' "$work/sent" || true) taken, the gateway is on ejabberd$at: killed"
        kill_node "$at"; t=$(date +%s)
        # (dave has not signed in before: nothing of his is remembered)
        out=$(mail login mailhost "dave@$DOMAIN" secret-dave); check "a node dead, dave signs in for the first time ($out s)" grep '^yes' <<<"$out" >/dev/null
        out=$(mail login mailhost "fay@$DOMAIN" wrong); check "  a wrong password is still no ($out s)" grep '^no' <<<"$out" >/dev/null
        elsewhere() { local n; for x in "$dg" "email.$DOMAIN"; do n=$(part_on "$x" $o1); n=${n%% *}; [ -n "$n" ] && [ "$n" != "$at" ] || return 1; done; }
        wait_for 90 elsewhere || true; took=$(($(date +%s) - t))
        check "the gateway's two names are on another node ($took s)" elsewhere
        check "  within a minute" [ "$took" -le 60 ]
        for n in $o1 $o2; do
            out=$(x info ejabberd$n 5223 "bob@$DOMAIN" secret-bob "$dg" 2>&1 || true)
            check "a user on ejabberd$n finds it ($out)" grep '^info: result' <<<"$out" >/dev/null
        done
        wait $sending || true
        sed -n 's/^took //p' "$work/sent" | sort > "$work/taken"; grep '^not yet' "$work/sent" | sed 's/^/      /' || true
        check "all fifteen were taken in the end" [ "$(wc -l < "$work/taken")" = 15 ]
        check "each is in bob's mailbox once" wait_for 60 eval 'cmp -s "$work/taken" <(mail box mailhost "bob@$DOMAIN" secret-bob $mark)'
        shown() { sql "SELECT xml FROM archive WHERE username = 'bob' AND peer LIKE 'ann%email.$DOMAIN'" | grep -oE "$mark-[0-9]+\\." | tr -d . | sort > "$work/shown"; cmp -s "$work/taken" "$work/shown"; }
        wait_for 120 shown || true
        check "each came to his chat once, over the kill" cmp "$work/taken" "$work/shown"
        diff "$work/taken" "$work/shown" | sed 's/^/      /' || true
        start_node "$at"; wait_for 60 all_three || true
        out=$(x info ejabberd$at 5223 "bob@$DOMAIN" secret-bob "$dg" 2>&1 || true)
        check "ejabberd$at back: a user on it finds the gateway ($out)" grep '^info: result' <<<"$out" >/dev/null
    fi
fi

if wants loss && [ -n "${MUX_IMAGE:-}" ]; then
    echo "people write while MUX's node goes"
    people_start
    phase base; sleep "$each"
    at=$(part_on "$mux"); at=${at:-1}
    echo "      MUX is on ejabberd$at"
    phase muxstop; stop_node "$at"; sleep "$each"
    echo "      MUX is on ejabberd$(part_on "$mux" $((at % 3 + 1)))"
    phase back; pushlog "apushd$at"; start_node "$at"; wait_for 60 all_three || true; everybody_home; sleep "$each"
    at=$(part_on "$mux"); at=${at:-1}
    echo "      MUX is on ejabberd$at"
    phase muxkill; kill_node "$at"; sleep "$each"
    echo "      MUX is on ejabberd$(part_on "$mux" $((at % 3 + 1)))"
    phase again; pushlog "apushd$at"; start_node "$at"; wait_for 60 all_three || true; everybody_home; sleep "$each"
    people_end
    compose logs --no-log-prefix mux 2>&1 | grep -i 'connect\|error\|warn' | tail -20 | cut -c1-200 | sed 's/^/      /' || true
fi

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
