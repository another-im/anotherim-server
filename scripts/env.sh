#!/bin/sh
# make env: everything a deployment is, in state/<domain>/ (docs/settings.md). This is the frame: it reads the choices, checks them
# together before anything is written, and writes what every deployment
# has. What a server or a part adds is its own: <server>/server and
# <server>/env.sh, components/<name>/component and components/<name>/env.sh
# (docs/components.md). The Makefile runs it with DOMAIN, IP, TLS_CERTS, the
# parts' switches, ENGINE, REGISTRY and the images; the other settings come
# from the environment (make passes those given on its command line).
#
# A second run keeps the secrets and keys, and every setting not given is
# as the last run wrote it, else its default; given empty, it is empty
# (TLS_CERTS, the parts and the servers' own settings: not
# given), and PART=0 turns a part off.
#
# The choices (make show DOMAIN=... prints them as they are, make show what
# there is to choose):
#
#   SERVER_MODE  the protocol of the deployment's one main server: xmpp (the
#               default). matrix and mail are kept for later and refused.
#               SERVER says it too.
#   SERVER      a directory with a file `server`: ejabberd (the default),
#               prosody or openfire. Given once and kept in compose.env: a deployment
#               stays what it was made (a state/<domain>/ from before SERVER
#               is ejabberd's). What a server has none of is refused.
#               A state directory of a release before 202612.1 is refused.
#   the parts   a directory under components/, each with its switch:
#               WITH_TELEGRAM, WITH_MAIL, WITH_MATRIX (1 or 0). On when
#               compose.env's COMPOSE_FILE names its file. In a new
#               deployment WITH_WEB is yes unless it is given (new=1 in
#               the part's description), the others are no. A part the server
#               cannot carry is refused, with the servers that can.
#   DOMAINS     several domains on the one server, in place of DOMAIN: a,b,c
#               (commas or spaces), accounts and rooms on each. The first is
#               DOMAIN: the name of state/<domain>/, of the compose project
#               and of every component; uploads, push, the parts, the guests
#               and the administrator are the first domain's. It is the whole
#               list: one left out is taken out. Not given: as compose.env
#               has it. Where a server has one domain it is refused.
#   ROOMS_AT, ROOMS_ALSO  the rooms' addresses of an import (frame.sh, rooms_main)
#   WITH_MUX    1: the group rooms' component serves the rooms, conference.<domain>,
#               in place of the server's own (0, the default), never beside them (the
#               server's own are then not loaded; a deployment of 202612.1 that has both must choose:
#               frame.sh, both_rooms). With DOMAINS one MUX a domain, each
#               conference.<its domain> with a secret, a store and a
#               container of its own; ROOMS_DOMAINS names the domains that
#               have one (not given: all; the first always), and a domain
#               left out has no rooms' service. Voice and guests are the
#               first domain's MUX's alone. Kept in compose.env when 1. A change on a
#               deployment there is leaves its rooms behind and is refused
#               once it has started (the file `choices`: what is fixed then,
#               and CONVERTED=yes, the operator's word that the data was moved
#               or that they give the rooms up).
#               ENABLE_ROOMS_BY_JOIN (the part's own, components/mux/env.sh): 1
#               or 0, whether a client makes a room by entering an unused
#               address; 1 for a deployment made new, 0 where rooms were left behind.
#   ENABLE_FEDERATION  1 (the default) or 0; FEDERATION_DOMAINS, the domains federation is with
#               (spaces or commas; their subdomains too; the deployment's
#               own names always). XMPP's. Kept in compose.env when not on.
#               What a server cannot do of it is refused. A part that federates in its own protocol (the
#               Matrix gateway, with every homeserver) is refused beside
#               0 or a list unless ENABLE_MATRIX_FEDERATION=yes says it is meant.
#   REGISTRATION  who makes an account in an app: closed, restricted (the
#               default) or open (only with ENABLE_FEDERATION=no). With
#               restricted, REGISTRATION_VIA names the ways: invite (the
#               default of a deployment made new), captcha, lan;
#               REGISTRATION_LAN the networks of lan;
#               REGISTRATION_INTERVAL the seconds between two accounts of
#               one address (600). ENABLE_INVITES 1 or 0: whether every
#               account invites; ENABLE_CAPTCHA 1 or 0, CAPTCHA_TYPE pow, a proof
#               of work (CAPTCHA_DIFFICULTY, 6), or image, a picture of characters:
#               what registrations and rooms ask.
#               The same on every server, free to change, kept in
#               settings.env (docs/accounts.md). With one sign-on
#               (WITH_SSO, and SSO_PROVIDER keycloak or oidc) it is closed, and nobody invites (docs/sso.md)
#   ENABLE_GUESTS  1 or 0 (the default): people without an account in the
#               rooms, with WITH_MUX=yes; GUESTS_DIFFICULTY their proof of
#               work, auto (as CAPTCHA_DIFFICULTY), hex digits or 0 for
#               none (docs/guests.md)
#   TLS_CERTS   files (the default) or acme
#   ENABLE_CLUSTER  0 (the default) or 1 (docs/cluster.md), kept in compose.env. In a cluster: CLUSTER_NODE, this
#               host's private IPv4 address; CLUSTER_SEED, the first node's (empty
#               on the first node itself), which this one joins;
#               CLUSTER_PORT (4370), the distribution's one port, published
#               on CLUSTER_NODE alone; UPLOAD_DIR, the uploads' directory every node
#               mounts; ERLANG_COOKIE in secrets.env (made once: copy the
#               state directory to the other hosts). TLS_CERTS=acme is refused
#               there; SQL_HOST is needed but on the first node, whose
#               bundled PostgreSQL is then published on CLUSTER_NODE. ENABLE_CLUSTER_PARTS
#               1 or 0: whether the parts that run once (MUX, the gateways)
#               run on this host; every host has their settings and secrets.
#               Not given: 1 on the host without CLUSTER_SEED, 0 on the others; kept
#               for this CLUSTER_NODE alone, so a state directory copied to another
#               host does not take it along. CLUSTER_NODES, the private addresses
#               of all the nodes (this host's CLUSTER_NODE among them), is where
#               those parts connect, to one that runs; not given: those known
#               here, CLUSTER_NODE and CLUSTER_SEED among them. (NODES of make dns are the public addresses.)
#               ENABLE_CLUSTER_REUNITE (1): nodes that had lost each other join again
#               by themselves, the smaller side restarts; 0: they only say so.
#   the PostgreSQL   SQL_HOST given: the operator's, which make pg-schema
#               prepares; not given or `postgres`: the bundled one. SQL_PORT
#               5432, SQL_DATABASE and SQL_USER the server's name, SQL_POOL
#               10, ENABLE_SQL_TLS 0 or 1.
#   TLS_CA_BUNDLE  a file with the certificates of authorities of the operator's own, trusted
#               beside the public ones by the parts that ask others by TLS
#               (UPLOAD_STORE=s3, WITH_NEXTCLOUD, WITH_SSO). Copied to state/<domain>/tls-ca/ca.pem and
#               kept; TLS_CA_BUNDLE= (empty): the public ones alone again
#   PUSH_SERVICE  the push service of this server's accounts, push.<domain>:
#               apushd (the default) or fpush (Monal's, for an app of the
#               operator's own; PUSH_FPUSH_KEYS is the directory with its keys,
#               components/fpush/env.sh). WITH_PUSH=no: none here,
#               and the server's stock push for a service elsewhere.
#   UPLOAD_STORE  where the content of the files people send lies: local (the
#               default: the server's disk) or s3 (components/s3uploads/env.sh,
#               docs/uploads.md), and from s3 there is no way back.
#   ENV_VARS    "NAME=value ...": what the server's process reads and no
#               setting has, handed to its container; Openfire's HEAP
#               (512m) is one. A name of ours is refused. Kept in compose.env.
#
# The names of 202612.1 and .2 (MODE, CERTS, TACKYGRAM, ...) are understood until
# 2027.02, here and in a deployment's compose.env: the file old-names.
#
# What it writes:
#
#   settings.env     the server's settings (rewritten; <server>/env.sh)
#   postgres.env     0600, with the bundled PostgreSQL: its user, database
#                    and password (rewritten)
#   secrets.env      0600, the PostgreSQL's password (SQL_PASSWORD: given,
#                    else generated once), the STUN secret, each component
#                    listener's hosts map, every name with a secret of its
#                    own (secret= in a part's description), and what a part
#                    keeps there; each
#                    made once (added to an older file that lacks it)
#   compose.env      compose's variables: the project, its files, the
#                    images, the choices (rewritten)
#   apushd/          the push daemon's, each file 0640, its group 65534 as the
#                    containers see it (apushd runs as 65534:65534):
#     settings.json  rewritten: the component, one module per key there is
#     vapid.pem      Web Push, made once
#     apns.p8        iOS, copied from PUSH_APNS_KEY, or put there by hand; needs PUSH_APNS_KEY_ID,
#                    PUSH_APNS_TEAM_ID, PUSH_APNS_BUNDLE, kept in compose.env
#     fcm.json       FCM, copied from PUSH_FCM_KEY once checked, kept when not given
#   <part>/          what a part that is on keeps (components/<part>/env.sh)
set -eu
: "${DOMAIN:?}" "${IP:?}" "${ENGINE:?}" "${POSTGRES_IMAGE:?}"
here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/scripts/frame.sh"
# DOMAIN names the state directory and compose's project, IP goes into the
# server's settings: both as they must be, before anything is made of them
case $DOMAIN in *[!a-z0-9.-]*|.*|*.|*..*|-*) die "DOMAIN is a domain in small letters (letters, digits, dots and dashes), not '$DOMAIN'" ;; esac
is_ip "$IP" || die "IP is the server's public IPv4 address, not '$IP'"
state=$here/state/$DOMAIN
no=$(not_offered); [ -z "$no" ] || die "$no. Nothing was written"
look_old
old=$(before_202612); [ -z "$old" ] || die "$old. Nothing was written"
old_names
switches_given
! no=$(import_words) || die "$no"
# (setup.sh clears up before it comes here. What an import wrote belongs to the settings it was begun with)
# (one that had come to its end, and only its mark was left: the deployment has started, and what is fixed is fixed)
if [ -f "$state/importing" ] && [ -f "$state/imported" ]; then rm -f "$state/importing" "$state/unstarted"; fi
[ ! -f "$state/importing" ] || die "an import into $DOMAIN was broken off (compose's project $(head -n 1 "$state/importing")): the make setup command it was begun with, once more, clears it up first (docs/migrate.md). Nothing was written"
case ${IMPORT:-}${IMPORT_DRY_RUN:-} in ''|0) ;; *) die "IMPORT is for make setup alone: nothing is brought into a deployment that is there (docs/migrate.md). Nothing was written" ;; esac
[ -n "${DOMAINS:-}" ] || unset DOMAINS
domains=$(echo ${DOMAINS:-$DOMAIN} | tr ',' ' '); domains=$(echo $domains)      # as given, one space between names
[ "${domains%% *}" = "$DOMAIN" ] || die "DOMAIN=$DOMAIN is not the first of DOMAINS=$DOMAINS. The first is the main domain: DOMAIN is the same one, or is left out"
# a new deployment of a domain that one here has already: most likely the list in another order
[ -f "$state/compose.env" ] || for f in "$here"/state/*/compose.env; do
    [ -f "$f" ] || continue
    d=${f%/compose.env} d=${d##*/}
    ! has_word "$d" $domains || die "$d has a deployment of its own, state/$d. The main domain stands first: DOMAINS=$d,... Nothing was written"
    ! has_word "$DOMAIN" $(sed -n 's/^\(DOMAINS\|DOMAIN_MORE\|MORE_DOMAINS\)=//p' "$f" | tr ',' ' ') ||
        die "$DOMAIN is a domain of the deployment state/$d, whose main domain stands first: DOMAINS=$d,... Nothing was written"
