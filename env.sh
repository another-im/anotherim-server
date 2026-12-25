#!/bin/sh
# make env: everything a deployment is, in state/<domain>/ (docs/settings.md). This is the frame: it reads the choices, checks them
# together before anything is written, and writes what every deployment
# has. What a server or a part adds is its own: <server>/server and
# <server>/env.sh, components/<name>/component and components/<name>/env.sh
# (docs/components.md). The Makefile runs it with DOMAIN, IP, CERTS, the
# parts' switches, ENGINE, REGISTRY and the images; the other settings come
# from the environment (make passes those given on its command line).
#
# A second run keeps the secrets and keys, and every setting not given is
# as the last run wrote it, else its default; given empty, it is empty
# (CERTS, ROOMS, FEDERATION, the parts and the servers' own settings: not
# given), and PART=0 turns a part off.
#
# The choices (make show DOMAIN=... prints them as they are, make show what
# there is to choose):
#
#   SERVER      a directory with a file `server`: ejabberd (the default),
#               prosody or openfire. Given once and kept in compose.env: a deployment
#               stays what it was made (a state/<domain>/ from before SERVER
#               is ejabberd's). What a server has none of is refused.
#               A state directory of the 0.1 line (accounts in mnesia) is
#               refused, unless MOVED_FROM_01=1 says that it is being moved
#               by hand (docs/move-from-0.1.md; docs/update-backup.md).
#   the parts   a directory under components/, each with its switch:
#               TACKYGRAM, DELTAGRAM, MATRIGRAM, MUX (1 or 0). On when
#               compose.env's COMPOSE_FILE names its file. A part the server
#               cannot carry is refused, with the servers that can.
#   PROTOCOLS   the protocols the deployment speaks, by name: the server's
#               own (xmpp) and those of the parts (imap: DELTAGRAM, which
#               is the Delta Chat gateway and not mail hosting; matrix:
#               nothing to be had now, and refused saying so). Given, it turns on the first part there is for
#               each protocol named and turns off the parts of those left
#               out. Not kept by itself: it is what the parts say.
#   MORE_DOMAINS  more domains beside DOMAIN on the one server (spaces or
#               commas): accounts and rooms on each. DOMAIN stays the first:
#               the name of state/<domain>/, of the compose project and of
#               every component; uploads, push, the parts, the guests and
#               the administrator are the first domain's. Kept in
#               compose.env when given, cleared with MORE_DOMAINS= . Where a
#               server has one domain it is refused.
#   ROOMS       what serves the rooms, conference.<domain>: muc (the
#               default), the server's own; or mux, the group rooms'
#               component in their place (it implies MUX=1; the server's
#               own rooms are then not loaded, and mux.<domain> is not
#               used). With MORE_DOMAINS one MUX a domain, each
#               conference.<its domain> with a secret, a store and a
#               container of its own; ROOMS_DOMAINS names the domains that
#               have one (not given: all; the first always), and a domain
#               left out has no rooms' service. Voice and guests are the
#               first domain's MUX's alone. Kept in compose.env when not muc. A change on a
#               deployment there is leaves its rooms behind and is refused
#               once it has started (the file `choices`: what is fixed then,
#               and CONVERTED=1, the operator's word that the data was moved;
#               ROOMS_CONVERTED=1 is the older word, for the rooms alone).
#               ROOMS_BY_JOIN (the part's own, components/mux/env.sh): 1
#               or 0, whether a client makes a room by entering an unused
#               address; 1 for a deployment made new, 0 after a conversion.
#   FEDERATION  on (the default), off, or the domains federation is with
#               (spaces or commas; their subdomains too; the deployment's
#               own names always). XMPP's. Kept in compose.env when not on.
#               What a server cannot do of it is refused. With PUSH_SERVICE=apushd-public
#               it is on. A part that federates in its own protocol (the
#               Matrix gateway, with every homeserver) is refused beside
#               off or a list unless MATRIX_FEDERATION=on says it is meant.
#   CERTS       files (the default) or acme
#   MODE        single (the default) or cluster (docs/cluster.md), kept in compose.env. In a cluster: NODE, this
#               host's private IPv4 address; SEED, the first node's (empty
#               on the first node itself), which this one joins;
#               ERL_DIST_PORT (4370), the distribution's one port, published
#               on NODE alone; UPLOAD_DIR, the uploads' directory every node
#               mounts; ERLANG_COOKIE in secrets.env (made once: copy the
#               state directory to the other hosts). CERTS=acme is refused
#               there; SQL_HOST is needed but on the first node, whose
#               bundled PostgreSQL is then published on NODE. PARTS_HERE
#               1 or 0: whether the parts that run once (MUX, the gateways)
#               run on this host; every host has their settings and secrets.
#               Not given: 1 on the host without SEED, 0 on the others; kept
#               for this NODE alone, so a state directory copied to another
#               host does not take it along. CLUSTER, the private addresses
#               of all the nodes (this host's NODE among them), is where
#               those parts connect, to one that runs; not given: those known
#               here, NODE and SEED among them. (NODES of make dns are the public addresses.)
#   the PostgreSQL   SQL_HOST given: the operator's, which make pg-schema
#               prepares; not given or `postgres`: the bundled one. SQL_PORT
#               5432, SQL_DATABASE and SQL_USER the server's name, SQL_POOL
#               10, SQL_SSL 0 or 1.
#   PUSH_SERVICE  the push service, push.<domain>: apushd (the default);
#               apushd-public, open to the accounts of other servers too
#               (XEP-0357 over federation: docs/push.md); or empty (given so): none
#               here, and the server's stock push for a service elsewhere.
#               Not given: as it is. PUBLIC_PUSH=1 is apushd-public's older
#               name, taken and carried over. PUBLIC_PUSH_DENY lists the server
#               domains apushd-public refuses (spaces or commas; a domain's
#               subdomains too)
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
#                    and, with PUSH_SERVICE=apushd-public, the public path
#     vapid.pem      Web Push, made once
#     register-N.key with PUSH_SERVICE=apushd-public: the keys apushd signs the secrets of
#                    other servers' registrations with (https://ns.another.im/push/register/0),
#                    register-1.key made once; the highest N signs, the
#                    others are still accepted (a rotation: add N+1, remove
#                    the old one 30 days later, make env each time)
#     apns.p8        iOS, put there by hand; needs APNS_KEY_ID, APNS_TEAM_ID, IOS_BUNDLE
#     fcm.json       FCM, copied from FCM_KEY once checked, kept when not given
#   <part>/          what a part that is on keeps (components/<part>/env.sh)
set -eu
: "${DOMAIN:?}" "${IP:?}" "${ENGINE:?}" "${POSTGRES_IMAGE:?}"
here=$(cd "$(dirname "$0")" && pwd)
. "$here/frame.sh"
# DOMAIN names the state directory and compose's project, IP goes into the
# server's settings: both as they must be, before anything is made of them
case $DOMAIN in *[!a-z0-9.-]*|.*|*.|*..*|-*) die "DOMAIN is a domain in small letters (letters, digits, dots and dashes), not '$DOMAIN'" ;; esac
is_ip "$IP" || die "IP is the server's public IPv4 address, not '$IP'"
state=$here/state/$DOMAIN
# the server's image: as given, else as the deployment has it, else the
# Makefile's default (this tree's release tag): a deployment keeps the image
# it names until another is given
# (a 0.1.x state being moved names the other line's image: this tree's then, unless one is given)
[ "${MOVED_FROM_01:-}" != 1 ] || IMAGE=${IMAGE:-${IMAGE_DEFAULT:-}}
[ -n "${IMAGE:-}" ] || ! was_image=$(saved compose.env IMAGE) || [ -z "${IMAGE_DEFAULT:-}" ] || [ "$was_image" = "$IMAGE_DEFAULT" ] ||
    echo "make env: this tree is $IMAGE_DEFAULT, the deployment runs $was_image: make env DOMAIN=$DOMAIN IP=... IMAGE=$IMAGE_DEFAULT and make up DOMAIN=$DOMAIN update it" >&2
