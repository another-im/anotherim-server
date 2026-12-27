#!/bin/sh
# make show: what there is to choose, or with DOMAIN what the deployment in
# state/<domain>/ is (docs/settings.md). It reads the
# descriptions and compose.env; it writes and starts nothing.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
DOMAIN=${DOMAIN:-}
state=$here/state/$DOMAIN
. "$here/scripts/frame.sh"
list() { paste -sd, - | sed 's/,/, /g'; }
row() { printf '  %-15s %s\n' "$1" "$2"; }

if [ -z "$DOMAIN" ]; then
    echo "make env DOMAIN=<domain> IP=<address> and, as you choose (each kept from then on):"
    echo
    echo "fixed once the deployment has started: $(fixed_lines | cut -d' ' -f1 | list). Changing one of them would leave data behind; make env refuses it and names the procedure. Everything else stays free: $(get "$here/scripts/choices" free)."
    echo
    echo "SERVER      the deployment's server (default ejabberd)"
    for s in $(servers); do
        f=$here/$s/server
        row "$s" "$(get "$f" title), speaks $(get "$f" protocol); federation: $(get "$f" federation | sed 's/ /, /g; s/list/a list of domains/')$(n=$(get "$f" note) && echo "; $n")"
    done
    awk '!/^#/ && NF == 2 && $2 != "here" { print $1, $2 }' "$here/scripts/offered" | while read -r s r; do ! comes_with "$s" >/dev/null || row "$s" "comes with $r"; done
    echo
    echo "SERVER_MODE  what the one main server speaks: xmpp (default); matrix and mail are not there yet"
    echo
    echo "the parts   each off until its switch is yes (no turns it off again); a new deployment has the web client"
    for c in $(components); do
        f=$here/components/$c/component
        ! get "$f" said >/dev/null || continue
        if r=$(get "$f" planned); then row "$(get "$f" switch)" "$(get "$f" title): not available yet"; continue; fi
        if r=$(withdrawn "$c"); then row "$(get "$f" switch)" "$r"; continue; fi
        ! r=$(get "$f" awaits) || { row "$(get "$f" switch)" "$(get "$f" title): not available yet: $r"; continue; }
        row "$(get "$f" switch)" "$(get "$f" title)$(b=$(get "$f" between) && echo ", between $(echo $b | sed 's/ / and /')")$(v=$(get "$f" values) && echo ", not 1 but a word: $(echo $v | sed 's/ /, /g')"); with $(fits "$c")$(
            n=$(get "$f" needs) && echo "; needs of the server: $(for w in $n; do need_words $w; done | list)")"
    done
    echo
    echo "UPLOAD_STORE  where the files people send lie: local, the server's disk (default), or s3, a store; one way (docs/uploads.md)"
    echo
    echo "PUSH_SERVICE  the push service, push.<domain>, one of these; PUSH_ENABLED=no: none here, and a client's own elsewhere still works"
    row apushd "ours (default)"
    row fpush "Monal's, for an app of your own"
    echo
    echo "DOMAINS     a,b,c in place of DOMAIN: several domains on one server, the first is the main one; with $(for s in $(servers); do [ "$(get "$here/$s/server" domains || echo one)" != many ] || echo "$s"; done | paste -sd, - | sed 's/,/, /g')"
    echo "ROOMS       muc (default): the server's own rooms as conference.<domain>; or the part that is the rooms instead:"
    for c in $(components); do
        cget "$c" rooms_as >/dev/null || continue
        row "$c" "$(cget "$c" title) as conference.<domain>; with $(for s in $(servers); do ! has_word "$c" $(get "$here/$s/server" rooms || :) || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'). $(cget "$c" rooms_note || :)"
    done
    echo "FEDERATION  yes (default), no, or the domains it is with; what a server can do of it is above"
    echo "TLS_CERTS   files (default: your certificate in state/<domain>/certs) or acme (Let's Encrypt)"
    echo "CLUSTER_ENABLED  yes: one of several servers that are one (default no)"
    echo "SQL_HOST    your PostgreSQL; not given: the bundled one"
    echo
    echo "make show DOMAIN=<domain>: what a deployment is. Every setting: docs/settings.md and scripts/env.sh."
    exit 0
fi

[ -f "$state/compose.env" ] || die "no $state/compose.env: make env DOMAIN=$DOMAIN IP=... first"
no=$(not_offered); [ -z "$no" ] || die "$no"
SERVER=$(saved compose.env SERVER || echo ejabberd)
[ -f "$here/$SERVER/server" ] || die "$state is a deployment with SERVER=$SERVER, which this tree does not have"
for c in $(components); do
    if was_on "$c"; then _x=$(way_kept "$c"); eval "$(cget "$c" switch)=\$_x"; else eval "$(cget "$c" switch)="; fi