done
# the server's image: as given, else as the deployment has it, else the
# Makefile's default (this tree's release tag): a deployment keeps the image
# it names until another is given
[ -n "${IMAGE:-}" ] || ! was_image=$(saved compose.env IMAGE) || [ -z "${IMAGE_DEFAULT:-}" ] || [ "$was_image" = "$IMAGE_DEFAULT" ] ||
    echo "make env: this tree is $IMAGE_DEFAULT, the deployment runs $was_image: make env DOMAIN=$DOMAIN IP=... IMAGE=$IMAGE_DEFAULT and make up DOMAIN=$DOMAIN update it" >&2
IMAGE=$(pick compose.env IMAGE "${IMAGE_DEFAULT:-}")
# apushd's the same way
[ -n "${APUSHD_IMAGE:-}" ] || ! n=$(image_note APUSHD_IMAGE "${APUSHD_IMAGE_DEFAULT:-}") || [ -z "$n" ] || echo "make env: apushd: $n" >&2
APUSHD_IMAGE=$(pick compose.env APUSHD_IMAGE "${APUSHD_IMAGE_DEFAULT:-}")
: "${APUSHD_IMAGE:?APUSHD_IMAGE=<apushd's image> is needed}"
: "${IMAGE:?IMAGE=<the server's image> is needed}"

# --- the server. SERVER_MODE is the protocol of the one main server, and
# SERVER which program it is; SERVER alone says both
case ${SERVER_MODE:-xmpp} in
    xmpp) ;;
    matrix|mail) die "SERVER_MODE=$SERVER_MODE is not there yet: the main server speaks XMPP (SERVER_MODE=xmpp, the default)" ;;
    *) die "SERVER_MODE is xmpp (matrix and mail are not there yet), not '$SERVER_MODE'" ;;
esac
was=$(saved compose.env SERVER || { [ ! -f "$state/compose.env" ] || echo ejabberd; })
SERVER=${SERVER:-${was:-ejabberd}}
! r=$(comes_with "$SERVER") || die "SERVER=$SERVER comes with $r. This release offers SERVER=$(servers | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'). Nothing was written"
has_word "$SERVER" $(servers) && [ -f "$here/$SERVER/server" ] ||
    die "SERVER is $(servers | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'), not '$SERVER'"
. "$here/$SERVER/env.sh"
for c in $(components); do [ ! -f "$here/components/$c/env.sh" ] || . "$here/components/$c/env.sh"; done
# the administrator's name, on a deployment make setup made (setup.sh gives it; kept): whoever has the name is the
# administrator. On Prosody it is a role in its database and stands nowhere here
admin_name=${SETUP_ADMIN:-$(saved settings.env ADMIN_NAME || :)}
fixed_server=${was:-$SERVER}     # whose description names the server's own fixed choices
fixed_check SERVER      # the first of what is fixed once started (below, with the rest): another server's checks would speak of other things

# --- TLS_CERTS and the parts: as given, else as before, else files and off;
# make passes them empty when not given, so 0 is how a part is turned off
TLS_CERTS=$(pick compose.env TLS_CERTS files)
case $TLS_CERTS in files|acme) ;; *) die "TLS_CERTS is files or acme" ;; esac
push_setting
new_parts
for c in $new_on; do echo "make env: a new deployment has $(cget "$c" title); $(cget "$c" switch)=no leaves it out" >&2; done
uploads_setting
given= given_off=   # the parts whose switch was given as 1, and as 0
for c in $(components); do
    eval "[ \"\${$(cget "$c" switch):-}\" != 1 ]" || given="$given $c"
    eval "[ \"\${$(cget "$c" switch):-}\" != 0 ]" || given_off="$given_off $c"
done
switches
gone_parts
# what says more of a part (only= in its description) is nothing without it
for c in $(components); do
    is_on "$c" || for n in $(cget "$c" only || :); do eval "[ -z \"\${$n:-}\" ]" || die "$n is for $(cget "$c" switch)=yes: $(cget "$c" title)"; done
done

# --- the rooms: the server's own (muc), or a part in their place (rooms_as=
# in its description), whose switch says which; one or the other, never both
both=$(both_rooms)
[ -z "$both" ] || has_word "$both" $given $given_off || die "$(both_words "$both"). Nothing was written"
rooms=muc
for c in $(components); do ! cget "$c" rooms_as >/dev/null || ! is_on "$c" || rooms=$c; done
[ -z "$both" ] || [ "$rooms" != muc ] || echo "make env: rooms: the server's own alone from the next make up on; $(cget "$both" title) stops, and its rooms with it. They stay in the volume $both" >&2
if [ "$rooms" != muc ]; then
    has_word "$rooms" $(sget rooms || :) || die "SERVER=$SERVER cannot have $(cget "$rooms" title) as its rooms: $(sget rooms_why || echo "it has its own alone").$(
        f=$(for s in $(servers); do ! has_word "$rooms" $(get "$here/$s/server" rooms || :) || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/')
        [ -z "$f" ] || echo " SERVER=$f can.")"
fi
# (the rooms that exist are where they were made: WITH_MUX is fixed once the
# deployment has started, by the file `choices`)

# --- the store of the parts that keep files (stores=): RustFS beside them, or S3_ENDPOINT (components/rustfs/env.sh)
hook store_setting

