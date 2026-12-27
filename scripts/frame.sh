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

# --- the settings' old names, understood until 2027.02 (the file old-names)
_olds=$(grep '^[A-Z]' "$here/scripts/old-names")
new_names() {   # stdin, a compose.env in old names, in the new ones
    sed "$(echo "$_olds" | while read -r _o _n _map; do
        case $_map in *%*) continue ;; +) echo "s/^$_o=/$_n=+/"; continue ;; esac
        for _m in $_map; do [ "$_m" = - ] || echo "s/^$_o=${_m%%=*}\$/$_n=${_m#*=}/"; done
        case $_map in *-) ;; *) echo "s/^$_o=/$_n=/" ;; esac
    done)" | awk -v d="${DOMAIN:-}" '/^DOMAIN=/ { d = substr($0, 8) }
        /^DOMAINS=\+/ { s = substr($0, 10); gsub(/[ ,]+/, ",", s); if (s != "") print "DOMAINS=" d "," s; next } { print }' | new_places
}
# new_places: compose's files of a compose.env on stdin, up to 2026.12-4 all in this directory, where they are now
new_places() {
    _two='(mux|tackygram|deltagram|matrigram|sip)'
    sed -E '/^COMPOSE_FILE=(.*:)?compose\//b
        /^COMPOSE_FILE=compose\./!b
        s/=compose\.yaml/=compose.yaml:compose\/ejabberd.yaml/
        s/=compose\.(prosody|openfire)\.yaml/=compose.yaml:compose\/\1.yaml/
        s/:compose\.(prosody|openfire)-'"$_two"'\.yaml/:compose\/\2.yaml:compose\/\1-\2.yaml/g
        s/:compose\.(matrigram|sip)-cluster\.yaml/:compose\/\1.yaml/g
        s/:compose\.(mux|tackygram|deltagram)-cluster\.yaml/:compose\/\1.yaml:compose\/\1-cluster.yaml/g
        s/:compose\.deltagram\.yaml/:compose\/deltagram.yaml:compose\/ejabberd-deltagram.yaml/g
        s/:compose\.([a-z-]+)\.yaml/:compose\/\1.yaml/g
        s|$|\nCOMPOSE_DIR=compose\nEJABBERD_MACRO_SERVER='"$no_way_back"'|'
}
# In compose.env for the trees up to 2026.12-4 alone. They tell by the files' names which parts are on, and would turn
# every one off; but as the server's name they read this too, and stop before they write anything
no_way_back='(nothing is written: this state directory is of 2026.12-5 or later. First put back your copy of it from before the update, docs/update-backup.md)'
# old_state: the deployment's compose.env is in old names
old_state() { [ -f "$state/compose.env" ] && ! new_names < "$state/compose.env" | cmp -s - "$state/compose.env"; }
_old_state=
look_old() { ! old_state || _old_state=1; }     # once `state` is set
[ -z "${state:-}" ] || look_old
# old_names: an old name among the settings given becomes the new one, and is said
old_names() {
    [ -z "${PROTOCOLS:-}" ] || die "PROTOCOLS is gone. The server speaks XMPP; each part has its switch: $(for _c in $(components); do ! _p=$(cget "$_c" serves) || cget "$_c" planned >/dev/null || echo "$(cget "$_c" switch)=yes ($_p)"; done | paste -sd, - | sed 's/,/, /g')"
    while read -r _o _n _map; do
        eval "_v=\${$_o-@}"
        [ "$_v" != @ ] || continue
        [ -n "$_v" ] || has_word "$_o" ${GIVEN_EMPTY:-} || continue      # it stands empty in the environment, and is not given
        [ -n "$_v" ] || GIVEN_EMPTY="$GIVEN_EMPTY $_n"
        _to=$_v _hit=
        for _m in $_map; do
            case $_m in
                -) [ -n "$_hit" ] || continue 2 ;;
                +) _to=$(echo $DOMAIN $(echo "$_v" | tr ',' ' ') | tr ' ' ',') ;;
                %=*) [ -z "$_v" ] || { _to=${_m#*=}; _to=${_to%%\%*}$_v${_to#*\%}; } ;;
                "$_v="*) _to=${_m#*=} _hit=1 ;;
            esac
        done
        eval "_is=\${$_n:-}"
        [ -z "$_is" ] || [ "$_is" = "$_to" ] || die "$_o is the old name of $_n, and both are given: leave $_o out"
        # (the value is not said: it may be a secret)
        if [ -n "$_map" ] && [ -n "$_to" ]; then printf '%s\n' "${_who:-make env}: $_o=$_v is $_n=$(in_words "$_n" "$_to") now; the old name is understood until 2027.02" >&2
        else echo "${_who:-make env}: $_o is $_n now; the old name is understood until 2027.02" >&2; fi
        unset "$_o"
        eval "$_n=\$_to"; export "$_n"
    done <<OLD
$_olds
OLD
}

saved() {   # saved FILE NAME: NAME's (or EJABBERD_MACRO_NAME's) value in state/<domain>/FILE
    if [ -n "$_old_state" ] && [ "$1" = compose.env ]; then
        new_names < "$state/compose.env" | grep "^$2=" | sed "s/^$2=//;q" | grep '' && return 0 || return 1
    fi
    [ "$1" != compose.env ] || { grep "^$2=" "$state/$1" 2>/dev/null | sed "s/^$2=//" | grep ''; return; }
    grep -q "^\(EJABBERD_MACRO_\)\{0,1\}$2=" "$state/$1" 2>/dev/null &&
        sed -n "s/^\(EJABBERD_MACRO_\)\{0,1\}$2=//p" "$state/$1"
}
# keep FILE NAME DEFAULT [KEPT]: the environment's (empty too), else saved, else DEFAULT; KEPT is
# the name it has in FILE where that is another (what a program in an image reads)
keep() {
    printenv "$2" || saved "$1" "${4:-$2}" || echo "$3"
}
pick() {    # pick FILE NAME DEFAULT [KEPT]: as keep, but an empty NAME is not given
    eval "[ -z \"\${$2:-}\" ]" || { eval "echo \"\$$2\""; return; }
    saved "$1" "${4:-$2}" || echo "$3"
}

# others: the deployment's domains beside DOMAIN. compose.env has all, DOMAINS=a,b,c, the first is DOMAIN; no line: DOMAIN alone
others() { echo $(for _d in $(saved compose.env DOMAINS | tr ',' ' '); do [ "$_d" = "$DOMAIN" ] || echo "$_d"; done); }

# before_202612: what is wrong with a state directory that a release before
# 202612.1 wrote, nothing for any other. This tree does not take one on: the
# 0.1 line kept its accounts in mnesia, and up to 20261225.1 the parts looked
# for the server on the loopback (and some settings had other names). Each
# release since 20261225.0 writes SQL_HOST: a deployment without it is of
# v2026.10.26 or v2026.11.07, in mnesia too, and nobody has moved one.
before_202612() {
    if grep -q '^EJABBERD_MACRO_AUTH_METHOD=.*mnesia' "$state/settings.env" 2>/dev/null; then
        echo "$state is a deployment of the 0.1 line, whose accounts are in mnesia. Go to 202612.1 first (commit e51ab2411681 of this repository), by its page docs/move-from-0.1.md, or keep it on its own line, with the image it has and that line's tree, where it goes on working"
    elif [ -f "$state/settings.env" ] && ! saved settings.env SQL_HOST >/dev/null; then
        echo "$state is a deployment of v2026.11.07 or v2026.10.26, whose accounts are in mnesia. Do NOT run 202612.1 on it, which would start with no accounts. It goes on working with its own tree and image; nobody has moved one yet, so ask before you do: https://dev.another.im/another-im/anotherim-server/issues (docs/update-backup.md, \"Coming from before 202612.1\")"
    elif grep -q '"serverHostname": "127.0.0.1"' "$state/apushd/settings.json" 2>/dev/null || saved compose.env PUBLIC_PUSH >/dev/null; then
        echo "$state was written by a release before 202612.1 (20261225.0 or .1). Go to 202612.1 first (commit e51ab2411681 of this repository): its tree, its make env and make up, as its docs/update-backup.md says"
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
    getall "$here/scripts/choices" fixed
    [ -z "${fixed_server:-${SERVER:-}}" ] || getall "$here/${fixed_server:-$SERVER}/server" fixed
    for _c in $(components); do getall "$here/components/$_c/component" fixed; done
}
fixed_was() {   # fixed_was NAME FILE DEFAULT: what the deployment has
    saved "$2" "$1" || case $3 in
        -) ;;
        @SERVER) echo "${fixed_server:-$SERVER}" ;;
        @DOMAINS) echo "$DOMAIN $(others)" ;;
        *) echo "$3" ;;
    esac
}
# fixed_check [NAME]: a fixed choice (NAME alone) given another value on a started deployment
# is refused, before anything is written; CONVERTED=yes says the data was moved
# (a cluster's other host, made from the first one's copied state: CLUSTER_NODE is
# another, and its database is the first's, by address and not `postgres`)
# Only that: the state keeps the bundled database and the first host's CLUSTER_NODE,
# and the database given is that address. Another CLUSTER_NODE beside another
# database is still a change of where the data lies.
other_node() {
    [ -n "${CLUSTER_NODE:-}" ] && _n=$(saved compose.env CLUSTER_NODE) && [ "$_n" != "$CLUSTER_NODE" ] &&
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
                die "$_name is fixed once a deployment has started: this one has $_name=\"$_was\", and with $_gone taken out $(printf "$_what" "$_gone"). The procedure: $_proc. Nothing was written. If you have moved the data yourself, say so once: make env ... $_name=\"$_new\" CONVERTED=yes. If it was started only to try and holds nothing to keep, not that word but a new start (docs/install.md: its volumes and state directory go, and everything with them)" ;;
            *)
                eval "_new=\${$_name:-}"
                [ -n "$_new" ] && [ "$_new" != "$_was" ] || continue
                die "$_name is fixed once a deployment has started: this one has $_name=$(in_words "$_name" "${_was:-(none)}"), and with $_name=$(in_words "$_name" "$_new") $_what. The procedure: $_proc. Nothing was written. If you have moved the data yourself, say so once: make env ... $_name=$(in_words "$_name" "$_new") CONVERTED=yes. If it was started only to try and holds nothing to keep, not that word but a new start (docs/install.md: its volumes and state directory go, and everything with them)" ;;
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