done
unset PUSH_ENABLED PUSH_SERVICE APUSHD FPUSH; push_setting
unset UPLOAD_STORE S3UPLOADS; uploads_setting
rooms=$(saved compose.env ROOMS || echo muc)
more=$(others)
rooms_domains=$(saved compose.env ROOMS_DOMAINS || :)
fed=$(saved compose.env FEDERATION || echo on)
echo "$DOMAIN (state/$DOMAIN)"
# what is fixed and what is free (the file `choices`, and the descriptions' fixed= lines)
fixed_server=$SERVER
if started; then
    row fixed "since the first start: $(fixed_lines | while read -r n f h d rest; do
        [ "$f" != - ] && v=$(fixed_was "$n" "$f" "$d") && [ -n "$v" ] || { [ "$n" != DOMAIN ] || echo "DOMAIN=$DOMAIN"; continue; }
        echo "$n=$v"; done | list)"
    row "" "changing one of them would leave data behind: make env refuses it and names the procedure (CONVERTED=yes once the data is moved)"
    row free "$(get "$here/scripts/choices" free)"
else
    row fixed "nothing: not started yet: every choice may still be changed. From the first make up on: $(fixed_lines | cut -d' ' -f1 | list)"
fi
[ -z "$more" ] || row domains "$DOMAIN, and beside it $(echo $more | sed 's/ /, /g'): accounts and rooms of each; uploads, push and the parts are $DOMAIN's"
row SERVER "$SERVER ($(sget title)$(n=$(sget note) && echo "; $n"))"
row protocols "$(protocols)"
for c in $(components); do
    is_on "$c" && p=$(cget "$c" serves) || continue
    row "" "$p is $(cget "$c" serves_note || cget "$c" title)"
done
case $fed in
    on) row FEDERATION "yes: with every XMPP server$(saved compose.env FEDERATION >/dev/null || echo " (the default; nothing else was chosen)")" ;;
    off) row FEDERATION "no: with no other XMPP server" ;;
    *) row FEDERATION "with $(echo $fed | sed 's/ /, /g') alone: both ways, their subdomains too, and this deployment's own names" ;;
esac
for c in $(components); do
    is_on "$c" && cget "$c" federation >/dev/null || continue
    row "" "$(cget "$c" title): with $(cget "$c" peers)"
done
if reg=$(saved settings.env REGISTRATION); then
    case $reg in
        closed) row REGISTRATION "closed: $(by=$(accounts_by is_on); [ -n "$by" ] && echo "people get their accounts at $(accounts_page "$by")" || echo "the administrator makes the accounts")" ;;
        open) row REGISTRATION "open: everybody, without a proof and without a limit" ;;
        *) row REGISTRATION "restricted, by $(saved settings.env REGISTRATION_VIA)$(l=$(saved settings.env REGISTRATION_LAN) && echo " ($l)")" ;;
    esac
fi
case $(saved settings.env CAPTCHA_ENABLED || echo 1) in
    0) row CAPTCHA_ENABLED "no: nobody is asked, in a room neither" ;;
    image) row CAPTCHA_ENABLED "image: the text of a picture, for registrations by captcha and rooms that ask" ;;
    *) row CAPTCHA_ENABLED "pow: a proof of work (CAPTCHA_DIFFICULTY=$(saved settings.env CAPTCHA_DIFFICULTY || echo 6)), for registrations by captcha and rooms that ask" ;;
esac
# (no line: 202612.2's own, until the next make env)
size() { case $1 in unlimited) echo unlimited ;; *) awk -v b="$1" 'BEGIN { split("K M G T", u); n = 0; while (b >= 1024 && b % 1024 == 0 && n < 4) { b /= 1024; n++ } print b (n ? u[n] : "") }' ;; esac; }
row QUOTA_FILES "$(size "$(saved settings.env UPLOAD_QUOTA || echo 1073741824)") an account; QUOTA_MESSAGES: $(size "$(saved settings.env MESSAGE_QUOTA || echo 134217728)")"
if [ "$rooms" = muc ]; then row ROOMS "muc: the server's own rooms, $(rooms_main "$DOMAIN")"
else row ROOMS "$rooms: $(cget "$rooms" title) as $(rooms_main "$DOMAIN"); the server's own rooms are not loaded"
    for d in $more; do
        if has_rooms "$d"; then row "" "and one of its own as $(rooms_main "$d")"; else row "" "$d has no rooms of its own"; fi
    done