# --- DOMAINS: $more, the domains beside DOMAIN on the one server
if [ -n "${DOMAINS:-}" ]; then more=$(echo ${domains#"$DOMAIN"}); else more=$(others); fi
for d in $more; do
    case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*) die "DOMAINS: '$d' is not a domain" ;; esac
    [ "$(printf '%s\n' $DOMAIN $more | grep -cxF "$d")" = 1 ] || die "DOMAINS names $d twice"
done
if [ -n "$more" ]; then
    [ "$(sget domains || echo one)" = many ] || die "SERVER=$SERVER has one domain: $(sget domains_why || echo "more are not built for it").$(
        f=$(for s in $(servers); do [ "$(get "$here/$s/server" domains || echo one)" != many ] || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/')
        [ -z "$f" ] || echo " SERVER=$f can have more.")"
fi
# ROOMS_DOMAINS: with a part as the rooms and more domains, the domains that
# have rooms: one instance of the part each, conference.<each>. Not given:
# all of them. The first domain always has; one left out has no rooms'
# service at all.
rooms_domains=
if [ "$rooms" != muc ] && [ -n "$more" ]; then
    rooms_domains=$(keep compose.env ROOMS_DOMAINS '' | tr ',' ' ')
    rooms_domains=$(echo $rooms_domains)
    for d in $rooms_domains; do
        has_word "$d" "$DOMAIN" $more || die "ROOMS_DOMAINS: $d is not a domain of this deployment ($DOMAIN $more)"
    done
    [ -z "$rooms_domains" ] || has_word "$DOMAIN" $rooms_domains ||
        die "ROOMS_DOMAINS leaves out $DOMAIN: the first domain always has rooms (its $(cget "$rooms" title) carries the voice and the guests)"
    cget "$rooms" rooms_many >/dev/null ||
        die "$(cget "$rooms" switch)=yes with several DOMAINS: $(cget "$rooms" title) is one service, conference.$DOMAIN, and the other domains would have no rooms. $(cget "$rooms" switch)=no, or one domain"
elif [ -n "${ROOMS_DOMAINS:-}" ]; then
    die "ROOMS_DOMAINS is for WITH_MUX=yes with several DOMAINS: which of the domains have rooms"
fi

# ROOMS_AT, ROOMS_ALSO: the rooms' addresses, where they are not conference.<domain> alone (frame.sh, rooms_main):
# an import's, whose rooms keep the addresses they had (docs/migrate.md)
rooms_at=$(rooms_words $(keep compose.env ROOMS_AT '' | tr ',' ' ')) || exit 1
rooms_also=$(rooms_words $(keep compose.env ROOMS_ALSO '' | tr ',' ' ')) || exit 1
if [ -n "$rooms_at$rooms_also" ]; then
    [ "$(sget rooms_named || echo no)" = yes ] || die "SERVER=$SERVER has its rooms at conference.<domain> alone: ROOMS_AT and ROOMS_ALSO are for an import, which is into ejabberd"
    [ "$rooms" = muc ] || cget "$rooms" rooms_named >/dev/null || die "$(cget "$rooms" title) is conference.<domain> alone yet: no ROOMS_AT and no ROOMS_ALSO with $(cget "$rooms" switch)=yes"
    a=$(for w in $rooms_at; do echo "${w#*=}"; done | sort | uniq -d | head -n 1)
    [ -z "$a" ] || die "ROOMS_AT names two addresses for $a: one is the main one, the others go into ROOMS_ALSO"
    a=$(for d in $DOMAIN $more; do rooms_main "$d"; rooms_further "$d"; done | sort | uniq -d | head -n 1)
    [ -z "$a" ] || die "the rooms' address $a is given twice (ROOMS_AT, ROOMS_ALSO)"
fi
# (what is compared with the choice there is: `fixed`)
[ -z "${ROOMS_AT+x}" ] || ROOMS_AT=$rooms_at
[ -z "${ROOMS_ALSO+x}" ] || ROOMS_ALSO=$rooms_also

# --- each part that is on: does it go with this server, is its image named
for c in $(components); do
    is_on "$c" || continue
    sw=$(said "$c")
    u=$(unfit "$c")
    if [ -n "$u" ]; then
        if cget "$c" planned >/dev/null; then die "$sw is $u"; fi
        case $u in "not available yet:"*) die "$sw is $u. With an image of your own: $(cget "$c" image)=..." ;; esac
        f=$(fits "$c")
        die "SERVER=$SERVER has no $sw: $u (docs/servers.md).${f:+ SERVER=$f does.}"
    fi
    if img=$(cget "$c" image); then
        hook "${c}_image"
        # the image: IMAGE_NAME as given, else the deployment's own, else
        # REGISTRY's (image_default=). A part whose
        # image is not released yet (awaits=) has no default: it is taken
        # with an image given, or as the deployment has it, and else refused.
        # (a deployment that keeps another image than this tree would take is told: the newer one may be a security release)
        eval "[ -n \"\${$img:-}\" ]" || ! n=$(image_note "$img" "$(part_image "$c" || :)") || [ -z "$n" ] || echo "make env: $(cget "$c" title): $n" >&2
        eval "[ -n \"\${$img:-}\" ]" || ! v=$(saved compose.env "$img") || eval "$img=\$v"
        eval "[ -n \"\${$img:-}\" ]" || ! w=$(cget "$c" awaits) ||
            die "$sw is not available yet: $w. With an image of your own: $img=..."
        eval "[ -n \"\${$img:-}\" ]" || {
            # (as the rooms' service another default, where its description has one)
            d=$(part_image "$c") || die "$sw needs its image: $img="
            eval "$img=\$d"
        }
    fi
done
# two parts on one port: compose would refuse to start, or worse
for proto in udp tcp; do
    taken $proto | sort -n | {
        hi=-1 prev=
        while read -r r what; do
            [ "${r%-*}" -gt "$hi" ] || die "port ${r%-*}/$proto is asked for twice: by $prev and by $what"
            hi=${r#*-} prev=$what
        done
    }
done
${SERVER}_check

# --- federation: with everybody, with FEDERATION_DOMAINS alone, or with nobody. Domains named turn it on; those of a
# deployment stay in compose.env while it is off
fed_domains=$(echo $(keep compose.env FEDERATION_DOMAINS '' | tr ',' ' '))      # one space between names
for d in $fed_domains; do
    case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*|on|off|yes|no) die "FEDERATION_DOMAINS is domains, and '$d' is none. ENABLE_FEDERATION is yes or no" ;; esac
done
fed_given=$(echo ${FEDERATION_DOMAINS:-} | tr -d ', ')
if [ -n "${ENABLE_FEDERATION:-}" ]; then fed_on=$ENABLE_FEDERATION
elif [ -n "$fed_given" ]; then fed_on=1
else fed_on=$(saved compose.env ENABLE_FEDERATION || echo 1); fi
case $fed_on in
    0) [ -z "$fed_given" ] || die "ENABLE_FEDERATION=no is with nobody, and FEDERATION_DOMAINS=\"$FEDERATION_DOMAINS\" names whom it is with: one or the other"
        federation=off kind=off ;;
    1) federation=${fed_domains:-on} kind=$([ -n "$fed_domains" ] && echo list || echo on) ;;
    *) die "ENABLE_FEDERATION is yes or no, not '$fed_on'" ;;
esac
fed_words=$([ $kind = list ] && echo "FEDERATION_DOMAINS=\"$federation\"" || echo "ENABLE_FEDERATION=no")
can=$(sget federation || echo on)
has_word $kind $can || die "SERVER=$SERVER cannot $([ $kind = off ] && echo "turn federation off" || echo "limit federation to a list of domains"); it has $(
    case $can in on) echo "yes alone" ;; "on off") echo "yes and no" ;; *) echo "$can" ;; esac).$(
    f=$(for s in $(servers); do ! has_word $kind $(get "$here/$s/server" federation || echo on) || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/')
    [ -z "$f" ] || echo " SERVER=$f can.")"
# a part that federates by itself, in its own protocol
matrix_federation=
for c in $(components); do
    is_on "$c" && cget "$c" federation >/dev/null || continue
    v=ENABLE_$(cget "$c" serves | tr a-z A-Z)_FEDERATION
    mf=$(pick compose.env "$v" 0)
    [ $kind = on ] || [ "$mf" = 1 ] ||
        die "$fed_words and $(cget "$c" title): it would still federate with $(cget "$c" peers). $(cget "$c" switch)=no turns it off; $v=yes says that is meant"
    [ "$mf" != 1 ] || matrix_federation="$matrix_federation $v=1"
done

# --- push (WITH_PUSH and PUSH_SERVICE, frame.sh's push_setting), the uploads' port
is_on apushd || getall "$here/$SERVER/server" knows | grep -q '^APUSHD ' ||
    die "$([ $push = none ] && echo WITH_PUSH=no || echo "PUSH_SERVICE=$push") does not go with SERVER=$SERVER yet: its push module cannot be turned off without losing registrations"
# the upload listener's port on the host's loopback, for the TLS proxy
# that is https://upload.<domain>/ (compose/ejabberd.yaml)
upload_port=$(keep compose.env UPLOAD_PORT 5445)
case $upload_port in ''|0*|*[!0-9]*) die "UPLOAD_PORT is a port, not '$upload_port'" ;; esac
[ "$upload_port" -le 65535 ] || die "UPLOAD_PORT is a port, not '$upload_port'"
if [ -n "${PUSH_FCM_KEY:-}" ]; then
    [ -f "$PUSH_FCM_KEY" ] && [ -r "$PUSH_FCM_KEY" ] || die "PUSH_FCM_KEY=$PUSH_FCM_KEY: no such readable file"
    for want in '"type"[[:space:]]*:[[:space:]]*"service_account"' '"project_id"[[:space:]]*:' \
                '"client_email"[[:space:]]*:' '"private_key"[[:space:]]*:[[:space:]]*"-----BEGIN'; do
        grep -q "$want" "$PUSH_FCM_KEY" || die "PUSH_FCM_KEY=$PUSH_FCM_KEY is not a Firebase service account's key" \
            "(a JSON file with \"type\": \"service_account\", project_id, client_email and private_key)"
    done
fi
if [ -n "${PUSH_APNS_KEY:-}" ]; then
    grep -q -e '-----BEGIN PRIVATE KEY-----' "$PUSH_APNS_KEY" 2>/dev/null || die "PUSH_APNS_KEY=$PUSH_APNS_KEY is no readable file with Apple's key (AuthKey_....p8)"
fi
# kept once given (202612.2 asked for them each time, and has them in apushd's settings alone; until 2027.02)
apns_was() { sed -n "s/.*\"anotherimIOSprod\".*\"$1\": \"\([^\"]*\)\".*/\1/p" "$state/apushd/settings.json" 2>/dev/null; }
apns_id=$(pick compose.env PUSH_APNS_KEY_ID "$(apns_was keyId)") apns_team=$(pick compose.env PUSH_APNS_TEAM_ID "$(apns_was teamId)")
apns_bundle=$(pick compose.env PUSH_APNS_BUNDLE "$(apns_was topic)")
if is_on apushd && { [ -f "$state/apushd/apns.p8" ] || [ -n "${PUSH_APNS_KEY:-}" ]; }; then
    [ -n "$apns_id" ] && [ -n "$apns_team" ] && [ -n "$apns_bundle" ] ||
        die "iOS push: with Apple's key go PUSH_APNS_KEY_ID, PUSH_APNS_TEAM_ID and PUSH_APNS_BUNDLE (the app's bundle id)"
fi
# --- the parts' own settings
# quota_bytes NAME VALUE LEAST: the size in bytes, or `unlimited`
quota_bytes() {
    [ "$2" != unlimited ] || { echo unlimited; return; }
    echo "$2" | grep -qxE '0|[1-9][0-9]{0,15}|[1-9][0-9]{0,5}[KMGT]' || die "$1 is a size such as 500M or 5G, or unlimited, not '$2'"
    case $2 in *K) b=$((${2%K} << 10)) ;; *M) b=$((${2%M} << 20)) ;; *G) b=$((${2%G} << 30)) ;; *T) b=$((${2%T} << 40)) ;; *) b=$2 ;; esac
    [ "$b" -ge "$3" ] || die "$1 is 1M or more, not '$2': the oldest messages past it are deleted"
    echo "$b"
}
for c in $(components); do
    if is_on "$c"; then hook "${c}_check"
    else hook "${c}_off"; fi      # may refuse that