more_images() { # more_images NAME: the variables of the images the part needs beside its own now (image_more=)
    getall "$here/components/$1/component" image_more | while read -r _i _d _s; do
        [ -z "${_s:-}" ] || eval "[ \"\${$_s:-\$(saved compose.env $_s || :)}\" = 1 ]" || continue
        echo "$_i"
    done
}
more_image_default() {  # more_image_default NAME VARIABLE: the image this tree would take for it
    [ -z "${REGISTRY:-}" ] || getall "$here/components/$1/component" image_more | while read -r _i _d _s; do
        [ "$_i" != "$2" ] || echo "$REGISTRY/$_d"; done
}

is_ip() {   # is_ip WORD: an IPv4 address
    echo "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
    for _o in $(echo "$1" | tr . ' '); do [ "$_o" -le 255 ] || return 1; done
}

# --- descriptions (docs/components.md)
get() {     # get FILE KEY: KEY's value in a description (the first); fails when it has none
    sed -n "s/^$2=//p" "$1" 2>/dev/null | grep -m1 .
}
getall() {  # getall FILE KEY: every value of KEY, a line each
    sed -n "s/^$2=//p" "$1" 2>/dev/null
}
sget() { get "$here/$SERVER/server" "$1"; }                 # the server's
cget() { get "$here/components/$1/component" "$2"; }        # a part's
servers() { # the servers this release offers (the file `offered`; SERVERS in the environment instead)
    if [ -n "${SERVERS:-}" ]; then printf '%s\n' $SERVERS; else awk '!/^#/ && $2 == "here" { print $1 }' "$here/scripts/offered"; fi
}
comes_with() {  # comes_with SERVER: the release a server that is not offered comes with; fails for any other
    ! has_word "$1" $(servers) && awk -v s="$1" '!/^#/ && $1 == s { r = $2 } END { if (r == "" || r == "here") exit 1; print r }' "$here/scripts/offered"
}
# not_offered: what is wrong with a deployment that runs on a server this
# release does not offer, nothing for any other. It is left as it is: make
# env, make up, make update and the rest stop before they write a line.
not_offered() {
    [ -f "$state/compose.env" ] && _s=$(sed -n 's/^SERVER=//p' "$state/compose.env") && _r=$(comes_with "${_s:-ejabberd}") || return 0
    echo "$state runs on $(get "$here/$_s/server" title), which comes with $_r; this release is for $(for s in $(servers); do get "$here/$s/server" title; done | paste -sd, - | sed 's/,/, /g; s/, \([^,]*\)$/ and \1/') alone. Stay on 202612.2 until then: git checkout 3dfc3f50813d. The server runs on"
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
# ways NAME: the values its switch takes when the part is on: 1, or for a part that is on in more than one
# way the words of values= in its description but the first, which is the word for off
ways() { if _x=$(cget "$1" values); then echo "${_x#* }"; else echo 1; fi; }
# way_kept NAME: the value the switch of a part has that the deployment has on: 1, or the word in compose.env
way_kept() { if cget "$1" values >/dev/null; then saved compose.env "$(cget "$1" switch)"; else echo 1; fi; }
# said NAME: how the operator asks for the part: PART=yes, or what said= in its description says, or the way it is on
said() {
    ! cget "$1" said || return 0
    _s=$(cget "$1" switch) _y=$(ways "$1")
    [ "$_y" != 1 ] || { echo "$_s=yes"; return 0; }
    eval "_v=\${$_s:-}"
    has_word "$_v" $_y || _v=$(saved compose.env "$_s") || _v=$(echo "$_y" | sed 's/ /|/g')
    echo "$_s=$_v"
}
# --- yes and no
# yes_no_names: the settings that are one or the other: yesno= in the file `choices` and in the parts' descriptions, and
# the parts' switches, but for those with words of their own (values=) or set by another setting (said=)
yes_no_names() {
    getall "$here/scripts/choices" yesno
    for _c in $(components); do
        getall "$here/components/$_c/component" yesno
        cget "$_c" said >/dev/null || cget "$_c" values >/dev/null || cget "$_c" switch
    done
}
low() { printf '%s' "$1" | tr 'A-Z\t\n' 'a-z  ' | sed 's/^ *//; s/ *$//'; }
# switches_given: each of them that is given becomes 1 or 0, here and nowhere else. Given empty it is no; make says which
# are (GIVEN_EMPTY: those empty on its own command line). One that merely stands empty in the environment is not given.
switches_given() {
    for _n in $(yes_no_names); do
        eval "[ -n \"\${$_n+x}\" ]" || continue
        eval "_v=\$$_n"; _t=$(low "$_v")
        case $_n=$_t in
            *=yes|*=1|*=on|*=+|*=true|CAPTCHA_ENABLED=pow) _t=1 ;;
            *=no|*=0|*=off|*=-|*=false) _t=0 ;;
            *=) has_word "$_n" ${GIVEN_EMPTY:-} || { unset "$_n"; continue; }; _t=0 ;;
            CAPTCHA_ENABLED=image) _t=image ;;
            CAPTCHA_ENABLED=*) die "CAPTCHA_ENABLED is yes or pow (a proof of work), image (a picture of characters) or no, not '$_v'" ;;
            *) die "$_n is yes or no, not '$_v'" ;;
        esac
        eval "$_n=\$_t"; export "$_n"
    done
    # FEDERATION is one of them, or domains: a list, so nothing in it is no word for no. It is as if it had not been given
    [ -n "$(printf '%s' "${FEDERATION:-}" | tr -d ', \t\n')" ] || unset FEDERATION
    case $(low "${FEDERATION:-}") in
        yes|1|on|+|true) FEDERATION=on; export FEDERATION ;;
        no|0|off|-|false) FEDERATION=off; export FEDERATION ;;
    esac
    # and the same of a part that federates by itself (MATRIX_FEDERATION); given empty it is as if nobody had said it
    for _c in $(components); do
        cget "$_c" federation >/dev/null || continue
        _n=$(cget "$_c" serves | tr a-z A-Z)_FEDERATION
        eval "_v=\${$_n:-}"
        case $(low "$_v") in
            yes|1|on|+|true) eval "$_n=on"; export "$_n" ;;
            no|0|off|-|false) eval "$_n=off"; export "$_n" ;;
        esac
    done
}
# in_words NAME VALUE: the value as the operator says it
in_words() {
    case $2 in
        1|0) if [ "$1$2" = CAPTCHA_ENABLED1 ]; then echo pow; elif has_word "$1" $(yes_no_names); then [ "$2" = 1 ] && echo yes || echo no; else echo "$2"; fi ;;
        on|off) if [ "${1%FEDERATION}" != "$1" ]; then [ "$2" = on ] && echo yes || echo no; else echo "$2"; fi ;;
        *) echo "$2" ;;
    esac
}
# --- push.<domain>: PUSH_ENABLED, 1 (the default) or 0, none here; and
# PUSH_SERVICE, apushd (the default) or fpush. It is for this server's own accounts:
# push.<domain> is closed to other servers. push_setting sets $push to the
# service, or none; $push_line to what compose.env keeps of it, no line where
# nothing was ever chosen; and the inner switches of the two parts
# behind it, APUSHD and FPUSH, which nobody gives. A service named turns it on.
push_gone="PUSH_SERVICE=apushd-public is gone: phones with accounts on other servers get no push from here any more. apushd can still do it on its own: https://dev.another.im/another-im/apushd#other-servers. Say PUSH_SERVICE=apushd to go on"
push_setting() {
    [ -z "${APUSHD:-}${FPUSH:-}" ] || die "APUSHD and FPUSH are no settings: PUSH_SERVICE is apushd or fpush, and PUSH_ENABLED=no is none"
    push_line=
    push=$(pick compose.env PUSH_SERVICE '')
    [ -z "$push" ] || push_line="PUSH_SERVICE=$push"
    if [ -n "${PUSH_ENABLED:-}" ]; then _on=$PUSH_ENABLED
    elif [ -n "${PUSH_SERVICE:-}" ]; then _on=1
    else _on=$(saved compose.env PUSH_ENABLED || echo 1); fi
    case ${push:-apushd} in
        apushd) push=apushd APUSHD=1 FPUSH=0 ;;
        apushd-public) die "$push_gone" ;;
        fpush) APUSHD=0 FPUSH=1 ;;
        *) die "PUSH_SERVICE is apushd or fpush, not '$push'; PUSH_ENABLED=no is none" ;;
    esac
    case $_on in
        1) ;;
        0) push=none APUSHD=0 FPUSH=0
            push_line="${push_line:+$push_line
}PUSH_ENABLED=0" ;;
        *) die "PUSH_ENABLED is yes or no, not '$_on'" ;;
    esac
}
# --- where the uploads' content lies, one setting: UPLOAD_STORE is local (the
# default: the server's disk) or s3. uploads_setting sets the inner switch of
# the part behind it, S3UPLOADS, which nobody gives.
uploads_setting() {
    [ -z "${S3UPLOADS:-}" ] || die "S3UPLOADS is no setting: UPLOAD_STORE is local or s3"
    _u=$(pick compose.env UPLOAD_STORE local)
    case $_u in local) S3UPLOADS=0 ;; s3) S3UPLOADS=1 ;; *) die "UPLOAD_STORE is local or s3, not '$_u'" ;; esac
}
push_words() {  # what $push is, in words
    case $push in
        apushd) echo "our own apushd, for this server's accounts" ;;
        fpush) echo "fpush, Monal's push service, for an app of your own" ;;
        none) echo "none here; $SERVER's stock push serves whatever push service a client names elsewhere" ;;
    esac
}
# accounts_by TEST: the part that makes everybody's accounts (accounts= in its description), of those TEST (is_on,
# was_on) holds for; and the page where people get them
accounts_by() { for _c in $(components); do ! cget "$_c" accounts >/dev/null || ! "$1" "$_c" || echo "$_c"; done; }
accounts_page() { echo "https://$(cget "$1" accounts).$DOMAIN"; }
is_on() {   # is_on NAME: its switch is 1, or one of its ways (after switches)
    eval "_isv=\${$(cget "$1" switch):-0}"
    has_word "$_isv" $(ways "$1")
}
# new_parts: in a new deployment the parts with new=1 are on unless they are turned off; one that is there keeps what
# it has. $new_on: those it turned on. NEW_PARTS in the environment is the list instead (the tests': none).
new_parts() {
    new_on=
    [ ! -f "$state/compose.env" ] || return 0
    for _n in ${NEW_PARTS-$(for _c in $(components); do ! cget "$_c" new >/dev/null || echo "$_c"; done)}; do
        _sw=$(cget "$_n" switch)
        eval "[ -z \"\${$_sw:-}\" ]" && [ -z "$(unfit "$_n")" ] || continue
        eval "$_sw=1"; new_on="$new_on $_n"
    done
}
# withdrawn NAME: the part is withdrawn and nothing lets it through; prints the reason
withdrawn() {
    _r=$(cget "$1" withdrawn) && ! { _u=$(cget "$1" unless) && eval "[ \"\${$_u:-}\" = 1 ]"; } && echo "$_r"
}
# switches: every part's switch (WITH_TACKYGRAM, MUX, ...) becomes 1 or empty: as
# given (1 or 0, or the words of its values=), else as the deployment has it, else off. A part that is
# withdrawn (withdrawn=REASON in its description) is refused when asked
# for, and a deployment that has it loses it at this make env and is told
# so (what it kept stays), unless the variable its unless= names is 1.
switches() {
    for _c in $(components); do
        _sw=$(cget "$_c" switch) || die "components/$_c/component has no switch="
        eval "_v=\${$_sw:-}"
        _off=$(cget "$_c" values || echo 0) _off=${_off%% *} _y=$(ways "$_c")
        case $_v in
            "$_off") _v= ;;
            '') ! was_on "$_c" || _v=had ;;
            *) has_word "$_v" $_y || die "$_sw is $([ "$_y" = 1 ] && echo "yes or no" || echo "$_off, $(echo "$_y" | sed 's/ \([^ ]*\)$/ or \1/')"), not '$_v'" ;;
        esac
        if [ -n "$_v" ] && _why=$(cget "$_c" withdrawn) &&
            ! { _u=$(cget "$_c" unless) && eval "[ \"\${$_u:-}\" = 1 ]"; }; then
            [ "$_v" = had ] || die "$_sw=yes: $_why"
            echo "${0##*/}: $_why: this deployment goes on without it, what it kept (its keys, its data) stays" >&2
            _v=
        fi
        # (the way a part is on is kept in compose.env, by its hook <part>_compose)
        [ "$_v" != had ] || { _v=1; [ "$_y" = 1 ] || _v=$(saved compose.env "$_sw") || die "$state/compose.env has the part $_c and no $_sw="; }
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
    getall "$here/scripts/choices" gone | while read -r _sw _file _text; do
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
    [ "$2" != 1 ] || die "$(cget "$1" switch)=yes is ROOMS=$1 now: $(cget "$1" title) takes the place of the server's rooms, both at once cannot be"
}
# both_rooms: prints the part whose rooms stand BESIDE the server's own, which
# 202612.1 could do (MUX=1) and no later release does; nothing for any other
both_rooms() {
    [ "$(saved compose.env ROOMS || echo muc)" = muc ] || return 0
    for _c in $(components); do ! cget "$_c" rooms_as >/dev/null || ! was_on "$_c" || echo "$_c"; done
}
both_words() {  # both_words PART: what such a deployment is told
    echo "$state has rooms twice: the server's own at conference.$DOMAIN and those of $(cget "$1" title) at $1.$DOMAIN ($(cget "$1" switch)=yes). From 202612.2 on it is one or the other, and nothing moves a room from one to the other. Choose: ROOMS=muc given to make env keeps the server's rooms, and $(cget "$1" title) stops for good: its rooms are not reachable any more, its volume \`$1\` stays. Or stay on 202612.1, that tag's tree and images, where both go on"
}

