# frame.sh: what env.sh, dns.sh and show.sh share, read by each after `here`
# (this directory), DOMAIN and `state` (state/<domain>) are set. It knows no
# server and no part by name: those are described by files, which it reads.
#
#   <server>/server               a server: key=value lines
#   <server>/env.sh               its hooks for make env
#   components/<name>/component   a part: key=value lines
#   components/<name>/env.sh      its hooks for make env (optional)
#   components/<name>/dns.sh      its hook for make dns (optional)
#
# docs/components.md describes the keys and the hooks. A description is
# read, never run: a line is KEY=VALUE, a # line a comment; a key may come
# more than once (port=, name=).

die() { echo "${0##*/}: $*" >&2; exit 1; }
[ "${0##*/}" != env.sh ] || die() { echo "make env: $*" >&2; exit 1; }

saved() {   # saved FILE NAME: NAME's (or EJABBERD_MACRO_NAME's) value in state/<domain>/FILE
    grep -q "^\(EJABBERD_MACRO_\)\{0,1\}$2=" "$state/$1" 2>/dev/null &&
        sed -n "s/^\(EJABBERD_MACRO_\)\{0,1\}$2=//p" "$state/$1"
}
keep() {    # keep FILE NAME DEFAULT: the environment's (empty too), else saved, else DEFAULT
    printenv "$2" || saved "$1" "$2" || echo "$3"
}
pick() {    # pick FILE NAME DEFAULT: as keep, but an empty NAME is not given
    eval "[ -z \"\${$2:-}\" ]" || { eval "echo \"\$$2\""; return; }
    saved "$1" "$2" || echo "$3"
}

# before_202612: what is wrong with a state directory that a release before
# 202612.1 wrote, nothing for any other. This tree does not take one on: the
# 0.1 line kept its accounts in mnesia, and up to 20261225.1 the parts looked
# for the server on the loopback (and some settings had other names).
before_202612() {
    if grep -q '^EJABBERD_MACRO_AUTH_METHOD=.*mnesia' "$state/settings.env" 2>/dev/null; then
        echo "$state is a deployment of the 0.1 line, whose accounts are in mnesia. Go to 202612.1 first, by that release's page docs/move-from-0.1.md, or keep it on its own line, with IMAGE=<name>:0.1 and that line's tree, where it goes on working"
    elif grep -q '"serverHostname": "127.0.0.1"' "$state/apushd/settings.json" 2>/dev/null || saved compose.env PUBLIC_PUSH >/dev/null; then
        echo "$state was written by a release before 202612.1 (20261225.0 or .1). Go to 202612.1 first: that tag's tree, its make env and make up, as its docs/update-backup.md says"
    fi
}