done
# --- the images a part needs beside its own (image_more=NAME DEFAULT
# [SWITCH]: with SWITCH, when that setting of the part's is 1): as given,
# else the deployment's, else REGISTRY's
for c in $(components); do
    is_on "$c" || continue
    for img in $(more_images "$c"); do
        d=$(more_image_default "$c" "$img")
        eval "[ -n \"\${$img:-}\" ]" || ! n=$(image_note "$img" "$d") || [ -z "$n" ] || echo "make env: $(cget "$c" title): $n" >&2
        eval "[ -n \"\${$img:-}\" ]" || ! v=$(saved compose.env "$img") || eval "$img=\$v"
        eval "[ -n \"\${$img:-}\" ]" || [ -n "$d" ] || die "$(cget "$c" switch)=yes needs its image: $img="
        eval "$img=\${$img:-\$d}"
    done
done

# --- the PostgreSQL: SQL_HOST given, the operator's; not given (as before)
# or `postgres`, the bundled one, the compose service of that name
sql_host=$(pick settings.env SQL_HOST postgres)
sql_port=$(pick settings.env SQL_PORT 5432)
sql_db=$(pick settings.env SQL_DATABASE $SERVER)
sql_user=$(pick settings.env SQL_USER $SERVER)
sql_pool=$(pick settings.env SQL_POOL 10)
sql_ssl=$(keep compose.env ENABLE_SQL_TLS 0)
case $sql_host in *[!A-Za-z0-9.:_-]*|'') die "SQL_HOST is a host name or address, not '$sql_host'" ;; esac
case $sql_port in 0*|*[!0-9]*) die "SQL_PORT is a port, not '$sql_port'" ;; esac
[ "$sql_port" -le 65535 ] || die "SQL_PORT is a port, not '$sql_port'"
case $sql_pool in 0*|*[!0-9]*) die "SQL_POOL is a number of connections, not '$sql_pool'" ;; esac
for v in "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user"; do
    case ${v#*=} in [A-Za-z_]*) ;; *) die "${v%%=*} is a name (letters, digits, _), not '${v#*=}'" ;; esac
    case ${v#*=} in *[!A-Za-z0-9_]*) die "${v%%=*} is a name (letters, digits, _), not '${v#*=}'" ;; esac
done
case $sql_ssl in 0) sql_ssl_macro=false ;; 1) sql_ssl_macro=true ;; *) die "ENABLE_SQL_TLS is yes or no, not '$sql_ssl'" ;; esac
# a macro is YAML: a password of these characters, and not a number, is a string
case ${SQL_PASSWORD:-} in
    '') ;;
    *[!A-Za-z0-9._~-]*|[0-9.-]*) die "SQL_PASSWORD: letters, digits and . _ ~ -, starting with a letter (ejabberd reads it as YAML)" ;;
esac
pg_bundled=; [ "$sql_host" != postgres ] || pg_bundled=1