IMAGE=$(pick compose.env IMAGE "${IMAGE_DEFAULT:-}")
# apushd's the same way (and with a 0.1.x state being moved, this tree's)
[ "${MOVED_FROM_01:-}" != 1 ] || APUSHD_IMAGE=${APUSHD_IMAGE:-${APUSHD_IMAGE_DEFAULT:-}}
[ -n "${APUSHD_IMAGE:-}" ] || ! n=$(image_note APUSHD_IMAGE "${APUSHD_IMAGE_DEFAULT:-}") || [ -z "$n" ] || echo "make env: apushd: $n" >&2
APUSHD_IMAGE=$(pick compose.env APUSHD_IMAGE "${APUSHD_IMAGE_DEFAULT:-}")
: "${APUSHD_IMAGE:?APUSHD_IMAGE=<apushd's image> is needed}"
: "${IMAGE:?IMAGE=<the server's image> is needed}"

# --- the server
was=$(saved compose.env SERVER || { [ ! -f "$state/compose.env" ] || echo ejabberd; })
SERVER=${SERVER:-${was:-ejabberd}}
[ -f "$here/$SERVER/server" ] ||
    die "SERVER is $(servers | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'), not '$SERVER'"
. "$here/$SERVER/env.sh"
for c in $(components); do [ ! -f "$here/components/$c/env.sh" ] || . "$here/components/$c/env.sh"; done
fixed_server=${was:-$SERVER}     # whose description names the server's own fixed choices
fixed_check SERVER      # the first of what is fixed once started (below, with the rest): another server's checks would speak of other things