# --- what is fixed once a deployment has started (the file `choices`)
# started: the deployment is there and has been started. make env marks a
# new one and make up takes the mark away; one started with compose by hand
# keeps the mark, so a container that compose runs from its compose.env
# says the same (compose's own label; an engine that cannot be asked, or a
# compose without the label, leaves it to the mark).
started() {
    [ -f "$state/compose.env" ] || return 1
    [ -f "$state/unstarted" ] || return 0
    [ -n "${ENGINE:-}" ] && [ -n "$("$ENGINE" ps -q --filter "label=com.docker.compose.project.environment_file=$state/compose.env" 2>/dev/null)" ]
}
fixed_lines() { # every fixed= line: the frame's, the server's, the parts'
    getall "$here/choices" fixed
    [ -z "${fixed_server:-${SERVER:-}}" ] || getall "$here/${fixed_server:-$SERVER}/server" fixed
    for _c in $(components); do getall "$here/components/$_c/component" fixed; done
}
fixed_was() {   # fixed_was NAME FILE DEFAULT: what the deployment has
    saved "$2" "$1" || case $3 in
        -) ;;
        @SERVER) echo "${fixed_server:-$SERVER}" ;;
        @DOMAINS) echo "$DOMAIN $(saved compose.env MORE_DOMAINS || :)" ;;
        *) echo "$3" ;;
    esac
}
# fixed_check [NAME]: a fixed choice (NAME alone) given another value on a started deployment
# is refused, before anything is written; CONVERTED=1 says the data was moved
# (a cluster's other host, made from the first one's copied state: NODE is
# another, and its database is the first's, by address and not `postgres`)
# Only that: the state keeps the bundled database and the first host's NODE,
# and the database given is that address. Another NODE beside another
# database is still a change of where the data lies.
other_node() {
    [ -n "${NODE:-}" ] && _n=$(saved compose.env NODE) && [ "$_n" != "$NODE" ] &&
        [ "$(saved settings.env SQL_HOST || echo postgres)" = postgres ] && [ "${SQL_HOST:-}" = "$_n" ]
}
fixed_check() {
    started || return 0
    [ "${CONVERTED:-}" != 1 ] || return 0
    fixed_lines | while read -r _name _file _how _def _text; do
        [ "$_file" != - ] || continue
        [ -z "${1:-}" ] || [ "$_name" = "$1" ] || continue
        [ "$_name" != SQL_HOST ] || ! other_node || continue
        _was=$(fixed_was "$_name" "$_file" "$_def")
        _what=${_text%% | *} _proc=${_text#* | }
        case $_how in
            list)
                _new=$(printenv "$_name") || continue
                _new=$(echo $_new | tr ',' ' ') _gone=
                for _w in $(echo $_was | tr ',' ' '); do has_word "$_w" $_new || _gone="$_gone $_w"; done
                [ -n "$_gone" ] || continue
                _gone=$(echo $_gone | sed 's/ /, /g')
                die "$_name is fixed once a deployment has started: this one has $_name=\"$_was\", and with $_gone taken out $(printf "$_what" "$_gone"). The procedure: $_proc. Nothing was written. If you have moved the data yourself, say so once: make env ... $_name=\"$_new\" CONVERTED=1. If it was started only to try and holds nothing to keep, not that word but a new start (docs/install.md: its volumes and state directory go, and everything with them)" ;;
            *)
                eval "_new=\${$_name:-}"
                [ -n "$_new" ] && [ "$_new" != "$_was" ] || continue
                die "$_name is fixed once a deployment has started: this one has $_name=${_was:-(none)}, and with $_name=$_new $_what. The procedure: $_proc. Nothing was written. If you have moved the data yourself, say so once: make env ... $_name=$_new CONVERTED=1. If it was started only to try and holds nothing to keep, not that word but a new start (docs/install.md: its volumes and state directory go, and everything with them)" ;;
        esac
    done || exit 1
}

# --- an image the deployment names that is not the one this tree would take
image_note() {  # image_note NAME DEFAULT: the line, when compose.env's NAME is another than DEFAULT
    _r=$(saved compose.env "$1") && [ -n "$2" ] && [ "$_r" != "$2" ] || return 0
    echo "the deployment runs $_r, this tree would take $2: make env DOMAIN=$DOMAIN IP=... $1=$2 and make up DOMAIN=$DOMAIN update it"
}
part_image() {  # part_image NAME: the image this tree would take for the part; nothing where it has no default
    _d=$(cget "$1" image_default) || return 1
    # a whole name, with its registry: somebody else's image; else one of REGISTRY's
    case $_d in *.*/*) echo "$_d"; return ;; esac
    [ -n "${REGISTRY:-}" ] && echo "$REGISTRY/$_d"
}

is_ip() {   # is_ip WORD: an IPv4 address
    echo "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
    for _o in $(echo "$1" | tr . ' '); do [ "$_o" -le 255 ] || return 1; done
}

# --- descriptions
get() {     # get FILE KEY: KEY's value in a description (the first); fails when it has none
    sed -n "s/^$2=//p" "$1" 2>/dev/null | grep -m1 .
}
getall() {  # getall FILE KEY: every value of KEY, a line each
    sed -n "s/^$2=//p" "$1" 2>/dev/null
}
sget() { get "$here/$SERVER/server" "$1"; }                 # the server's
cget() { get "$here/components/$1/component" "$2"; }        # a part's
servers() { # the servers there are
    for f in "$here"/*/server; do [ -f "$f" ] || continue; f=${f%/server}; echo "${f##*/}"; done
}
components() {  # the parts there are, in their order
    for f in "$here"/components/*/component; do
        [ -f "$f" ] || continue
        n=${f%/component}; echo "$(get "$f" order || echo 50) ${n##*/}"
    done | sort -n | sed 's/^[0-9]* //'
}
has_word() {    # has_word WORD LIST...
    _w=$1; shift
    case " $* " in *" $_w "*) return 0 ;; esac
    return 1
}
hook() {    # hook FUNCTION ARGS...: run it when there is one
    _f=$1; shift
    ! command -v "$_f" >/dev/null 2>&1 || "$_f" "$@"
}