# the server's descriptors (its compose file's ulimit)
nofile=$(keep compose.env SERVER_NOFILE 524288)
case $nofile in ''|0*|*[!0-9]*) die "SERVER_NOFILE is a number of descriptors, not '$nofile'" ;; esac
# single or cluster
mode=$(pick compose.env ENABLE_CLUSTER 0)
case $mode in
    0) mode=single node= seed= dist_port= upload_dir= ;;
    1)
        mode=cluster
        node=$(keep compose.env CLUSTER_NODE '') seed=$(keep compose.env CLUSTER_SEED '')
        dist_port=$(keep compose.env CLUSTER_PORT 4370) upload_dir=$(keep compose.env UPLOAD_DIR '')
        is_ip "$node" || die "ENABLE_CLUSTER=yes: CLUSTER_NODE is this host's private IPv4 address, not '$node'"
        [ -z "$seed" ] || is_ip "$seed" || die "CLUSTER_SEED is the first node's private IPv4 address, not '$seed'"
        [ "$seed" != "$node" ] || seed=
        case $dist_port in ''|0*|*[!0-9]*) die "CLUSTER_PORT is a port, not '$dist_port'" ;; esac
        [ "$TLS_CERTS" != acme ] || die "ENABLE_CLUSTER=yes takes TLS_CERTS=files: ejabberd's ACME answers on one node only (docs/cluster.md)"
        case $upload_dir in /*) ;; *) die "ENABLE_CLUSTER=yes: UPLOAD_DIR is the absolute path of the uploads' directory all nodes share, not '$upload_dir'" ;; esac
        [ -d "$upload_dir" ] || die "UPLOAD_DIR=$upload_dir: no such directory"
        [ -z "$pg_bundled" ] || [ -z "$seed" ] ||
            die "ENABLE_CLUSTER=yes: SQL_HOST is the PostgreSQL the nodes share (the first node's CLUSTER_NODE when it runs the bundled one)"
        # a state made for another host (the first one's, copied) and no
        # CLUSTER_SEED: this host would join nothing and be a second first node, a
        # second server on the one database with a MUX and gateways of its own
        ! was_node=$(saved compose.env CLUSTER_NODE) || [ "$was_node" = "$node" ] || [ -n "$seed" ] || [ "${CONVERTED:-}" = 1 ] ||
            die "CLUSTER_NODE=$node is another host than the one this state was made for ($was_node), and no CLUSTER_SEED: a host made from the first one's copied state joins it with CLUSTER_SEED=$was_node (docs/cluster.md); without it there would be two servers on one database. If it is this same host and its address changed: make down, empty its \`database\` volume (it names the old address; NOT \`postgres\`, which holds the accounts and the messages), then CONVERTED=yes with this make env; docs/cluster.md has the steps for the other hosts, and for a PostgreSQL of your own"
        ;;
    *) die "ENABLE_CLUSTER is yes or no, not '$mode'" ;;
esac
# where the parts that run once run
parts_here=1
if [ "$mode" = cluster ]; then
    [ -z "$seed" ] || parts_here=0
    parts_here=$(printenv ENABLE_CLUSTER_PARTS || { [ "$(saved compose.env CLUSTER_NODE)" = "$node" ] && saved compose.env ENABLE_CLUSTER_PARTS; } || echo $parts_here)
    case $parts_here in 0|1) ;; *) die "ENABLE_CLUSTER_PARTS is yes or no, not '$parts_here'" ;; esac
    reunite=$(keep compose.env ENABLE_CLUSTER_REUNITE 1)
    case $reunite in 0|1) ;; *) die "ENABLE_CLUSTER_REUNITE is yes or no, not '$reunite'" ;; esac
    # (the further domains' instances are not built for it: they connect to this host's node alone)
    [ "$rooms" = muc ] || for d in $more; do ! has_rooms "$d" ||
        die "ENABLE_CLUSTER=yes with $(cget "$rooms" switch)=yes and rooms on more domains ($d) is not built yet: ROOMS_DOMAINS=$DOMAIN gives the first domain rooms alone, or $(cget "$rooms" switch)=no"; done
    # given: as it is; else what is kept (a copied state's too), this node and its seed added
    cluster=$(echo ${CLUSTER_NODES:-} | tr ',' ' ')
    [ -n "$cluster" ] || for n in $(saved compose.env CLUSTER_NODES) $node $seed; do has_word "$n" $cluster || cluster="$cluster $n"; done
    cluster=$(echo $cluster)
    for n in $cluster; do is_ip "$n" || die "CLUSTER_NODES is the private IPv4 addresses of all the nodes, and '$n' is none"; done
    has_word "$node" $cluster || die "CLUSTER_NODES=\"$cluster\" leaves out this host's CLUSTER_NODE, $node"
else
    [ -z "${CLUSTER_NODES:-}" ] || die "CLUSTER_NODES is for ENABLE_CLUSTER=yes: the private addresses of its nodes"
    [ -z "${ENABLE_CLUSTER_PARTS:-}" ] || die "ENABLE_CLUSTER_PARTS is for ENABLE_CLUSTER=yes: one server alone runs its parts itself"
    [ -z "${ENABLE_CLUSTER_REUNITE:-}" ] || die "ENABLE_CLUSTER_REUNITE is for ENABLE_CLUSTER=yes: one server alone has nobody to lose"
fi
# elsewhere PART: it runs once, and on another host of the cluster
elsewhere() { [ "$parts_here" = 0 ] && runs_once "$1"; }
runs_once() { cget "$1" secret >/dev/null || cget "$1" once >/dev/null; }

# --- REGISTRATION and what belongs to it, ENABLE_INVITES, CAPTCHA_* (docs/accounts.md): who may make an account in an app, the same
# words on every server
new_ways=invite     # a deployment made new: restricted, by these ways
# a network REGISTRATION_LAN may name: IPv4 of /8 or narrower, IPv6 of /7 or narrower. None that begins below 200::, where
# all of IPv4 has its place written as IPv6 (::ffff:0:0/96)
is_network() {
    n=${1%/*} b=${1##*/}
    case $1 in */*) ;; *:*) b=128 ;; *) b=32 ;; esac
    case $b in ''|*[!0-9]*|0?*|????*) return 1 ;; esac
    case $n in
        *:*) case $n in *[!0-9A-Fa-f:]*|*:::*|*::*::*|:*|?????*:*:*:*:*:*:*:*:*) return 1 ;; esac
            case ${n%%:*} in ?????*) return 1 ;; esac
            [ $((0x${n%%:*})) -ge 512 ] && [ "$b" -ge 7 ] && [ "$b" -le 128 ] ;;
        *) is_ip "$n" && [ "$b" -ge 8 ] && [ "$b" -le 32 ] ;;
    esac
}
# this host's own addresses and every router's of its routes, where they can be read: some routers put their own in the clients' place
host_addresses() {
    { ${IPROUTE:-ip} -o addr show 2>/dev/null | sed -n 's/^.* inet6\{0,1\} \([^ /]*\).*/\1/p'
      for v in 4 6; do ${IPROUTE:-ip} -$v route show table all 2>/dev/null | grep -oE 'via (inet6? )?[^ ]+' | sed 's/.* //'; done; } |
        grep -v '^127\.\|^::1$\|^[Ff][Ee]80:' | sort -u | paste -sd' ' -
}
# registration_before: a deployment from before there was REGISTRATION keeps what it had: its settings.env in the
# older words (until 2027.02, as old-names)
registration_before() {
    captcha_was=1 difficulty_was=$(saved settings.env POW_DIFFICULTY) || difficulty_was=6
    interval_was=$(saved settings.env REGISTRATION_TIMEOUT) || interval_was=600
    ways_was="invite captcha" invites_was=1
    if [ "$SERVER" = prosody ]; then
        [ "$(saved settings.env OPEN_REGISTRATION)" = 1 ] || ways_was=invite
        [ "$(saved settings.env USER_INVITES)" = 1 ] || invites_was=0
    fi
    said="registration has settings of its own now, and stays as it was"
    if [ "$difficulty_was" = 0 ]; then
        captcha_was=0 difficulty_was=6 ways_was=invite
        said="registration has settings of its own now. It asked no proof of anybody (POW_DIFFICULTY=0), which is no more: from now on people come by invitation; rooms behind a CAPTCHA let everybody in, as before"
    fi
    echo "make env: $said: REGISTRATION=restricted REGISTRATION_VIA=\"$ways_was\"$([ $captcha_was = 1 ] || echo " ENABLE_CAPTCHA=no") (docs/accounts.md)" >&2
}
# accounts_elsewhere PART: a part makes everybody's accounts (WITH_SSO), so nobody makes one in an
# app: REGISTRATION=closed and ENABLE_INVITES=no of themselves, and whatever asks for more is refused
accounts_elsewhere() {
    how="$(said "$1"): people get their accounts at $(accounts_page "$1"), so nobody registers or invites in an app"
    out="Leave it out, or $(cget "$1" switch)=no"
    case ${REGISTRATION:-closed} in
        closed) ;;
        *) die "REGISTRATION=$REGISTRATION does not go with $how. $out" ;;
    esac
    [ -z "${REGISTRATION_VIA:-}" ] || die "REGISTRATION_VIA=\"$REGISTRATION_VIA\" does not go with $how. $out"
    [ -z "${REGISTRATION_LAN:-}" ] || die "REGISTRATION_LAN does not go with $how. $out"
    [ "${ENABLE_INVITES:-0}" = 0 ] || die "ENABLE_INVITES=yes does not go with $how. $out"
    REGISTRATION=closed ENABLE_INVITES=0
}
registration_setting() {
    captcha_was=1 difficulty_was=6 interval_was=600 ways_was=$new_ways invites_was=1
    by=$(accounts_by is_on)
    [ ! -f "$state/settings.env" ] || saved settings.env REGISTRATION >/dev/null ||
        if [ -n "$by" ]; then registration_before 2>/dev/null; else registration_before; fi
    if [ -n "$by" ]; then accounts_elsewhere "$by"
    elif [ -n "$(accounts_by was_on)" ] && [ -z "${REGISTRATION:-}" ]; then
        # what there was before that part is not known any more, and nobody is let in unasked
        echo "make env: the accounts that are there stay, with their passwords. Nobody makes one in an app: REGISTRATION=closed. For invitations again: REGISTRATION=restricted ENABLE_INVITES=yes (docs/accounts.md)" >&2
        REGISTRATION=closed
    fi
    interval=$(pick settings.env REGISTRATION_INTERVAL "$interval_was")
    case $interval in infinity) ;; 0*|*[!0-9]*) die "REGISTRATION_INTERVAL is a number of seconds or infinity, not '$interval'" ;; esac
    invites=$(pick settings.env ENABLE_INVITES "$invites_was" INVITES_ENABLED)
    case $invites in 0|1) ;; *) die "ENABLE_INVITES is yes, everybody may invite, or no, the administrators alone, not '$invites'" ;; esac
    # $captcha is what the servers read: 0, 1 (the proof of work) or image. A kind named turns it on; compose.env keeps the picture
    captcha=$(saved settings.env CAPTCHA_ENABLED) || captcha=$captcha_was
    captcha_type=$(pick compose.env CAPTCHA_TYPE "$([ "$captcha" = image ] && echo image || echo pow)") pow=$(pick settings.env CAPTCHA_DIFFICULTY "$difficulty_was")
    case $captcha_type in pow|image) ;; *) die "CAPTCHA_TYPE is pow (a proof of work) or image (a picture of characters), not '$captcha_type'" ;; esac
    if [ -n "${ENABLE_CAPTCHA:-}" ]; then captcha=$ENABLE_CAPTCHA; elif [ -n "${CAPTCHA_TYPE:-}" ]; then captcha=1; fi
    case $captcha in 0) ;; 1|image) captcha=1; [ $captcha_type = pow ] || captcha=image ;; *) die "ENABLE_CAPTCHA is yes or no, not '$captcha'" ;; esac
    [ $captcha != image ] || [ -z "${CAPTCHA_DIFFICULTY:-}" ] || die "CAPTCHA_DIFFICULTY is the proof of work's, and CAPTCHA_TYPE=image asks for the text of a picture: leave it out, or CAPTCHA_TYPE=pow. The guests' own proof is GUESTS_DIFFICULTY"
    case $pow in [1-9]|1[0-6]) ;; *) die "CAPTCHA_DIFFICULTY is a number of hex digits, 1 to 16, not '$pow'$([ "$pow" != 0 ] || echo ": ENABLE_CAPTCHA=no asks nothing")" ;; esac

    registration=$(pick settings.env REGISTRATION restricted) ways= lan= not_lan=
    case $registration in
        closed|open) [ -z "${REGISTRATION_VIA:-}" ] || die "REGISTRATION_VIA says by which ways a restricted registration goes, and REGISTRATION is $registration: leave it out, or REGISTRATION=restricted" ;;
        restricted)
            given=$(pick settings.env REGISTRATION_VIA "$ways_was" | tr ',' ' ')
            for w in $given; do case $w in invite|captcha|lan) ;; *) die "REGISTRATION_VIA is one or more of invite, captcha and lan, not '$w'" ;; esac; done
            for w in invite captcha lan; do ! has_word $w $given || ways="$ways $w"; done
            ways=${ways# }
            [ -n "$ways" ] || die "REGISTRATION_VIA names no way: that is REGISTRATION=closed" ;;
        *) die "REGISTRATION is closed, restricted or open, not '$registration'" ;;
    esac
    [ "$captcha" != 0 ] || ! has_word captcha $ways || die "ENABLE_CAPTCHA=no asks nothing of anybody, and REGISTRATION_VIA=\"$ways\" lets people in by it: name the ways without captcha, such as REGISTRATION_VIA=invite"
    if [ "$registration" = open ]; then
        [ "$kind" = off ] || die "REGISTRATION=open is for a server that federates with nobody (ENABLE_FEDERATION=no): with accounts for every robot other servers would soon block this one. For everybody behind a proof of work: REGISTRATION=restricted REGISTRATION_VIA=\"invite captcha\""
        echo "make env: REGISTRATION=open: whoever reaches this server makes as many accounts as they like, robots too, without a proof and without a limit" >&2
    fi
    if ! has_word lan $ways; then
        [ -z "${REGISTRATION_LAN:-}" ] || die "REGISTRATION_LAN names the networks of REGISTRATION_VIA=lan, and that is not among the ways ($registration${ways:+: $ways})"
        return 0
    fi
    lan=$(pick settings.env REGISTRATION_LAN '' | tr ',' ' '); lan=$(echo $lan)
    [ -n "$lan" ] || die "REGISTRATION_VIA=lan needs your networks: REGISTRATION_LAN=\"192.168.0.0/16 fd00::/8\". They are not guessed"
    for w in $lan; do is_network "$w" || die "REGISTRATION_LAN is networks such as 192.168.0.0/16 or fd00::/8 (IPv4 /8 or narrower, IPv6 /7 or narrower and not of ::/8), not '$w'"; done
    [ "$mode" != cluster ] || die "REGISTRATION_VIA=lan is not for a cluster: the balancer in front gives every client its own address"
    why=$(addresses_hidden "$ENGINE") || why=unknown
    case $why in
        '') ;;
        unknown) echo "make env: $ENGINE did not say whether it hides the clients' addresses. Where it does, nobody counts as from REGISTRATION_LAN" >&2 ;;
        *) die "REGISTRATION_VIA=lan does nothing with $why: it hides the clients' addresses, so nobody counts as from your network (docs/certificates-dns-ports.md, \"The clients' addresses\"). REGISTRATION_VIA=invite" ;;
    esac
    not_lan=$(host_addresses)
    [ -n "$not_lan" ] || echo "make env: this host's and its router's addresses could not be read (no \`ip\`). Behind a router that puts its own address in the clients' place everybody would count as from REGISTRATION_LAN" >&2
}
# registration_lines: settings.env's, read by every server's entry point or configuration, by the names those have
registration_lines() {
    printf '%s\n' "REGISTRATION=$registration" "REGISTRATION_INTERVAL=$interval" "INVITES_ENABLED=$invites" "CAPTCHA_ENABLED=$captcha" "CAPTCHA_DIFFICULTY=$pow"
    [ -z "$ways" ] || echo "REGISTRATION_VIA=$ways"
    [ -z "$lan" ] || printf '%s\n' "REGISTRATION_LAN=$lan" "REGISTRATION_NOT_LAN=$not_lan"
}

