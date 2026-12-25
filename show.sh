#!/bin/sh
# make show: what there is to choose, or with DOMAIN what the deployment in
# state/<domain>/ is (docs/settings.md). It reads the
# descriptions and compose.env; it writes and starts nothing.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
DOMAIN=${DOMAIN:-}
state=$here/state/$DOMAIN
. "$here/frame.sh"
list() { paste -sd, - | sed 's/,/, /g'; }
row() { printf '  %-12s %s\n' "$1" "$2"; }

if [ -z "$DOMAIN" ]; then
    echo "make env DOMAIN=<domain> IP=<address> and, as you choose (each kept from then on):"
    echo
    echo "fixed once the deployment has started: $(fixed_lines | cut -d' ' -f1 | list). Changing one of them would leave data behind; make env refuses it and names the procedure. Everything else stays free: $(get "$here/choices" free)."
    echo
    echo "SERVER      the deployment's server (default ejabberd)"
    for s in $(servers); do
        f=$here/$s/server
        row "$s" "$(get "$f" title), speaks $(get "$f" protocol); federation: $(get "$f" federation | sed 's/ /, /g; s/list/a list of domains/')$(n=$(get "$f" note) && echo "; $n")"
    done
    echo
    echo "PROTOCOLS   the protocols it speaks (default: the server's own); each word turns on the part that serves it"
    for c in $(components); do
        p=$(cget "$c" serves) || continue
        if r=$(cget "$c" planned); then row "$p" "$(cget "$c" switch)=1, $(cget "$c" title): not available yet"
        elif r=$(withdrawn "$c"); then row "$p" "$(cget "$c" switch)=1: $r"
        elif r=$(cget "$c" awaits); then row "$p" "$(cget "$c" switch)=1: $(cget "$c" serves_note || cget "$c" title); not available yet: $r"
        else row "$p" "$(cget "$c" switch)=1: $(cget "$c" serves_note || cget "$c" title)"; fi
    done
    echo
    echo "the parts   each off until its switch is 1 (0 turns it off again)"
    for c in $(components); do
        f=$here/components/$c/component
        ! get "$f" said >/dev/null || continue
        if r=$(get "$f" planned); then row "$(get "$f" switch)" "$(get "$f" title): not available yet"; continue; fi
        if r=$(withdrawn "$c"); then row "$(get "$f" switch)" "$r"; continue; fi
        ! r=$(get "$f" awaits) || { row "$(get "$f" switch)" "$(get "$f" title): not available yet: $r"; continue; }
        row "$(get "$f" switch)" "$(get "$f" title)$(b=$(get "$f" between) && echo ", between $(echo $b | sed 's/ / and /')"); with $(fits "$c")$(
            n=$(get "$f" needs) && echo "; needs of the server: $(for w in $n; do need_words $w; done | list)")"
    done
    echo
    echo "PUSH_SERVICE  the push service, push.<domain>: one or none"
    row apushd "ours (default)"
    row "" "apushd-public: open to the accounts of other servers too"
    row "(empty)" "none here; a client's own service elsewhere still works"
    echo
    echo "MORE_DOMAINS  more domains beside DOMAIN on one server: with $(for s in $(servers); do [ "$(get "$here/$s/server" domains || echo one)" != many ] || echo "$s"; done | paste -sd, - | sed 's/,/, /g')"
    echo "ROOMS       muc (default): the server's own rooms as conference.<domain>; or the part that is the rooms instead:"
    for c in $(components); do
        cget "$c" rooms_as >/dev/null || continue
        row "$c" "$(cget "$c" title) as conference.<domain>; with $(for s in $(servers); do ! has_word "$c" $(get "$here/$s/server" rooms || :) || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'). $(cget "$c" rooms_note || :)"
    done
    echo "FEDERATION  on (default), off, or the domains it is with; what a server can do of it is above"
    echo "CERTS       files (default: your certificate in state/<domain>/certs) or acme (Let's Encrypt)"
    echo "MODE        single (default) or cluster"
    echo "SQL_HOST    your PostgreSQL; not given: the bundled one"
    echo
    echo "make show DOMAIN=<domain>: what a deployment is. Every setting: docs/settings.md and env.sh."
    exit 0
fi

[ -f "$state/compose.env" ] || die "no $state/compose.env: make env DOMAIN=$DOMAIN IP=... first"
SERVER=$(saved compose.env SERVER || echo ejabberd)
[ -f "$here/$SERVER/server" ] || die "$state is a deployment with SERVER=$SERVER, which this tree does not have"
for c in $(components); do
    if was_on "$c"; then eval "$(cget "$c" switch)=1"; else eval "$(cget "$c" switch)="; fi
done
unset PUSH_SERVICE PUBLIC_PUSH APUSHD; push_setting
rooms=$(saved compose.env ROOMS || echo muc)
more=$(saved compose.env MORE_DOMAINS || :)
rooms_domains=$(saved compose.env ROOMS_DOMAINS || :)
fed=$(saved compose.env FEDERATION || echo on)
echo "$DOMAIN (state/$DOMAIN)"
# what is fixed and what is free (the file `choices`, and the descriptions' fixed= lines)
fixed_server=$SERVER
if started; then
    row fixed "since the first start: $(fixed_lines | while read -r n f h d rest; do
        [ "$f" != - ] && v=$(fixed_was "$n" "$f" "$d") && [ -n "$v" ] || { [ "$n" != DOMAIN ] || echo "DOMAIN=$DOMAIN"; continue; }
        echo "$n=$v"; done | list)"
    row "" "changing one of them would leave data behind: make env refuses it and names the procedure (CONVERTED=1 once the data is moved)"
    row free "$(get "$here/choices" free)"