# --- CERTS and the parts: as given, else as before, else files and off;
# make passes them empty when not given, so 0 is how a part is turned off
CERTS=$(pick compose.env CERTS files)
case $CERTS in files|acme) ;; *) die "CERTS is files or acme" ;; esac
push_setting say
given= given_off=   # the parts whose switch was given as 1, and as 0
for c in $(components); do
    eval "[ \"\${$(cget "$c" switch):-}\" != 1 ]" || given="$given $c"
    eval "[ \"\${$(cget "$c" switch):-}\" != 0 ]" || given_off="$given_off $c"
done
switches
gone_parts

# --- ROOMS: the server's own rooms (muc), or a part in their place
# (an empty ROOMS= is not given: it must not be a way from a part back to
# the server's own rooms past the fixed choices)
rooms=$(pick compose.env ROOMS muc)
if [ "$rooms" != muc ]; then
    cget "$rooms" rooms_as >/dev/null 2>&1 ||
        die "ROOMS is muc or $(for c in $(components); do ! cget "$c" rooms_as >/dev/null || echo "$c"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'), not '$rooms'"
    has_word "$rooms" $(sget rooms || :) || die "SERVER=$SERVER cannot have $(cget "$rooms" title) as its rooms: $(sget rooms_why || echo "it has its own alone").$(
        f=$(for s in $(servers); do ! has_word "$rooms" $(get "$here/$s/server" rooms || :) || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/')
        [ -z "$f" ] || echo " SERVER=$f can.")"
    ! has_word "$rooms" $given_off ||
        die "ROOMS=$rooms is $(cget "$rooms" title) as the rooms: $(cget "$rooms" switch)=0 beside it cannot be. ROOMS=muc, or leave $(cget "$rooms" switch) out"
    eval "$(cget "$rooms" switch)=1"
fi
# (the rooms that exist are where they were made: ROOMS is fixed once the
# deployment has started, by the file `choices`)

# --- PROTOCOLS, given: the parts follow it
core=$(sget protocol)
known=$core
for c in $(components); do p=$(cget "$c" serves) || continue; has_word "$p" $known || known="$known $p"; done
PROTOCOLS=$(echo ${PROTOCOLS:-} | tr ',' ' ')
if [ -n "$PROTOCOLS" ]; then
    for p in $PROTOCOLS; do
        has_word "$p" $known || die "PROTOCOLS: '$p' is none of $known"
    done
    has_word "$core" $PROTOCOLS ||
        die "PROTOCOLS without $core is not available yet: SERVER=$SERVER is the deployment's server and speaks $core, and every part there is today stands beside it"
    for c in $(components); do
        p=$(cget "$c" serves) || continue
        has_word "$p" $PROTOCOLS || {
            ! has_word "$c" $given ||
                die "$(cget "$c" switch)=1 is the protocol $p, which PROTOCOLS=\"$PROTOCOLS\" leaves out: name $p there, or leave PROTOCOLS out"
            eval "$(cget "$c" switch)="
        }
    done
    for p in $PROTOCOLS; do
        [ "$p" != "$core" ] || continue
        on= first= why=
        for c in $(components); do
            [ "$(cget "$c" serves || :)" = "$p" ] || continue
            if is_on "$c"; then on=$c; break; fi
            u=$(unfit "$c")
            if [ -z "$u" ]; then [ -n "$first" ] || first=$c
            else [ -n "$why" ] || why="$u ($(cget "$c" switch)=1).$(f=$(fits "$c"); [ -z "$f" ] || echo " SERVER=$f can.")"; fi
        done
        [ -n "$on" ] || {
            [ -n "$first" ] || die "PROTOCOLS: $p cannot be had with SERVER=$SERVER: $why"
            eval "$(cget "$first" switch)=1"
        }
    done
fi

# --- MORE_DOMAINS: more domains beside DOMAIN on the one server
more=$(keep compose.env MORE_DOMAINS '' | tr ',' ' ')
more=$(echo $more)     # one space between names
for d in $more; do
    case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*) die "MORE_DOMAINS: '$d' is not a domain" ;; esac
    [ "$d" != "$DOMAIN" ] || die "MORE_DOMAINS are the domains beside DOMAIN: $DOMAIN is DOMAIN itself"
    [ "$(printf '%s\n' $more | grep -cxF "$d")" = 1 ] || die "MORE_DOMAINS names $d twice"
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
        die "ROOMS=$rooms with MORE_DOMAINS: $(cget "$rooms" title) is one service, conference.$DOMAIN, and the other domains would have no rooms. ROOMS=muc, or one domain"
elif [ -n "${ROOMS_DOMAINS:-}" ]; then
    die "ROOMS_DOMAINS is for ROOMS=mux with MORE_DOMAINS: which of the domains have rooms"