# --- ENABLE_GUESTS and GUESTS_DIFFICULTY (docs/guests.md): people without an account in the rooms of a part that takes them
# (guests= in its description), by anonymous logins
guests_part() { for c in $(components); do ! "$1" "$c" || ! cget "$c" guests >/dev/null || return 0; done; return 1; }
guests_setting() {
    guests_was=0 guests_pow_was=auto
    if [ -f "$state/settings.env" ] && ! saved settings.env GUESTS_ENABLED >/dev/null; then
        # from before there was the switch: they came with the rooms by themselves
        guests_pow_was=$(saved settings.env ANONYMOUS_POW) || guests_pow_was=auto
        # Prosody had auto written as the registration's number
        [ "$SERVER" != prosody ] || [ "$guests_pow_was" != "$difficulty_was" ] || guests_pow_was=auto
        if guests_part was_on && guests_part is_on; then
            guests_was=1
            [ -n "${ENABLE_GUESTS:-}" ] || echo "make env: the rooms' guests have a switch of their own now, and stay: ENABLE_GUESTS=yes. ENABLE_GUESTS=no shuts them out (docs/guests.md)" >&2
        fi
    fi
    guests=$(pick settings.env ENABLE_GUESTS "$guests_was" GUESTS_ENABLED) guests_pow=$(pick settings.env GUESTS_DIFFICULTY "$guests_pow_was")
    case $guests in 0|1) ;; *) die "ENABLE_GUESTS is yes, people without an account may enter the rooms that let them, or no, not '$guests'" ;; esac
    case $guests_pow in auto|0|[1-9]|1[0-6]) ;; *) die "GUESTS_DIFFICULTY is auto (as CAPTCHA_DIFFICULTY), a number of hex digits, 1 to 16, or 0 for no proof of work, not '$guests_pow'" ;; esac
    [ "$guests" = 1 ] && ! guests_part is_on || return 0
    [ -z "${ENABLE_GUESTS:-}" ] || die "ENABLE_GUESTS=yes needs WITH_MUX=yes: the server's own rooms take no guests"
    echo "make env: ENABLE_GUESTS=no now: the server's own rooms take no guests" >&2
    guests=0
}
# guests_lines: settings.env's, for every server
guests_lines() { printf '%s\n' "GUESTS_ENABLED=$guests" "GUESTS_DIFFICULTY=$guests_pow"; }

# the uploads' and the ACME directory's addresses: the servers' common settings
registration_setting
guests_setting
upload_url=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/$(sget upload_path || echo files)/")
# the operator's own authorities: the certificates alone, for the file may hold a key beside them
if [ -n "${TLS_CA_BUNDLE:-}" ]; then
    openssl x509 -in "$TLS_CA_BUNDLE" -noout 2>/dev/null || die "TLS_CA_BUNDLE=$TLS_CA_BUNDLE has no certificate"
    ca_bundle=$(sed -n '/-BEGIN CERTIFICATE-/,/-END CERTIFICATE-/p' "$TLS_CA_BUNDLE")
elif [ -n "${TLS_CA_BUNDLE-x}" ]; then ca_bundle=$(cat "$state/tls-ca/ca.pem" 2>/dev/null || :)
else ca_bundle=; fi
acme_url=$(pick settings.env TLS_ACME_URL https://acme-v02.api.letsencrypt.org/directory ACME_URL)

# --- the quotas an account has unless it was given its own (quota.sh)
# (a new deployment has none; one from 202612.2 or before that never named them has that release's, 1G and 128M, and keeps them)
if [ -f "$state/settings.env" ]; then files_was=1G messages_was=128M; else files_was=unlimited messages_was=unlimited; fi
upload_quota=$(quota_bytes QUOTA_FILES "$(pick settings.env QUOTA_FILES $files_was UPLOAD_QUOTA)" 0) || exit 1
message_quota=$(quota_bytes QUOTA_MESSAGES "$(pick settings.env QUOTA_MESSAGES $messages_was MESSAGE_QUOTA)" 1048576) || exit 1
# was QUOTA_MESSAGES ever given? (a part that strangers can fill has a bound of its own where it was not; an older
# deployment gave it when it is not that release's own)
quota_said=$([ -z "${QUOTA_MESSAGES:-}" ] && saved compose.env QUOTA_MESSAGES_GIVEN) || quota_said=1
[ -n "${QUOTA_MESSAGES:-}" ] || saved compose.env QUOTA_MESSAGES_GIVEN >/dev/null || case $message_quota in unlimited|134217728) quota_said=0 ;; esac
was_quota=$(saved settings.env MESSAGE_QUOTA || echo 134217728)
[ ! -f "$state/settings.env" ] || [ "$message_quota" = unlimited ] ||
    { [ "$was_quota" != unlimited ] && [ "$message_quota" -ge "$was_quota" ]; } ||
    echo "make env: QUOTA_MESSAGES is lower than it was: within an hour of make up every account past it LOSES its oldest messages, for good" >&2
# whether people may delete files they uploaded (each server writes 0 its own way, and nothing for 1, its default)
upload_delete=$(pick settings.env ENABLE_UPLOAD_DELETE 1 UPLOAD_DELETE)
case $upload_delete in 0|1) ;; false) upload_delete=0 ;; *) die "ENABLE_UPLOAD_DELETE is yes or no, not '$upload_delete'" ;; esac
# quota_lines [PREFIX]: the server's lines for them, always: without one the next make env would take the deployment for an old one
quota_lines() { printf '%s\n' "${1:-}UPLOAD_QUOTA=$upload_quota" "${1:-}MESSAGE_QUOTA=$message_quota"; }

# --- what the parts ask of the common settings, now that these are settled
for c in $(components); do ! is_on "$c" || hook "${c}_check_last"; done

# --- ENV_VARS: what the server's process reads and no setting has
env_vars=$(pick compose.env ENV_VARS "${env_vars_was:-}")
env_vars=$(echo $env_vars)
for v in $env_vars; do
    n=${v%%=*}
    case $v in *[!A-Za-z0-9_=.,:/@%+-]*|=*|[0-9]*) n= ;; *=*) ;; *) n= ;; esac
    case $n in ''|*[!A-Za-z0-9_]*) die "ENV_VARS is \"NAME=value ...\", each value without spaces, quotes and \$, not '$v'" ;; esac
    # ours: a name make env writes, or a container's file gives
    ! { [ "$n" != HEAP ] && { case $n in EJABBERD_*|OPENFIRE_*|ERLANG_COOKIE) true ;; *) false ;; esac ||
        grep -qE "(^|[^A-Za-z0-9_]|EJABBERD_MACRO_)$n(=|:)" "$here/scripts/env.sh" "$here/$SERVER/env.sh" "$here/compose/$SERVER.yaml"; }; } ||
        die "ENV_VARS: $n is one of our own names: give it as a setting of make env (docs/settings.md)"
done

# ====== everything is checked: from here on, the files ======
# --- what is fixed once the deployment has started (the file `choices`, and
# fixed= in the server's and the parts' descriptions): refused here, when
# every choice has been found sound and before anything is written. A
# deployment made now is marked as not started, and make up takes the mark
# away; one without the mark, as every one made before there was a mark,
# has started.
fixed_check
# The images that work below, before anything is written: docker without root gives the keys to the
# containers' groups through the server's image (to_group), and deltagram's makes the mail's keys
for i in $([ "$(id -u)" = 0 ] || [ "${ENGINE##*/}" = podman ] || echo "$IMAGE"
           ! is_on deltagram || elsewhere deltagram || [ -e "$state/deltagram/key" ] || echo "$DELTAGRAM_IMAGE"); do
    "$ENGINE" image inspect "$i" >/dev/null 2>&1 || "$ENGINE" pull -q "$i" >/dev/null ||
        die "the image $i is not here and cannot be fetched (the reason is above). Nothing was written"
done
[ -f "$state/compose.env" ] || fresh=1
mkdir -p "$state/certs" "$state/apushd"
[ -z "${fresh:-}" ] || : > "$state/unstarted"
chmod 0700 "$state"   # no other user of the host reads certs/ (the containers see their mounts alone)
# ca_dir: the directory of TLS_CA_BUNDLE, which a part mounts at /ca whether there is a file in it or not
ca_dir() { mkdir -p "$state/tls-ca"; chmod 0755 "$state/tls-ca"; }
rand() { head -c 48 /dev/urandom | base64 | tr -d '/+=' | head -c 40; }
[ -f "$state/secrets.env" ] || (umask 077; for m in COMPONENT_SECRET STUN_SECRET; do
    echo "EJABBERD_MACRO_$m=$(rand)"
    done > "$state/secrets.env")
# the PostgreSQL's password: given, it replaces the kept one; else made once
if [ -n "${SQL_PASSWORD:-}" ]; then
    (umask 077; { grep -v '^EJABBERD_MACRO_SQL_PASSWORD=' "$state/secrets.env" || :
        echo "EJABBERD_MACRO_SQL_PASSWORD=$SQL_PASSWORD"; } > "$state/secrets.env.tmp")
    mv "$state/secrets.env.tmp" "$state/secrets.env"
fi
grep -q '^EJABBERD_MACRO_SQL_PASSWORD=.' "$state/secrets.env" ||
    echo "EJABBERD_MACRO_SQL_PASSWORD=s$(rand)" >> "$state/secrets.env"