# --- which parts are on
# was_on NAME: the deployment has the part, by compose.env's COMPOSE_FILE
# naming one of its overlays (how a part has always been kept); in a
# cluster PARTS_ELSEWHERE names those that run on another host
was_on() {
    ! has_word "$1" $(saved compose.env PARTS_ELSEWHERE || :) || return 0
    _files=:$(saved compose.env COMPOSE_FILE || :):
    # one that is on unless it was turned off (default=1): the file that leaves it out
    if [ "$(cget "$1" default || :)" = 1 ]; then
        case $_files in *":$(cget "$1" without):"*) return 1 ;; *) return 0 ;; esac
    fi
    for _o in $(sed -n 's/^compose_[a-z0-9_]*=//p' "$here/components/$1/component"); do
        case $_files in *":$_o:"*) return 0 ;; esac
    done
    return 1
}
# said NAME: how the operator asks for the part: PART=1, or what said= in its description says
said() { cget "$1" said || echo "$(cget "$1" switch)=1"; }
# --- push.<domain>, one setting: PUSH_SERVICE is apushd (the default), fpush
# or nothing (given empty; `none` and `off` are the same). It is for this server's
# own accounts: push.<domain> is closed to other servers. push_setting sets $push
# to that word (none for nothing), $push_line to what compose.env keeps of it, no
# line where nothing was ever chosen, and the inner switches of the two parts
# behind it, APUSHD and FPUSH, which nobody gives.
push_gone="PUSH_SERVICE=apushd-public is gone: phones with accounts on other servers get no push from here any more. apushd can still do it on its own: https://dev.another.im/another-im/apushd#other-servers. Say PUSH_SERVICE=apushd to go on"
push_setting() {
    [ -z "${APUSHD:-}${FPUSH:-}" ] || die "APUSHD and FPUSH are no settings: PUSH_SERVICE is apushd, fpush or empty (none)"
    push_line=
    if push=$(printenv PUSH_SERVICE) || push=$(saved compose.env PUSH_SERVICE); then push_line="PUSH_SERVICE=$push"
    else push=apushd; fi
    case $push in
        apushd) APUSHD=1 FPUSH=0 ;;
        apushd-public) die "$push_gone" ;;
        fpush) APUSHD=0 FPUSH=1 ;;
        ''|none|off) push=none push_line=PUSH_SERVICE= APUSHD=0 FPUSH=0 ;;
        *) die "PUSH_SERVICE is apushd, fpush or empty (none), not '$push'" ;;
    esac
}
push_words() {  # what $push is, in words
    case $push in
        apushd) echo "our own apushd, for this server's accounts" ;;
        fpush) echo "fpush, Monal's push service, for an app of your own" ;;
        none) echo "none here; $SERVER's stock push serves whatever push service a client names elsewhere" ;;
    esac
}
is_on() {   # is_on NAME: its switch is 1 (after switches)
    eval "[ -n \"\${$(cget "$1" switch):-}\" ]"
}
# withdrawn NAME: the part is withdrawn and nothing lets it through; prints the reason
withdrawn() {
    _r=$(cget "$1" withdrawn) && ! { _u=$(cget "$1" unless) && eval "[ \"\${$_u:-}\" = 1 ]"; } && echo "$_r"
}
# switches: every part's switch (TACKYGRAM, MUX, ...) becomes 1 or empty: as
# given (1 or 0), else as the deployment has it, else off. A part that is
# withdrawn (withdrawn=REASON in its description) is refused when asked
# for, and a deployment that has it loses it at this make env and is told
# so (what it kept stays), unless the variable its unless= names is 1.
switches() {
    for _c in $(components); do
        _sw=$(cget "$_c" switch) || die "components/$_c/component has no switch="
        eval "_v=\${$_sw:-}"
        case $_v in
            1) ;;
            0) _v= ;;
            '') ! was_on "$_c" || _v=had ;;
            *) die "$_sw is 0 or 1, not '$_v'" ;;
        esac
        if [ -n "$_v" ] && _why=$(cget "$_c" withdrawn) &&
            ! { _u=$(cget "$_c" unless) && eval "[ \"\${$_u:-}\" = 1 ]"; }; then
            [ "$_v" = had ] || die "$_sw=1: $_why"
            echo "${0##*/}: $_why: this deployment goes on without it, what it kept (its keys, its data) stays" >&2
            _v=
        fi
        [ "$_v" != had ] || _v=1
        eval "$_sw=\$_v"
    done
}
protocols() {   # in $(...): the protocols the deployment speaks: the server's, then those its parts serve
    p=$(sget protocol)
    for c in $(components); do
        is_on "$c" && s=$(cget "$c" serves) || continue
        has_word "$s" $p || p="$p $s"
    done
    echo "$p"
}