fi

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
        # the image: IMAGE_NAME as given, else the deployment's own, else
        # REGISTRY's (image_default=; image_rooms= as the rooms). A part whose
        # image is not released yet (awaits=) has no default: it is taken
        # with an image given, or as the deployment has it, and else refused.
        # (a deployment that keeps another image than this tree would take is told: the newer one may be a security release)
        eval "[ -n \"\${$img:-}\" ]" || ! n=$(image_note "$img" "$(part_image "$c" || :)") || [ -z "$n" ] || echo "make env: $(cget "$c" title): $n" >&2
        eval "[ -n \"\${$img:-}\" ]" || ! v=$(saved compose.env "$img") || eval "$img=\$v"
        eval "[ -n \"\${$img:-}\" ]" || ! w=$(cget "$c" awaits) ||
            die "$sw is not available yet: $w. With an image of your own: $img=..."
        eval "[ -n \"\${$img:-}\" ]" || {
            # (as the rooms' service another default, where its description has one)
            d=$( { [ "$rooms" = "$c" ] && cget "$c" image_rooms; } || cget "$c" image_default) && [ -n "${REGISTRY:-}" ] || die "$sw needs its image: $img="
            eval "$img=\$REGISTRY/\$d"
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

# --- federation (an empty FEDERATION= is not given: it must not open a closed server)
federation=$(pick compose.env FEDERATION on | tr ',' ' ')
federation=$(echo $federation)     # one space between names
case $federation in
    ''|on) federation=on kind=on ;;
    off) kind=off ;;
    *)  kind=list
        for d in $federation; do
            case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*|on|off) die "FEDERATION is on, off or domains, and '$d' is not a domain" ;; esac
        done ;;
esac
can=$(sget federation || echo on)
has_word $kind $can || die "SERVER=$SERVER cannot $([ $kind = off ] && echo "turn federation off" || echo "limit federation to a list of domains"); it has $(
    case $can in on) echo "on alone" ;; "on off") echo "on and off" ;; *) echo "$can" ;; esac).$(
    f=$(for s in $(servers); do ! has_word $kind $(get "$here/$s/server" federation || echo on) || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/')
    [ -z "$f" ] || echo " SERVER=$f can.")"
# a part that federates by itself, in its own protocol
matrix_federation=
for c in $(components); do
    is_on "$c" && cget "$c" federation >/dev/null || continue
    p=$(cget "$c" serves) v=$(echo "$p" | tr a-z A-Z)_FEDERATION
    mf=$(keep compose.env "$v" '')
    case ${mf:-on} in on) ;; *) die "$v is on: $(cget "$c" title) federates with $(cget "$c" peers) or is off ($(cget "$c" switch)=0); it has no list" ;; esac
    [ $kind = on ] || [ "$mf" = on ] ||
        die "FEDERATION=$federation and $(cget "$c" title): it would still federate with $(cget "$c" peers). $(cget "$c" switch)=0 turns it off; $v=on says that is meant"
    [ $kind = on ] || matrix_federation="$matrix_federation $v=on"
done

# --- push (PUSH_SERVICE, frame.sh's push_setting), the uploads' port
is_on apushd || getall "$here/$SERVER/server" knows | grep -q '^APUSHD ' ||
    die "PUSH_SERVICE=$([ $push = none ] || echo $push) does not go with SERVER=$SERVER yet: its push module cannot be turned off without losing registrations"
[ "$public" != 1 ] || [ $kind = on ] ||
    die "PUSH_SERVICE=apushd-public with FEDERATION=$federation: other servers' accounts reach push.$DOMAIN over federation, with any server. PUSH_SERVICE=apushd, or FEDERATION=on"
deny=$(keep compose.env PUBLIC_PUSH_DENY '' | tr ',' ' ')
deny=$(echo $deny)     # one space between names
for d in $deny; do
    case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*) die "PUBLIC_PUSH_DENY: '$d' is not a domain" ;; esac
done
# the upload listener's port on the host's loopback, for the TLS proxy
# that is https://upload.<domain>/ (compose.yaml)
upload_port=$(keep compose.env UPLOAD_PORT 5445)
case $upload_port in ''|0*|*[!0-9]*) die "UPLOAD_PORT is a port, not '$upload_port'" ;; esac
[ "$upload_port" -le 65535 ] || die "UPLOAD_PORT is a port, not '$upload_port'"
if [ "$public" = 1 ] && ls "$state/apushd"/register-*.key >/dev/null 2>&1; then
    ls "$state/apushd" | grep -q '^register-[1-9][0-9]*\.key$' ||
        die "$state/apushd has register-*.key files and none named register-<number>.key"
fi
if [ -n "${FCM_KEY:-}" ]; then
    [ -f "$FCM_KEY" ] && [ -r "$FCM_KEY" ] || die "FCM_KEY=$FCM_KEY: no such readable file"
    for want in '"type"[[:space:]]*:[[:space:]]*"service_account"' '"project_id"[[:space:]]*:' \
                '"client_email"[[:space:]]*:' '"private_key"[[:space:]]*:[[:space:]]*"-----BEGIN'; do
        grep -q "$want" "$FCM_KEY" || die "FCM_KEY=$FCM_KEY is not a Firebase service account's key" \
            "(a JSON file with \"type\": \"service_account\", project_id, client_email and private_key)"
    done