fi
for d in $DOMAIN $more; do a=$(echo $(rooms_further "$d")); [ -z "$a" ] || row "" "$a too, for the rooms that are there; new ones are made at $(rooms_main "$d")"; done
[ "$rooms" = muc ] || case $(saved settings.env GUESTS_ENABLED || echo 1) in
    1) row "" "people without an account may enter the rooms that let them (GUESTS_ENABLED=yes)" ;;
    *) row "" "no guests: nobody enters without an account (GUESTS_ENABLED=no)" ;;
esac
on= off=
for c in $(components); do
    cget "$c" planned >/dev/null && continue
    ! withdrawn "$c" >/dev/null || is_on "$c" || continue
    ! cget "$c" said >/dev/null && ! cget "$c" values >/dev/null || continue
    if is_on "$c"; then on="$on $(said "$c")"; else off="$off $(cget "$c" switch)"; fi
done
row parts "${on:- none on}${off:+; off:$off}"
for c in $(components); do
    is_on "$c" || continue
    cget "$c" said >/dev/null || cget "$c" values >/dev/null || row "" "$(cget "$c" switch): $(cget "$c" title)"
    # its settings worth a look (show=NAME WHAT, from compose.env)
    getall "$here/components/$c/component" show | while read -r n what; do
        v=$(saved compose.env "$n") || v=0
        row "" "  $n=$(in_words "$n" "$v") ($what)"
    done
    # what the part itself has to say (docs/components.md, <name>_show)
    if grep -q "^${c}_show()" "$here/components/$c/env.sh" 2>/dev/null; then . "$here/components/$c/env.sh"; row "" "$("${c}_show")"; fi
done
row UPLOAD_STORE "$(is_on s3uploads && echo "s3: new files go to the bucket $(saved s3/upload.env S3_BUCKET) at $(saved s3/upload.env S3_ENDPOINT); make uploads-status says what is where" || echo "local: on the server's disk")"
# (a part that is on in more than one way is a choice of its own)
for c in $(components); do
    _x=$(cget "$c" values) || continue
    if is_on "$c"; then _x=$(said "$c"); row "$(cget "$c" switch)" "${_x#*=}: $(cget "$c" title)"; else row "$(cget "$c" switch)" "${_x%% *}: without $(cget "$c" title)"; fi
done
if [ "$push" = none ]; then row PUSH_ENABLED "no: $(push_words)"; else row PUSH_SERVICE "$push: push.$DOMAIN is $(push_words)"; fi
if [ -f "$state/postgres.env" ]; then row database "the bundled PostgreSQL"
else row database "your PostgreSQL at $(saved settings.env SQL_HOST || echo '?')"; fi
row TLS_CERTS "$(saved compose.env TLS_CERTS || echo files)"
mode=$(saved compose.env CLUSTER_ENABLED || echo 0)
row CLUSTER_ENABLED "$(in_words CLUSTER_ENABLED "$mode")$([ "$mode" != 1 ] || echo ": node $(saved compose.env CLUSTER_NODE)$(s=$(saved compose.env CLUSTER_SEED) && [ -n "$s" ] && echo ", joins $s")$([ "$(saved compose.env CLUSTER_PARTS)" = 0 ] && echo "; MUX and the gateways run on another host (CLUSTER_PARTS=no)" || echo "; MUX and the gateways, those that are on, run here")")"
row names "$(cert_names) (the certificate's)"
row files "$(saved compose.env COMPOSE_FILE | sed 's/:/ /g')"
row images "$(sed -n 's/^[A-Z_]*IMAGE=//p' "$state/compose.env" | paste -sd' ' -) (make update fetches them anew)"
# apushd's and the parts' images the same way
n=$(image_note APUSHD_IMAGE "${APUSHD_IMAGE_DEFAULT:-}"); [ -z "$n" ] || row "" "apushd: $n"
for c in $(components); do
    is_on "$c" && img=$(cget "$c" image) || continue
    n=$(image_note "$img" "$(part_image "$c" || :)"); [ -z "$n" ] || row "" "$(cget "$c" title): $n"
    for img in $(more_images "$c"); do
        n=$(image_note "$img" "$(more_image_default "$c" "$img")"); [ -z "$n" ] || row "" "$(cget "$c" title): $n"
    done
done
# a tree of another release than the deployment runs: said, with the way to it
runs=$(saved compose.env IMAGE || :)
[ -z "${IMAGE_DEFAULT:-}" ] || [ -z "$runs" ] || [ "$runs" = "$IMAGE_DEFAULT" ] ||
    row "" "this tree is $IMAGE_DEFAULT, the deployment runs $runs: make env DOMAIN=$DOMAIN IP=... IMAGE=$IMAGE_DEFAULT and make up DOMAIN=$DOMAIN update it"
old=$(before_202612); [ -z "$old" ] || row "" "$old"
both=$(both_rooms); [ -z "$both" ] || row "" "$(both_words "$both")"