else
    row fixed "nothing: not started yet: every choice may still be changed. From the first make up on: $(fixed_lines | cut -d' ' -f1 | list)"
fi
[ -z "$more" ] || row domains "$DOMAIN, and beside it $(echo $more | sed 's/ /, /g'): accounts and rooms of each; uploads, push and the parts are $DOMAIN's"
row SERVER "$SERVER ($(sget title)$(n=$(sget note) && echo "; $n"))"
row PROTOCOLS "$(protocols)"
for c in $(components); do
    is_on "$c" && p=$(cget "$c" serves) || continue
    row "" "$p is $(cget "$c" serves_note || cget "$c" title)"
done
case $fed in
    on) row FEDERATION "on: with every XMPP server$(saved compose.env FEDERATION >/dev/null || echo " (the default; nothing else was chosen)")" ;;
    off) row FEDERATION "off: with no other XMPP server" ;;
    *) row FEDERATION "with $(echo $fed | sed 's/ /, /g') alone: both ways, their subdomains too, and this deployment's own names" ;;
esac
for c in $(components); do
    is_on "$c" && cget "$c" federation >/dev/null || continue
    row "" "$(cget "$c" title): with $(cget "$c" peers)"
done
if [ "$rooms" = muc ]; then row ROOMS "muc: the server's own rooms, conference.$DOMAIN"
else row ROOMS "$rooms: $(cget "$rooms" title) as conference.$DOMAIN; the server's own rooms are not loaded"
    for d in $more; do
        if has_rooms "$d"; then row "" "and one of its own as conference.$d"; else row "" "$d has no rooms of its own"; fi
    done
fi
on= off=
for c in $(components); do
    cget "$c" planned >/dev/null && continue
    ! withdrawn "$c" >/dev/null || is_on "$c" || continue
    ! cget "$c" said >/dev/null || continue
    if is_on "$c"; then on="$on $(cget "$c" switch)=1"; else off="$off $(cget "$c" switch)"; fi
done
row parts "${on:- none on}${off:+; off:$off}"
for c in $(components); do ! is_on "$c" || cget "$c" said >/dev/null || row "" "$(cget "$c" switch): $(cget "$c" title)"; done
row PUSH_SERVICE "$push: $([ "$push" = none ] || echo "push.$DOMAIN is ")$(push_words)$([ "$public" = 1 ] && d=$(saved compose.env PUBLIC_PUSH_DENY) && [ -n "$d" ] && echo ", refusing $d")"
if [ -f "$state/postgres.env" ]; then row database "the bundled PostgreSQL"
else row database "your PostgreSQL at $(saved settings.env SQL_HOST || echo '?')"; fi
row CERTS "$(saved compose.env CERTS || echo files)"
mode=$(saved compose.env MODE || echo single)
row MODE "$mode$([ "$mode" != cluster ] || echo ": node $(saved compose.env NODE)$(s=$(saved compose.env SEED) && [ -n "$s" ] && echo ", joins $s")$([ "$(saved compose.env PARTS_HERE)" = 0 ] && echo "; MUX and the gateways run on another host (PARTS_HERE=0)" || echo "; MUX and the gateways, those that are on, run here")")"
row names "$(cert_names) (the certificate's)"
row files "$(saved compose.env COMPOSE_FILE | sed 's/:/ /g')"
row images "$(sed -n 's/^[A-Z_]*IMAGE=//p' "$state/compose.env" | paste -sd' ' -) (make update fetches them anew)"
# apushd's and the parts' images the same way
n=$(image_note APUSHD_IMAGE "${APUSHD_IMAGE_DEFAULT:-}"); [ -z "$n" ] || row "" "apushd: $n"
for c in $(components); do
    is_on "$c" && img=$(cget "$c" image) || continue
    n=$(image_note "$img" "$(part_image "$c" || :)"); [ -z "$n" ] || row "" "$(cget "$c" title): $n"
done
# a tree of another release than the deployment runs: said, with the way to it
runs=$(saved compose.env IMAGE || :)
[ -z "${IMAGE_DEFAULT:-}" ] || [ -z "$runs" ] || [ "$runs" = "$IMAGE_DEFAULT" ] ||
    row "" "this tree is $IMAGE_DEFAULT, the deployment runs $runs: make env DOMAIN=$DOMAIN IP=... IMAGE=$IMAGE_DEFAULT and make up DOMAIN=$DOMAIN update it"
# The 0.1 line (0.1.0, 0.1.1: accounts in mnesia) and the date-tagged line
# (PostgreSQL) are two: a deployment of the first stays on :0.1, and one
# of the second names no 0.x tag.
if grep -q '^EJABBERD_MACRO_AUTH_METHOD=.*mnesia' "$state/settings.env" 2>/dev/null; then
    row "" "this deployment is of the 0.1 line (its accounts are in mnesia). Its image is <name>:0.1, which that line's fixes move: make sure IMAGE= says :0.1 (:latest is that line's too for now, and may move in a later release). It goes on working on :0.1; moving it to the newer line is by hand (docs/move-from-0.1.md)"
elif sed -n 's/^IMAGE=//p' "$state/compose.env" | grep -q ':0\.[0-9]'; then
    row "" "IMAGE names a tag of the 0.1 line, which does not start on this deployment's settings (PostgreSQL): make env ... IMAGE=<the same name>:<a release's date tag>, then make up"
fi