# has_rooms DOMAIN: the domain has a rooms' service (rooms_main, below):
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

# The addresses of a domain's rooms. One is the main one, where new rooms are
# made: conference.<domain>, or the one ROOMS_AT names in its place. Further
# ones (ROOMS_ALSO) keep the rooms they have, of another server that was
# imported (docs/migrate.md). Both settings are kept as "ADDRESS=DOMAIN ...";
# env.sh has them in rooms_at and rooms_also while it runs.
rooms_of() {        # rooms_of DOMAIN WORDS: the addresses among WORDS that are DOMAIN's
    _d=$1; shift
    for _a; do [ "${_a#*=}" != "$_d" ] || echo "${_a%%=*}"; done
}
rooms_main() {      # rooms_main DOMAIN
    rooms_of "$1" ${rooms_at-$(saved compose.env ROOMS_AT || :)} | grep . || echo "conference.$1"
}
rooms_further() {   # rooms_further DOMAIN: a line each
    rooms_of "$1" ${rooms_also-$(saved compose.env ROOMS_ALSO || :)}
}
rooms_names() { rooms_main "$1"; rooms_further "$1"; }     # rooms_names DOMAIN: all of them
# rooms_words WORDS: ADDRESS or ADDRESS=DOMAIN each, as "ADDRESS=DOMAIN": without a domain
# it is the one ($DOMAIN $more) the address is below. What cannot be is said, and fails
rooms_words() {
    _out=
    for _w; do
        _a=${_w%%=*} _of=
        case $_w in *=*) _of=${_w#*=} ;; *) for _d in $DOMAIN ${more:-}; do case $_a in *?".$_d") [ ${#_d} -le ${#_of} ] || _of=$_d ;; esac; done ;; esac
        case $_a in *[!a-z0-9.-]*|.*|*.|*..*|-*) _a= ;; *.*) ;; *) _a= ;; esac
        [ -n "$_a" ] || die "'${_w%%=*}' is no address for rooms, such as muc.$DOMAIN"
        [ -n "$_of" ] || die "whose are the rooms at $_a? It is below none of the domains here. If the name is yours: $_a=DOMAIN, one of $DOMAIN${more:+ $more}"
        has_word "$_of" $DOMAIN ${more:-} || die "$_a=$_of: $_of is no domain of this deployment"
        ! rooms_taken "$_a" || die "the rooms cannot be at $_a: this server has $(rooms_taken "$_a") there"
        _out="${_out:+$_out }$_a=$_of"
    done
    echo "$_out"
}
# import_words: why IMPORT cannot be with this server (SERVER, or the one the deployment has), with
# this way to sign in or this database; fails when it can
import_words() {
    case ${IMPORT:-}${IMPORT_DRY_RUN:-} in ''|0) return 1 ;; esac
    _s=${SERVER:-$(saved compose.env SERVER || echo ejabberd)} _a=${AUTHENTICATION:-$(saved compose.env AUTHENTICATION || echo local)}
    _h=${SQL_HOST:-$(saved settings.env SQL_HOST || echo postgres)}
    if [ "$_s" != ejabberd ]; then echo "IMPORT brings other servers' data into ejabberd alone, not into $_s: SERVER=ejabberd (docs/migrate.md). Nothing was written"
    elif [ "$_a" != local ]; then echo "IMPORT brings people with their passwords, and with AUTHENTICATION=$_a they sign on elsewhere: the two do not go together (docs/migrate.md). Nothing was written"
    elif [ "$_h" != postgres ]; then echo "IMPORT goes into the PostgreSQL that comes with the deployment, not into one of yours (SQL_HOST=$_h) (docs/migrate.md). Nothing was written"
    else return 1; fi
}
# rooms_taken ADDRESS: what this deployment has there itself, or could have when a part is turned on; fails for nothing
rooms_taken() {
    for _t in $DOMAIN ${more:-}; do
        [ "$1" != "$_t" ] || { echo "the domain itself"; return; }
        case $1 in *".$_t") ;; *) continue ;; esac
        case ${1%".$_t"} in push|proxy|pubsub|upload) echo "a service of its own"; return ;; esac
        for _c in $(components); do
            set -- "$1" $(cget "$_c" secret || :)
            for _l in "${4:-}" $(getall "$here/components/$_c/component" name | cut -d' ' -f1); do
                [ -z "$_l" ] || [ "$1" != "$_l.$_t" ] || { cget "$_c" rooms_as >/dev/null || { cget "$_c" title; return; }; }
            done
        done
    done
    return 1
}