# gone_parts [write]: the parts this tree had once (gone= in the file
# `choices`) that the deployment still has, or that make env is asked for:
# a sentence each, and no error, so that an update goes on. With `write`
# their lines go out of compose.env, where compose would stop at a file
# that is not there, and settings.env (make env writes both anew anyway).
# What the part kept (secrets.env, the database) is never touched.
gone_parts() {
    getall "$here/choices" gone | while read -r _sw _file _text; do
        case :$(saved compose.env COMPOSE_FILE || :): in
            *":$_file:"*) ;;
            *) saved settings.env "$_sw" >/dev/null || eval "[ \"\${$_sw:-0}\" != 0 ]" || continue ;;
        esac
        echo "${_who:-make env}: $_text" >&2
        [ "${1:-}" = write ] || continue
        sed "/^COMPOSE_FILE=/{s|:$_file:|:|;s|:$_file\$||;s|:state/[^:]*/compose.logs.yaml||;}" "$state/compose.env" > "$state/compose.env.tmp"
        sed "/^$_sw=/d" "$state/settings.env" > "$state/settings.env.tmp"
        mv "$state/compose.env.tmp" "$state/compose.env"
        mv "$state/settings.env.tmp" "$state/settings.env"
    done
}

# --- what a part needs of the server
need_words() {  # a `needs` word in plain words
    case $1 in
        component) echo "a component port (XEP-0114)" ;;
        privilege) echo "privileged access (XEP-0356)" ;;
        anonymous) echo "anonymous logins" ;;
        *) echo "$1" ;;
    esac
}
# unfit NAME [SERVER]: why the part does not go with the server; prints
# nothing when it does. (These three run in $(...): their variables are their own.)
unfit() {
    s=${2:-$SERVER} f=$here/components/$1/component srv=$here/${2:-$SERVER}/server
    if r=$(get "$f" planned); then echo "not available yet: $r"; return; fi
    if r=$(get "$f" withdrawn) && ! { u=$(get "$f" unless) && eval "[ \"\${$u:-}\" = 1 ]"; }; then
        echo "$r"; return
    fi
    if only=$(get "$f" servers) && ! has_word "$s" $only; then
        echo "$(get "$f" servers_why || echo "it goes with $only alone")"; return
    fi
    for n in $(get "$f" needs || :); do
        has_word "$n" $(get "$srv" has || :) || { echo "$(get "$f" title) needs $(need_words "$n"), which $s has not"; return; }
    done
    get "$f" "compose_$s" >/dev/null || get "$f" without >/dev/null || { get "$f" "no_$s" || echo "there is no compose file for it with $s yet"; return; }
    # an image that is not released yet, and none given or kept
    if r=$(get "$f" awaits) && i=$(get "$f" image); then
        eval "[ -n \"\${$i:-}\" ]" || saved compose.env "$i" >/dev/null || echo "not available yet: $r"
    fi
}
fits() {    # fits NAME: the servers the part goes with, "A, B"
    for s in $(servers); do [ -n "$(unfit "$1" "$s")" ] || echo "$s"; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/'
}