# the Erlang cookie, the same on every node of a cluster
grep -q '^ERLANG_COOKIE=.' "$state/secrets.env" || echo "ERLANG_COOKIE=$(rand)" >> "$state/secrets.env"
sql_password=$(sed -n 's/^EJABBERD_MACRO_SQL_PASSWORD=//p' "$state/secrets.env")
# the bundled PostgreSQL's own settings: its first start makes the user and
# the database, and runs ejabberd/sql/init.sh (compose/postgres.yaml)
if [ -n "$pg_bundled" ]; then
    (umask 077; printf '%s\n' '# make env: the bundled PostgreSQL (rewritten by every make env)' \
        "POSTGRES_USER=$sql_user" "POSTGRES_DB=$sql_db" "POSTGRES_PASSWORD=$sql_password" > "$state/postgres.env.tmp")
    mv "$state/postgres.env.tmp" "$state/postgres.env"
else
    rm -f "$state/postgres.env"
fi
# each component listener's hosts map, written once: its names with a
# secret of their own; push.<domain> (apushd) on COMPONENT_SECRET. A part
# not on has its entry too, and no one its secret: the image's
# configuration names every map. The names are ejabberd's macros, whoever
# the server is: they are where these secrets have always been kept.
component() {   # component MACRO SECRET NAME...: the map, then its secret
    m=$1 s=$2; shift 2
    grep -q "^EJABBERD_MACRO_$m=." "$state/secrets.env" ||
        echo "EJABBERD_MACRO_$m={$(for n; do printf '%s.%s: {password: %s}, ' "$n" "$DOMAIN" "$s"; done | sed 's/, $//')}" >> "$state/secrets.env"
    s=$(sed -n "s/^EJABBERD_MACRO_$m={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env")
    [ -n "$s" ] || die "$state/secrets.env: EJABBERD_MACRO_$m is not {<name>: {password: <secret>}, ...}"
    # a map of one name whose name has changed (a part that became the rooms'
    # service, or stopped being it): the name is written anew, the secret kept
    if [ $# = 1 ] && ! grep -q "^EJABBERD_MACRO_$m={$1\.$DOMAIN: " "$state/secrets.env"; then
        (umask 077; { grep -v "^EJABBERD_MACRO_$m=" "$state/secrets.env" || :
            echo "EJABBERD_MACRO_$m={$1.$DOMAIN: {password: $s}}"; } > "$state/secrets.env.tmp")
        mv "$state/secrets.env.tmp" "$state/secrets.env"
    fi
    echo "$s"
}
secret=$(component PUSH_COMPONENT "$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")" push)
# the parts': secret=MACRO LETTER NAME gives secret_NAME, and what else a
# part keeps in secrets.env (its hook <part>_secrets), on or not
for c in $(components); do
    if s=$(cget "$c" secret); then
        set -- $s
        # a part whose map is made when it is first on (secret_on=): until
        # then no line, and the image's configuration has an empty map
        if cget "$c" secret_on >/dev/null && ! is_on "$c" && ! grep -q "^EJABBERD_MACRO_$1=" "$state/secrets.env"; then
            eval "secret_$3="
            hook "${c}_secrets"
            continue
        fi
        v=$(component "$1" "$2$(rand)" "$(rooms_label "$c")") || exit 1
        eval "secret_$3=\$v"
    fi
    hook "${c}_secrets"
done
# the people directory's map, from before it was removed: nothing listens for it
if grep -q '^EJABBERD_MACRO_PEOPLE_COMPONENT=' "$state/secrets.env"; then
    (umask 077; grep -v '^EJABBERD_MACRO_PEOPLE_COMPONENT=' "$state/secrets.env" > "$state/secrets.env.tmp")
    mv "$state/secrets.env.tmp" "$state/secrets.env"
fi

# --- the server's settings, and compose's
# (settings.env and compose.env are written under another name and put in
# place whole, as every other file: a make env cut short leaves the old
# ones, never half a file that the next run would read defaults from)
rm -f "$state/settings.env.tmp"
${SERVER}_settings
# without apushd the server's own push module steps back, and the server keeps other servers out of push.<domain>
is_on apushd || echo "APUSHD=0" >> "$state/settings.env.tmp"
[ -z "$env_vars" ] || printf '%s\n' $env_vars >> "$state/settings.env.tmp"
mv "$state/settings.env.tmp" "$state/settings.env"
with() {    # with KEY: the server's compose file of that key, when it has one
    f=$(sget "$1") && files=$files:$f || :
}
if command -v "${SERVER}_files" >/dev/null 2>&1; then
    files=$(${SERVER}_files)       # a server that lists its files itself
else
    files=$(sget compose) nodes_for=
    [ -z "$pg_bundled" ] || with compose_postgres
    [ "$mode" != cluster ] || with compose_cluster
    [ "$mode" != cluster ] || [ -z "$pg_bundled" ] || with compose_cluster_postgres
    [ "$TLS_CERTS" != acme ] || with compose_acme
    for c in $(components); do
        is_on "$c" || { ! f=$(cget "$c" without) || files=$files:$f; continue; }
        # what the server itself needs for the part, on every host of a cluster
        ! f=$(cget "$c" "server_$SERVER") || files=$files:$f
        [ "$mode" != cluster ] || ! f=$(cget "$c" "server_${SERVER}_cluster") || files=$files:$f
        ! elsewhere "$c" && ! cget "$c" without >/dev/null || continue
        # in a cluster a file of its own: outside the node's namespace, to any node
        if [ "$mode" = cluster ] && f=$(cget "$c" "compose_${SERVER}_cluster"); then files=$files:$f nodes_for="$nodes_for $c"
        else files=$files:$(cget "$c" "compose_$SERVER"); fi
        [ "$TLS_CERTS" != acme ] || ! f=$(cget "$c" "compose_${SERVER}_acme") || files=$files:$f
        # and those the part makes itself (its hook <part>_files: a name a line)
        for f in $(hook "${c}_files"); do files=$files:$f; done
    done
    [ -z "$nodes_for" ] || files=$files:state/$DOMAIN/compose.nodes.yaml
fi
# Docker's own log, json-file, grows without a bound; its `local` keeps 100 MB of a container.
# Another one the host's daemon.json names stays, and with Podman nothing of this is there. After
# the first file, whose directory is the project's; before those that take a service out again.
if [ "${ENGINE##*/}" != podman ] && [ "$("${ENGINE:-false}" info -f '{{.LoggingDriver}}' 2>/dev/null)" = json-file ]; then
    { echo "# make env: a bound for the containers' logs on Docker (rewritten by every make env)"
      echo "services:"
      (cd "$here" && awk '/^[^ #]/ {on = /^services:/} on && /^  [A-Za-z0-9_-]+:/ {sub(/:.*/, ""); print}' $(echo "$files" | tr : ' ')) |
          sort -u | sed 's/$/: {logging: {driver: local}}/'
    } > "$state/compose.logs.yaml"
    case $files in
        *:*) files=${files%%:*}:state/$DOMAIN/compose.logs.yaml:${files#*:} ;;
        *) files=$files:state/$DOMAIN/compose.logs.yaml ;;
    esac
else rm -f "$state/compose.logs.yaml"; fi
# the operator's own compose file, last, so that it has the last word (docs/settings.md)
[ ! -s "$state/compose.local.yaml" ] || files=$files:state/$DOMAIN/compose.local.yaml
{
    echo "# make env: compose's variables for this deployment (rewritten by every make env)"
    echo "COMPOSE_PROJECT_NAME=anotherim-$(echo "$DOMAIN" | tr . -)"
    echo "COMPOSE_FILE=$files"
    echo "COMPOSE_DIR=compose"
    echo "EJABBERD_MACRO_SERVER=$no_way_back"
    echo "DOMAIN=$DOMAIN"
    echo "SERVER=$SERVER"
    hook "${SERVER}_compose"
    echo "TLS_CERTS=$TLS_CERTS"
    echo "QUOTA_MESSAGES_GIVEN=$quota_said"
    echo "IMAGE=$IMAGE"
    echo "APUSHD_IMAGE=$APUSHD_IMAGE"
    [ -z "$pg_bundled" ] || echo "POSTGRES_IMAGE=$POSTGRES_IMAGE"
    echo "ENABLE_SQL_TLS=$sql_ssl"
    echo "SERVER_NOFILE=$nofile"
    echo "ENABLE_CLUSTER=$([ "$mode" = cluster ] && echo 1 || echo 0)"
    if [ "$mode" = cluster ]; then
        echo "CLUSTER_NODE=$node"
        echo "CLUSTER_SEED=$seed"
        echo "CLUSTER_PORT=$dist_port"
        echo "UPLOAD_DIR=$upload_dir"
        echo "ENABLE_CLUSTER_PARTS=$parts_here"
        echo "ENABLE_CLUSTER_REUNITE=$reunite"
        echo "CLUSTER_NODES=$cluster"
        away=$(for c in $(components); do ! is_on "$c" || ! elsewhere "$c" || echo "$c"; done | xargs)
        [ -z "$away" ] || echo "PARTS_ELSEWHERE=$away"
    fi
    echo "UPLOAD_PORT=$upload_port"
    # (a label of those who read the file: with another file make up makes them anew)
    [ -z "$ca_bundle" ] || echo "TLS_CA_SUM=$(printf '%s\n' "$ca_bundle" | cksum | cut -d' ' -f1)"
    hook store_compose
    for c in $(components); do
        is_on "$c" || continue
        ! img=$(cget "$c" image) || eval "echo \"$img=\$$img\""
        for img in $(more_images "$c"); do eval "echo \"$img=\$$img\""; done
        hook "${c}_compose"
    done
    [ -z "$push_line" ] || echo "$push_line"
    [ -z "$apns_id" ] || printf '%s\n' "PUSH_APNS_KEY_ID=$apns_id" "PUSH_APNS_TEAM_ID=$apns_team" "PUSH_APNS_BUNDLE=$apns_bundle"
    [ -z "$env_vars" ] || echo "ENV_VARS=$env_vars"
    [ "$fed_on" = 1 ] || echo "ENABLE_FEDERATION=0"
    [ -z "$fed_domains" ] || echo "FEDERATION_DOMAINS=$fed_domains"
    [ "$captcha_type" = pow ] || echo "CAPTCHA_TYPE=$captcha_type"
    for v in $matrix_federation; do echo "$v"; done
    [ "$rooms" = muc ] || echo "$(cget "$rooms" switch)=1"
    [ -z "$more" ] || echo "DOMAINS=$(echo $DOMAIN $more | tr ' ' ',')"
    [ -z "$rooms_domains" ] || echo "ROOMS_DOMAINS=$rooms_domains"
    [ -z "$rooms_at" ] || echo "ROOMS_AT=$rooms_at"
    [ -z "$rooms_also" ] || echo "ROOMS_ALSO=$rooms_also"
} > "$state/compose.env.tmp"
mv "$state/compose.env.tmp" "$state/compose.env"
# the parts that run once connect to `nodes`: every node's address, for one that runs
if [ -n "${nodes_for:-}" ]; then
    { echo "# make env: the cluster's nodes (CLUSTER_NODES), for the parts that run here (rewritten by every make env)"
      echo "services:"
      for c in $nodes_for; do
          for svc in $(cget "$c" nodes_to || echo "$c"); do echo "  $svc:"; echo "    extra_hosts:"; for n in $cluster; do echo "      - \"nodes:$n\""; done; done
          # and a further service of the part (nodes=SERVICE [others]): with `others` this host's node is left out
          getall "$here/components/$c/component" nodes | while read -r svc which; do
              others=$(for n in $cluster; do [ "${which:-}" = others ] && [ "$n" = "$node" ] || echo "      - \"nodes:$n\""; done)
              [ -z "$others" ] || printf '  %s:\n    extra_hosts:\n%s\n' "$svc" "$others"; done; done
    } > "$state/compose.nodes.yaml"