fi
if is_on apushd && [ -f "$state/apushd/apns.p8" ]; then
    : "${APNS_KEY_ID:?apushd/apns.p8 is there: APNS_KEY_ID is needed}" "${APNS_TEAM_ID:?and APNS_TEAM_ID}" "${IOS_BUNDLE:?and IOS_BUNDLE}"
fi
# --- the parts' own settings
for c in $(components); do ! is_on "$c" || hook "${c}_check"; done

# --- the PostgreSQL: SQL_HOST given, the operator's; not given (as before)
# or `postgres`, the bundled one, the compose service of that name
sql_host=$(pick settings.env SQL_HOST postgres)
sql_port=$(pick settings.env SQL_PORT 5432)
sql_db=$(pick settings.env SQL_DATABASE $SERVER)
sql_user=$(pick settings.env SQL_USER $SERVER)
sql_pool=$(pick settings.env SQL_POOL 10)
sql_ssl=$(keep compose.env SQL_SSL 0)
case $sql_host in *[!A-Za-z0-9.:_-]*|'') die "SQL_HOST is a host name or address, not '$sql_host'" ;; esac
case $sql_port in 0*|*[!0-9]*) die "SQL_PORT is a port, not '$sql_port'" ;; esac
[ "$sql_port" -le 65535 ] || die "SQL_PORT is a port, not '$sql_port'"
case $sql_pool in 0*|*[!0-9]*) die "SQL_POOL is a number of connections, not '$sql_pool'" ;; esac
for v in "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user"; do
    case ${v#*=} in [A-Za-z_]*) ;; *) die "${v%%=*} is a name (letters, digits, _), not '${v#*=}'" ;; esac
    case ${v#*=} in *[!A-Za-z0-9_]*) die "${v%%=*} is a name (letters, digits, _), not '${v#*=}'" ;; esac
done
case $sql_ssl in 0) sql_ssl_macro=false ;; 1) sql_ssl_macro=true ;; *) die "SQL_SSL is 0 or 1, not '$sql_ssl'" ;; esac
# a macro is YAML: a password of these characters, and not a number, is a string
case ${SQL_PASSWORD:-} in
    '') ;;
    *[!A-Za-z0-9._~-]*|[0-9.-]*) die "SQL_PASSWORD: letters, digits and . _ ~ -, starting with a letter (ejabberd reads it as YAML)" ;;
esac
pg_bundled=; [ "$sql_host" != postgres ] || pg_bundled=1