# --- what serves the rooms
# $rooms is muc, the server's own service (conference.<domain>), or the name
# of a part whose description has rooms_as=LABEL (mux: conference): that part
# is then the rooms' service under that label, and the server's own is not
# loaded. One or the other, never both: ROOMS alone turns such a part on.
rooms_label() { # rooms_label PART: the label PART goes by
    if [ "${rooms:-muc}" = "$1" ]; then cget "$1" rooms_as
    else set -- $(cget "$1" secret); echo "$3"; fi
}
rooms_alone() { # rooms_alone PART GIVEN: its switch given as 1 is refused
    [ "$2" != 1 ] || die "$(cget "$1" switch)=1 is ROOMS=$1 now: $(cget "$1" title) takes the place of the server's rooms, both at once cannot be"
}
# both_rooms: prints the part whose rooms stand BESIDE the server's own, which
# 202612.1 could do (MUX=1) and no later release does; nothing for any other
both_rooms() {
    [ "$(saved compose.env ROOMS || echo muc)" = muc ] || return 0
    for _c in $(components); do ! cget "$_c" rooms_as >/dev/null || ! was_on "$_c" || echo "$_c"; done
}
both_words() {  # both_words PART: what such a deployment is told
    echo "$state has rooms twice: the server's own at conference.$DOMAIN and those of $(cget "$1" title) at $1.$DOMAIN ($(cget "$1" switch)=1). From 202612.2 on it is one or the other, and nothing moves a room from one to the other. Choose: ROOMS=muc given to make env keeps the server's rooms, and $(cget "$1" title) stops for good: its rooms are not reachable any more, its volume \`$1\` stays. Or stay on 202612.1, that tag's tree and images, where both go on"
}

# has_rooms DOMAIN: the domain has a rooms' service, conference.<domain>:
# always with the server's own rooms; with a part in their place, when it is
# the first domain or one of $rooms_domains (ROOMS_DOMAINS; not given: all)
has_rooms() {
    [ "${rooms:-muc}" != muc ] || return 0
    [ "$1" != "$DOMAIN" ] || return 0
    [ -n "${rooms_domains:-}" ] || return 0
    has_word "$1" $rooms_domains
}

# --- names and ports
# names_of NAME KIND: the part's name= labels of that kind (federated or host)
names_of() {
    getall "$here/components/$1/component" name | while read -r _l _k _; do [ "$_k" != "$2" ] || echo "$_l"; done
}
# cert_names: the names the certificate is for: the domain, its rooms and
# the federated names of the parts that are on
own_reserved() {   # the deployment's own reserved names (state/<domain>/reserved-names), in one line; nothing without the file
    [ -f "$state/reserved-names" ] || return 0
    _n=$(sed 's/#.*//' "$state/reserved-names" | tr -s ' \t' '\n\n' | grep . || true)
    [ -n "$_n" ] || die "$state/reserved-names names nobody: delete the file for the default list (reserved-names)"
    for _l in $_n; do
        case $_l in [!a-z0-9]*|*[!a-z0-9._-]*) die "$state/reserved-names: '$_l' is no name to reserve: small letters, digits, dot, dash and underscore" ;; esac
    done
    echo $_n
}

cert_names() {
    _n="$DOMAIN conference.$DOMAIN"
    for _c in $(components); do
        ! is_on "$_c" || for _l in $(names_of "$_c" federated); do _n="$_n $_l.$DOMAIN"; done
    done
    # the other domains of the deployment ($more: MORE_DOMAINS): each, and
    # its rooms where it has any
    for _d in ${more:-}; do
        _n="$_n $_d"
        ! has_rooms "$_d" || _n="$_n conference.$_d"
    done
    echo "$_n"
}
# taken PROTO: the ports of that protocol (udp or tcp) the server and the
# parts that are on publish, "LOW-HIGH what it is" a line; a port that is a
# setting (port=NAME/udp) is its part's own to check
taken() {
    { getall "$here/$SERVER/server" port
      for _c in $(components); do ! is_on "$_c" || getall "$here/components/$_c/component" port; done
    } | while read -r _p _what; do
        case $_p in [0-9]*/$1) ;; *) continue ;; esac
        _p=${_p%/*}
        case $_p in *-*) echo "$_p $_what" ;; *) echo "$_p-$_p $_what" ;; esac
    done
}