cert_names() {
    _n="$DOMAIN $(rooms_main "$DOMAIN") $(echo $(rooms_further "$DOMAIN"))"
    for _c in $(components); do
        ! is_on "$_c" || for _l in $(names_of "$_c" federated); do _n="$_n $_l.$DOMAIN"; done
        # (in a cluster, a part on one host may have a name: cluster_name=)
        ! is_on "$_c" || [ "$(saved compose.env CLUSTER_ENABLED || :)" != 1 ] || ! _l=$(cget "$_c" cluster_name) || _n="$_n $_l.$DOMAIN"
    done
    # the other domains of the deployment ($more): each, and
    # its rooms where it has any
    for _d in ${more:-}; do
        _n="$_n $_d"
        ! has_rooms "$_d" || _n="$_n $(rooms_main "$_d") $(echo $(rooms_further "$_d"))"
    done
    echo $_n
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

# addresses_hidden ENGINE: why the server does not see the clients' own
# addresses, or nothing when it does; fails when the engine does not answer.
# (Docker hides IPv6 clients of an IPv4 network too: own-networks.sh)
addresses_hidden() {
    case ${1##*/} in
        podman) _i=$("$1" info --format 'rootless={{.Host.Security.Rootless}}' 2>/dev/null) || return 1
            case $_i in rootless=true) echo "rootless Podman" ;; rootless=false) ;; *) return 1 ;; esac ;;
        docker) _i=$("$1" info --format 'system={{.OperatingSystem}} {{.SecurityOptions}}' 2>/dev/null) || return 1
            case $_i in *"Docker Desktop"*) echo "Docker Desktop" ;; *name=rootless*) echo "rootless Docker" ;; system=?*) ;; *) return 1 ;; esac ;;
        *) return 1 ;;
    esac
}