# the server's descriptors (its compose file's ulimit)
nofile=$(keep compose.env NOFILE 524288)
case $nofile in ''|0*|*[!0-9]*) die "NOFILE is a number of descriptors, not '$nofile'" ;; esac
# single or cluster
mode=$(keep compose.env MODE single)
case $mode in
    single) node= seed= dist_port= upload_dir= ;;
    cluster)
        node=$(keep compose.env NODE '') seed=$(keep compose.env SEED '')
        dist_port=$(keep compose.env ERL_DIST_PORT 4370) upload_dir=$(keep compose.env UPLOAD_DIR '')
        is_ip "$node" || die "MODE=cluster: NODE is this host's private IPv4 address, not '$node'"
        [ -z "$seed" ] || is_ip "$seed" || die "SEED is the first node's private IPv4 address, not '$seed'"
        [ "$seed" != "$node" ] || seed=
        case $dist_port in ''|0*|*[!0-9]*) die "ERL_DIST_PORT is a port, not '$dist_port'" ;; esac
        [ "$CERTS" != acme ] || die "MODE=cluster takes CERTS=files: ejabberd's ACME answers on one node only (docs/cluster.md)"
        case $upload_dir in /*) ;; *) die "MODE=cluster: UPLOAD_DIR is the absolute path of the uploads' directory all nodes share, not '$upload_dir'" ;; esac
        [ -d "$upload_dir" ] || die "UPLOAD_DIR=$upload_dir: no such directory"
        [ -z "$pg_bundled" ] || [ -z "$seed" ] ||
            die "MODE=cluster: SQL_HOST is the PostgreSQL the nodes share (the first node's NODE when it runs the bundled one)"
        # a state made for another host (the first one's, copied) and no
        # SEED: this host would join nothing and be a second first node, a
        # second server on the one database with a MUX and gateways of its own
        ! was_node=$(saved compose.env NODE) || [ "$was_node" = "$node" ] || [ -n "$seed" ] || [ "${CONVERTED:-}" = 1 ] ||
            die "NODE=$node is another host than the one this state was made for ($was_node), and no SEED: a host made from the first one's copied state joins it with SEED=$was_node (docs/cluster.md); without it there would be two servers on one database. If it is this same host and its address changed: make down, empty its \`database\` volume (it names the old address; NOT \`postgres\`, which holds the accounts and the messages), then CONVERTED=1 with this make env; docs/cluster.md has the steps for the other hosts, and for a PostgreSQL of your own"
        ;;
    *) die "MODE is single or cluster, not '$mode'" ;;
esac
# where the parts that run once run
parts_here=1
if [ "$mode" = cluster ]; then
    [ -z "$seed" ] || parts_here=0
    parts_here=$(printenv PARTS_HERE || { [ "$(saved compose.env NODE)" = "$node" ] && saved compose.env PARTS_HERE; } || echo $parts_here)
    case $parts_here in 0|1) ;; *) die "PARTS_HERE is 0 or 1, not '$parts_here'" ;; esac
    # (the further domains' instances are not built for it: they connect to this host's node alone)
    [ "$rooms" = muc ] || for d in $more; do ! has_rooms "$d" ||
        die "MODE=cluster with ROOMS=$rooms and rooms on more domains ($d) is not built yet: ROOMS_DOMAINS=$DOMAIN gives the first domain rooms alone, or ROOMS=muc"; done
    # given: as it is; else what is kept (a copied state's too), this node and its seed added
    cluster=$(echo ${CLUSTER:-} | tr ',' ' ')
    [ -n "$cluster" ] || for n in $(saved compose.env CLUSTER) $node $seed; do has_word "$n" $cluster || cluster="$cluster $n"; done
    cluster=$(echo $cluster)
    for n in $cluster; do is_ip "$n" || die "CLUSTER is the private IPv4 addresses of all the nodes, and '$n' is none"; done
    has_word "$node" $cluster || die "CLUSTER=\"$cluster\" leaves out this host's NODE, $node"
else
    [ -z "${CLUSTER:-}" ] || die "CLUSTER is for MODE=cluster: the private addresses of its nodes"
    [ -z "${PARTS_HERE:-}" ] || die "PARTS_HERE is for MODE=cluster: one server alone runs its parts itself"
fi
# elsewhere PART: it runs once, and on another host of the cluster
elsewhere() { [ "$parts_here" = 0 ] && cget "$1" secret >/dev/null; }

# registration, the uploads' and the ACME directory's addresses: the servers' common settings
anon_pow=$(pick settings.env ANONYMOUS_POW auto)
pow=$(pick settings.env POW_DIFFICULTY 6) reg=$(pick settings.env REGISTRATION_TIMEOUT 600)
upload_url=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/$(sget upload_path || echo files)/")
acme_url=$(pick settings.env ACME_URL https://acme-v02.api.letsencrypt.org/directory)
case $anon_pow in auto|0|[1-9]|[1-9][0-9]) ;; *) die "ANONYMOUS_POW is auto or a number of hex digits, not '$anon_pow'" ;; esac

# --- the quotas an account has unless it was given its own (quota.sh)
# quota_bytes NAME VALUE LEAST: the size in bytes, or `unlimited`
quota_bytes() {
    [ "$2" != unlimited ] || { echo unlimited; return; }
    echo "$2" | grep -qxE '0|[1-9][0-9]{0,15}|[1-9][0-9]{0,5}[KMGT]' || die "$1 is a size such as 500M or 5G, or unlimited, not '$2'"
    case $2 in *K) b=$((${2%K} << 10)) ;; *M) b=$((${2%M} << 20)) ;; *G) b=$((${2%G} << 30)) ;; *T) b=$((${2%T} << 40)) ;; *) b=$2 ;; esac
    [ "$b" -ge "$3" ] || die "$1 is 1M or more, not '$2': the oldest messages past it are deleted"
    echo "$b"
}
upload_quota=$(quota_bytes UPLOAD_QUOTA "$(pick settings.env UPLOAD_QUOTA 1G)" 0) || exit 1
message_quota=$(quota_bytes MESSAGE_QUOTA "$(pick settings.env MESSAGE_QUOTA 128M)" 1048576) || exit 1
was_quota=$(saved settings.env MESSAGE_QUOTA || echo 134217728)
[ ! -f "$state/settings.env" ] || [ "$message_quota" = unlimited ] ||
    { [ "$was_quota" != unlimited ] && [ "$message_quota" -ge "$was_quota" ]; } ||
    echo "make env: MESSAGE_QUOTA is lower than it was: within an hour of make up every account past it LOSES its oldest messages, for good" >&2
# whether people may delete files they uploaded (each server writes 0 its own way, and nothing for 1, its default)
upload_delete=$(pick settings.env UPLOAD_DELETE 1)
case $upload_delete in 0|1) ;; false) upload_delete=0 ;; *) die "UPLOAD_DELETE is 0 or 1, not '$upload_delete'" ;; esac
# quota_lines [PREFIX]: the server's lines for them, for each that is not the default its configuration has
quota_lines() {
    [ "$upload_quota" = 1073741824 ] || echo "${1:-}UPLOAD_QUOTA=$upload_quota"
    [ "$message_quota" = 134217728 ] || echo "${1:-}MESSAGE_QUOTA=$message_quota"
}

# ====== everything is checked: from here on, the files ======
# --- what is fixed once the deployment has started (the file `choices`, and
# fixed= in the server's and the parts' descriptions): refused here, when
# every choice has been found sound and before anything is written. A
# deployment made now is marked as not started, and make up takes the mark
# away; one without the mark, as every one made before there was a mark,
# has started.
fixed_check
[ -f "$state/compose.env" ] || fresh=1
mkdir -p "$state/certs" "$state/apushd"
[ -z "${fresh:-}" ] || : > "$state/unstarted"
chmod 0700 "$state"   # no other user of the host reads certs/ (the containers see their mounts alone)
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
# the database, and runs ejabberd/sql/init.sh (compose.postgres.yaml)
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
    [ "$CERTS" != acme ] || with compose_acme
    for c in $(components); do
        is_on "$c" || { ! f=$(cget "$c" without) || files=$files:$f; continue; }
        ! elsewhere "$c" && ! cget "$c" without >/dev/null || continue
        # in a cluster a file of its own: outside the node's namespace, to any node
        if [ "$mode" = cluster ] && f=$(cget "$c" "compose_${SERVER}_cluster"); then files=$files:$f nodes_for="$nodes_for $c"
        else files=$files:$(cget "$c" "compose_$SERVER"); fi
        [ "$CERTS" != acme ] || ! f=$(cget "$c" "compose_${SERVER}_acme") || files=$files:$f
        # and those the part makes itself (its hook <part>_files: a name a line)
        for f in $(hook "${c}_files"); do files=$files:$f; done
    done
    [ -z "$nodes_for" ] || files=$files:state/$DOMAIN/compose.nodes.yaml
    for f in $(hook "${SERVER}_more_files"); do files=$files:$f; done
fi
{
    echo "# make env: compose's variables for this deployment (rewritten by every make env)"
    echo "COMPOSE_PROJECT_NAME=anotherim-$(echo "$DOMAIN" | tr . -)"
    echo "COMPOSE_FILE=$files"
    echo "DOMAIN=$DOMAIN"
    echo "SERVER=$SERVER"
    hook "${SERVER}_compose"
    echo "CERTS=$CERTS"
    echo "IMAGE=$IMAGE"
    echo "APUSHD_IMAGE=$APUSHD_IMAGE"
    [ -z "$pg_bundled" ] || echo "POSTGRES_IMAGE=$POSTGRES_IMAGE"
    echo "SQL_SSL=$sql_ssl"
    echo "NOFILE=$nofile"
    echo "MODE=$mode"
    if [ "$mode" = cluster ]; then
        echo "NODE=$node"
        echo "SEED=$seed"
        echo "ERL_DIST_PORT=$dist_port"
        echo "UPLOAD_DIR=$upload_dir"
        echo "PARTS_HERE=$parts_here"
        echo "CLUSTER=$cluster"
        away=$(for c in $(components); do ! is_on "$c" || ! elsewhere "$c" || echo "$c"; done | xargs)
        [ -z "$away" ] || echo "PARTS_ELSEWHERE=$away"
    fi
    echo "UPLOAD_PORT=$upload_port"
    for c in $(components); do
        is_on "$c" || continue
        ! img=$(cget "$c" image) || eval "echo \"$img=\$$img\""
        hook "${c}_compose"
    done
    [ -z "$push_line" ] || echo "$push_line"
    [ -z "$deny" ] || echo "PUBLIC_PUSH_DENY=$deny"
    [ $kind = on ] || echo "FEDERATION=$federation"
    for v in $matrix_federation; do echo "$v"; done
    [ "$rooms" = muc ] || echo "ROOMS=$rooms"
    [ -z "$more" ] || echo "MORE_DOMAINS=$more"
    [ -z "$rooms_domains" ] || echo "ROOMS_DOMAINS=$rooms_domains"
} > "$state/compose.env.tmp"
mv "$state/compose.env.tmp" "$state/compose.env"
# the parts that run once connect to `nodes`: every node's address, for one that runs
if [ -n "${nodes_for:-}" ]; then
    { echo "# make env: the cluster's nodes (CLUSTER), for the parts that run here (rewritten by every make env)"
      echo "services:"
      for c in $nodes_for; do echo "  $c:"; echo "    extra_hosts:"; for n in $cluster; do echo "      - \"nodes:$n\""; done; done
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
if [ -n "${FCM_KEY:-}" ]; then
    (umask 077; cp "$FCM_KEY" "$dir/fcm.json.tmp") && mv "$dir/fcm.json.tmp" "$dir/fcm.json"
fi
[ -f "$dir/vapid.pem" ] ||
    (umask 077; openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$dir/vapid.pem")
if [ "$public" = 1 ]; then
    ls "$dir"/register-*.key >/dev/null 2>&1 ||
        (umask 077; head -c 32 /dev/urandom | base64 > "$dir/register-1.key")
    keys=$(ls "$dir" | sed -n 's/^register-\([1-9][0-9]*\)\.key$/\1/p' | sort -n)
    signer=$(echo "$keys" | tail -1)
fi
apple() {   # apple NAME TOPIC PUSHTYPE ENVIRONMENT
    printf ',\n    "%s": {"type": "apple", "apns": {"auth": {"type": "token", "keyFilePath": "/etc/apushd/apns.p8", "keyId": "%s", "teamId": "%s"}, "topic": "%s", "pushType": "%s", "environment": "%s"}}' \
        "$1" "$APNS_KEY_ID" "$APNS_TEAM_ID" "$2" "$3" "$4"
}
(umask 077; {
    printf '{\n  "component": {"componentHostname": "push.%s", "componentKey": "%s",\n' "$DOMAIN" "$secret"
    printf '                "serverHostname": "%s", "serverPort": 5347},\n' "$SERVER"
    printf '  "pushModules": {\n'
    printf '    "anotherimWeb": {"type": "webpush", "webpush": {"vapidPrivateKeyPath": "/etc/apushd/vapid.pem", "subject": "mailto:admin@%s"}}' "$DOMAIN"
    if [ -f "$dir/apns.p8" ]; then
        apple anotherimIOSprod "$IOS_BUNDLE" alert production
        apple anotherimIOSdev "$IOS_BUNDLE" alert sandbox
        apple anotherimIOSVoipprod "$IOS_BUNDLE.voip" voip production
        apple anotherimIOSVoipdev "$IOS_BUNDLE.voip" voip sandbox
    fi
    if [ -f "$dir/fcm.json" ]; then
        printf ',\n    "anotherimAndroid": {"type": "google", "fcm": {"fcmSecretPath": "/etc/apushd/fcm.json"}}'
    fi
    printf '\n  }'
    if [ "$public" = 1 ]; then
        # the highest N of register-N.key signs, the others are still accepted
        printf ',\n  "public": {"enabled": true, "secretKeyId": "%s", "secretKeyPath": "/etc/apushd/register-%s.key",\n' "$signer" "$signer"
        printf '             "oldSecretKeys": {%s},\n' "$(for n in $keys; do [ "$n" = "$signer" ] ||
            printf '"%s": "/etc/apushd/register-%s.key"\n' "$n" "$n"; done | paste -sd, - | sed 's/,/, /g')"
        printf '             "deniedDomains": [%s]}' "$(for d in $deny; do printf '"%s"\n' "$d"; done | paste -sd, - | sed 's/,/, /g')"
    fi
    printf '\n}\n'
} > "$dir/settings.json.tmp")
mv "$dir/settings.json.tmp" "$dir/settings.json"
to_group "$dir"
services="Web Push"
[ -f "$dir/apns.p8" ] && services="$services, iOS ($IOS_BUNDLE)"
[ -f "$dir/fcm.json" ] && services="$services, FCM"
[ "$public" = 1 ] && services="$services; other servers' accounts by key $signer${deny:+, refusing $deny}"
echo "make env: push: $(push_words): $services" >&2
else
    echo "make env: push: $(push_words) (apushd's keys stay)" >&2
fi

# --- what each part that is on keeps of its own
for c in $(components); do ! is_on "$c" || hook "${c}_write"; done

# --- what was chosen, in a line or two (make show DOMAIN=... says it all)
if [ -n "$more" ]; then
    echo "make env: domains: $DOMAIN, and beside it $(echo $more | sed 's/ /, /g'): accounts$([ "$rooms" != muc ] || echo " and rooms (conference.<each>)") on each; uploads at ${upload_url} for $DOMAIN and at ${upload_url}<domain>/ for each other one, on the one name; push (push.$DOMAIN) is the first domain's for all; the administrator is admin@$DOMAIN alone" >&2
    for c in $(components); do
        ! is_on "$c" || [ "$(cget "$c" domains || echo one)" != one ] || [ "$rooms" = "$c" ] ||
            echo "make env: $(said "$c") serves $DOMAIN alone$(n=$(cget "$c" domains_note) && echo ": $n")" >&2
    done
fi
[ "$rooms" = muc ] ||
    echo "make env: rooms: $(cget "$rooms" title) is conference.$DOMAIN$(for d in $more; do ! has_rooms "$d" || printf ', and one of its own is conference.%s' "$d"; done), and the server's own rooms are not loaded.$(for d in $more; do has_rooms "$d" || printf ' %s has no rooms of its own: its accounts make theirs on conference.%s.' "$d" "$DOMAIN"; done) $(cget "$rooms" rooms_note || :)$([ "$mode" != cluster ] || echo " In a cluster every room is on this one service.")" >&2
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
    once=$(for c in $(components); do ! is_on "$c" || ! cget "$c" secret >/dev/null || cget "$c" switch; done | paste -sd, - | sed 's/,/, /g')
    if [ -n "$once" ] && [ "$parts_here" = 1 ]; then echo "make env: $once: run on this host ($node), and on no other of the cluster (PARTS_HERE=0 there, which SEED= gives); they connect to one of $cluster$([ "$cluster" != "$node" ] || echo ", this node alone: CLUSTER=\"$node ...\" names the others too")" >&2
    elif [ -n "$once" ]; then echo "make env: $once: not run on this host, which has their settings alone; they run on one host of the cluster (PARTS_HERE=1 moves them here, once that one has PARTS_HERE=0)" >&2; fi
fi