fi

# to_group DIR: a push service's settings and keys. Every file there is a
# secret but for its name: 0640, the owner kept and the group the service's,
# 65534 as its container sees it. As root, that group; with rootless podman,
# the one podman unshare maps it to (a subordinate id of the user); else
# (docker, not root) through a container of the server's image.
to_group() {
    chmod 0755 "$1"
    _g='chgrp 65534 -- "$@" && chmod 0640 -- "$@"'
    if [ "$(id -u)" = 0 ]; then
        sh -c "$_g" sh "$1"/*
    elif [ "${ENGINE##*/}" = podman ]; then
        "$ENGINE" unshare sh -c "$_g" sh "$1"/*
    else
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$1:/k:Z" "$IMAGE" \
            -c 'cd /k && chown "$(stat -c %u settings.json):65534" -- * && chmod 0640 -- *'
    fi || die "$1: cannot give its files to the push service's group 65534"
}

# --- apushd: the component, Web Push always, iOS and FCM when their keys are there
# (with another PUSH_SERVICE nothing is written and nothing taken away, its keys are there when it is on again)
if is_on apushd; then
dir=$state/apushd
if [ -n "${PUSH_FCM_KEY:-}" ]; then
    (umask 077; cp "$PUSH_FCM_KEY" "$dir/fcm.json.tmp") && mv "$dir/fcm.json.tmp" "$dir/fcm.json"
fi
if [ -n "${PUSH_APNS_KEY:-}" ]; then
    (umask 077; cat "$PUSH_APNS_KEY" > "$dir/apns.p8.tmp") && mv -f "$dir/apns.p8.tmp" "$dir/apns.p8"
fi
[ -f "$dir/vapid.pem" ] ||
    (umask 077; openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$dir/vapid.pem")
# a push endpoint is on a public address, or apushd does not go there; the
# deployment's own ntfy (WITH_NTFY=yes) may be on a private one: that name alone,
# https on 443 (from apushd 0.6-rc3 on; an older one does not read the line)
push_private=
! is_on ntfy || push_private=", \"privateHost\": \"ntfy.$DOMAIN\""
apple() {   # apple NAME TOPIC PUSHTYPE ENVIRONMENT
    printf ',\n    "%s": {"type": "apple", "apns": {"auth": {"type": "token", "keyFilePath": "/etc/apushd/apns.p8", "keyId": "%s", "teamId": "%s"}, "topic": "%s", "pushType": "%s", "environment": "%s"}}' \
        "$1" "$apns_id" "$apns_team" "$2" "$3" "$4"
}
(umask 077; {
    printf '{\n  "component": {"componentHostname": "push.%s", "componentKey": "%s",\n' "$DOMAIN" "$secret"
    printf '                "serverHostname": "%s", "serverPort": 5347},\n' "$SERVER"
    printf '  "pushModules": {\n'
    printf '    "anotherimWeb": {"type": "webpush", "webpush": {"vapidPrivateKeyPath": "/etc/apushd/vapid.pem", "subject": "mailto:admin@%s"%s}}' "$DOMAIN" "$push_private"
    if [ -f "$dir/apns.p8" ]; then
        apple anotherimIOSprod "$apns_bundle" alert production
        apple anotherimIOSdev "$apns_bundle" alert sandbox
        apple anotherimIOSVoipprod "$apns_bundle.voip" voip production
        apple anotherimIOSVoipdev "$apns_bundle.voip" voip sandbox
    fi
    if [ -f "$dir/fcm.json" ]; then
        printf ',\n    "anotherimAndroid": {"type": "google", "fcm": {"fcmSecretPath": "/etc/apushd/fcm.json"}}'
    fi
    printf '\n  }'
    printf '\n}\n'
} > "$dir/settings.json.tmp")
mv "$dir/settings.json.tmp" "$dir/settings.json"
to_group "$dir"
services="Web Push"
[ -f "$dir/apns.p8" ] && services="$services, iOS ($apns_bundle)"
[ -f "$dir/fcm.json" ] && services="$services, FCM"
echo "make env: push: $(push_words): $services" >&2
elif ! is_on fpush; then
    echo "make env: push: $(push_words) (apushd's keys stay)" >&2
fi

# --- what each part that is on keeps of its own
if [ -n "$ca_bundle" ]; then
    ca_dir; printf '%s\n' "$ca_bundle" > "$state/tls-ca/ca.pem.tmp"; chmod 0644 "$state/tls-ca/ca.pem.tmp"
    mv "$state/tls-ca/ca.pem.tmp" "$state/tls-ca/ca.pem"
else rm -f "$state/tls-ca/ca.pem"; fi
hook store_write
for c in $(components); do ! is_on "$c" || hook "${c}_write"; done

# --- what was chosen, in a line or two (make show DOMAIN=... says it all)
if [ -n "$more" ]; then
    echo "make env: domains: $DOMAIN, and beside it $(echo $more | sed 's/ /, /g'): accounts$([ "$rooms" != muc ] || echo " and rooms ($(for d in $DOMAIN $more; do rooms_main "$d"; done | paste -sd, - | sed 's/,/, /g'))") on each; uploads at $(case $upload_url in *@HOST@*) echo "$upload_url, each on its own name" ;; *) echo "${upload_url} for $DOMAIN and at ${upload_url}<domain>/ for each other one, on the one name" ;; esac); push (push.$DOMAIN) is the first domain's for all; the administrator is ${admin_name:-admin}@$DOMAIN alone" >&2
    for c in $(components); do
        ! is_on "$c" || [ "$(cget "$c" domains || echo one)" != one ] || [ "$rooms" = "$c" ] ||
            echo "make env: $(said "$c") serves $DOMAIN alone$(n=$(cget "$c" domains_note) && echo ": $n")" >&2
    done
fi
[ -z "$rooms_also" ] || echo "make env: rooms: $(for w in $rooms_also; do echo "${w%%=*}"; done | paste -sd, - | sed 's/,/, /g') keep the rooms they have; new ones are made at $(for d in $DOMAIN $more; do rooms_main "$d"; done | paste -sd, - | sed 's/,/, /g')" >&2
[ "$rooms" = muc ] ||
    echo "make env: rooms: $(cget "$rooms" title) is $(rooms_main "$DOMAIN")$(for d in $more; do ! has_rooms "$d" || printf ', and one of its own is %s' "$(rooms_main "$d")"; done), and the server's own rooms are not loaded.$(for d in $more; do has_rooms "$d" || printf ' %s has no rooms of its own: its accounts make theirs on %s.' "$d" "$(rooms_main "$DOMAIN")"; done) $(cget "$rooms" rooms_note || :)$([ "$mode" != cluster ] || echo " In a cluster every room is on this one service.")" >&2
for c in $(components); do
    is_on "$c" && p=$(cget "$c" serves) || continue
    echo "make env: $p: $(cget "$c" serves_note || cget "$c" title)" >&2
done
case $kind in
    on) ;;
    off) echo "make env: federation: off, with no other XMPP server" >&2 ;;
    *) echo "make env: federation: with $(echo $federation | sed 's/ /, /g') and their subdomains alone, both ways" >&2 ;;
esac
if [ "$mode" = cluster ]; then
    once=$(for c in $(components); do ! is_on "$c" || ! runs_once "$c" || cget "$c" switch; done | paste -sd, - | sed 's/,/, /g')
    if [ -n "$once" ] && [ "$parts_here" = 1 ]; then echo "make env: $once: run on this host ($node), and on no other of the cluster (ENABLE_CLUSTER_PARTS=no there, which CLUSTER_SEED= gives); they connect to one of $cluster$([ "$cluster" != "$node" ] || echo ", this node alone: CLUSTER_NODES=\"$node ...\" names the others too")" >&2
    elif [ -n "$once" ]; then echo "make env: $once: not run on this host, which has their settings alone; they run on one host of the cluster (ENABLE_CLUSTER_PARTS=yes moves them here, once that one has ENABLE_CLUSTER_PARTS=no)" >&2; fi
fi
