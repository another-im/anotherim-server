#!/usr/bin/env bash
# An existing deployment goes on: state directories as an older make env
# made them, taken on by this tree's make env, and the two compared file by
# file. No server, no container, no image (tests/compat/engine stands in
# for the engine's three small jobs). ~1 min.
#
#   tests/compat.sh       `make test-compat`
#
# OLD (default 672ffc9, master) is the tree the ejabberd deployments are made
# by, OLD_GW (default f8362cc, master when ejabberd had a Matrix gateway of
# its own) the one that makes a deployment with that gateway on, which this
# tree takes on without it, at make env and at make up alone, OLD_01 (default v0.1.1) the 0.1
# line, whose deployment (accounts in mnesia) this tree's make env refuses,
# OLD_PROSODY (default c6e9aa5, feat/server-prosody) the Prosody
# ones', OLD_OPENFIRE (default c805c8d, feat/of-image) the Openfire ones'. Each is checked out into a temporary directory beside a copy of
# this tree, and for every case below:
#
#   made      OLD makes the deployment (fresh: secrets and keys are random)
#   again     its state copied; OLD and this tree each run make env on
#             their copy with DOMAIN and IP alone (every setting kept)
#   given     the same with the case's settings given again
#   off       the same with every part turned off (TACKYGRAM=0 ...)
#   dns       make dns of both on that state (IP6, and the case's own settings)
#   fresh     this tree makes the deployment from nothing: the same files,
#             modes and lines as OLD's, the random values aside
#
# After each step the two state directories must hold the same files with
# the same modes and bytes. A difference that is meant is in `explained`
# below, with its reason; it is taken out before the comparison and
# printed at the end. Anything else is a FAIL, shown as a diff. Then: what
# OLD refuses, this tree refuses too, leaving the state as it was.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
OLD=${OLD:-672ffc9}
OLD_GW=${OLD_GW:-f8362cc}
OLD_01=${OLD_01:-v0.1.1}
OLD_PROSODY=${OLD_PROSODY:-c6e9aa5}
OLD_OPENFIRE=${OLD_OPENFIRE:-c805c8d}
IP=192.0.2.7
IP6=2001:db8::7
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
cleanup() { cd "$tmp" && cd .. && rm -rf -- "$(basename "$tmp")"; }
on_exit cleanup

tree() {    # tree REF DIR: REF's files in DIR
    mkdir -p "$2" && git -C "$root" archive "$1" | tar -xf - -C "$2"
}
tree "$OLD" "$tmp/old"
tree "$OLD_GW" "$tmp/old-gw"
tree "$OLD_01" "$tmp/old-01"
tree "$OLD_PROSODY" "$tmp/old-prosody"
tree "$OLD_OPENFIRE" "$tmp/old-openfire"
mkdir "$tmp/new" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/new"
mkdir "$tmp/uploads"
cat > "$tmp/fcm.json" <<'JSON'
{"type": "service_account", "project_id": "example", "client_email": "push@example.iam.gserviceaccount.com",
 "private_key": "-----BEGIN PRIVATE KEY-----\nMIIB\n-----END PRIVATE KEY-----\n"}
JSON

mk() {      # mk TREE TARGET DOMAIN SETTING...: make TARGET there, quiet; its output in $tmp/out
    local t=$1 target=$2 d=$3; shift 3
    make -C "$tmp/$t" --no-print-directory -s "$target" DOMAIN="$d" IP=$IP ENGINE="$here/compat/engine" \
        REGISTRY=registry.example.org/im DELTAGRAM_IMAGE=registry.example.org/im/deltagram:latest \
        MUX_IMAGE=registry.example.org/im/mux:0.3 APUSHD_IMAGE=registry.example.org/im/apushd:latest \
        TACKYGRAM_IMAGE=registry.example.org/im/tackygram:latest IMAGE=registry.example.org/im/anotherim-server$(case " $* " in *" SERVER=prosody "*) echo -prosody ;; *" SERVER=openfire "*) echo -openfire ;; esac):latest \
        "$@" > "$tmp/out" 2>&1   # (every image named: the defaults move with the releases and name their lines now; :latest was the older trees')
}
st() {      # st TREE DOMAIN: its state directory
    echo "$tmp/$1/state/$2"
}
copy() {    # copy FROM TO: TO is a copy of the directory FROM, whatever it was
    [ ! -e "$2" ] || { mv "$2" "$tmp/gone.$$" && (cd "$tmp" && rm -rf -- "gone.$$"); }
    mkdir -p "$(dirname "$2")" && cp -a "$1" "$2"
}

# explained FILE: this tree's FILE on stdin, the differences that are meant
# taken out; each one's reason is in `reasons`, printed at the end.
explained() {
    case $1 in
        compose.env) grep -vx -e 'SERVER=ejabberd' -e 'PARTS_HERE=1' -e 'CLUSTER=.*' |
            sed -e 's/^PUSH_SERVICE=apushd-public$/PUBLIC_PUSH=1/' -e 's/^PUSH_SERVICE=apushd$/PUBLIC_PUSH=0/' -e '/^COMPOSE_FILE=/{s/-cluster\.yaml/.yaml/g; s|:state/[^:]*/compose\.nodes\.yaml||}' ;;
        settings.env) grep -vx -e 'EJABBERD_MACRO_FAIL2BAN_EXEMPT=all' -e 'TELEGRAM_BOOKMARKS=[01]' ;;
        apushd/settings.json) sed -E 's/("serverHostname": ")(ejabberd|prosody|openfire)"/\1127.0.0.1"/' ;;
        *) cat ;;
    esac
}
reasons='compose.env: the line SERVER=ejabberd is new to a deployment made before a server could be chosen (it was ejabberd; compose reads past the line)
compose.env: PUBLIC_PUSH=1 and 0 are PUSH_SERVICE=apushd-public and apushd; the old name, given or kept, is taken and carried over
compose.env in a cluster: PARTS_HERE=1 and CLUSTER are new, and MUX and the gateways have their cluster files (compose.<part>-cluster.yaml: outside the node, to any node of CLUSTER, whose addresses are in the new compose.nodes.yaml). A host with SEED is given PARTS_HERE=1 here; without it the parts, which every host ran a copy of, go from it
settings.env in a cluster: EJABBERD_MACRO_FAIL2BAN_EXEMPT=all is new: no limit on failed logins there, since a balancer gives all clients one address
settings.env with Openfire and the Telegram gateway: TELEGRAM_BOOKMARKS is new, whether the gateway is granted the bookmarks of rooms, by its version
apushd/settings.json: the name of the server in place of the loopback: the push service has a network of its own (make up refuses a state without it: make env first)
secrets.env: a deployment made new gets no EJABBERD_MACRO_MATRIX_KEY, the key of the Matrix gateway inside ejabberd, which is gone; one that has it keeps it
unstarted: an empty file in a deployment made new and not started yet, which make up takes away (the mark for what is fixed once started; a deployment that is there gets none)'

same() {    # same A B: the two state directories hold the same files, modes and bytes
    local a=$1 b=$2 f ok=0
    diff <(cd "$a" && find . -printf '%P %m %y\n' | sort) <(cd "$b" && find . ! -name compose.nodes.yaml -printf '%P %m %y\n' | sort) || ok=1
    while IFS= read -r f; do
        [ -f "$b/$f" ] || continue
        diff -u --label "old/$f" --label "new/$f" "$a/$f" <(explained "$f" < "$b/$f") || ok=1
    done < <(cd "$a" && find . -type f -printf '%P\n' | sort)
    return $ok
}
masked() {  # masked DIR: every file's lines, what is random in them replaced
    [ -d "$1" ] || return 0
    (cd "$1" && find . -type f ! -name dns.zone ! -name compose.nodes.yaml ! -name unstarted -printf '%P\n' | sort | while IFS= read -r f; do
        case $f in
            apushd/vapid.pem|apushd/register-*.key|tackygram/key|deltagram/key|deltagram/dkim.pem|deltagram/dkim.txt|certs/*)
                echo "$f: (random)" ;;
            # the lines sorted: the order secrets are first made in is no one's concern
            secrets.env|postgres.env|prosody.env|openfire.env|turn.env|apushd/settings.json|*/env)
                explained "$f" < "$f" | grep -v '^EJABBERD_MACRO_MATRIX_KEY=' | sed -E 's/(password: |PASSWORD=|SECRET=|COOKIE=|KEY=|"componentKey": ")[A-Za-z0-9+\/=]+/\1(random)/g' | sort | sed "s|^|$f: |" ;;
            *) explained "$f" < "$f" | sed "s|^|$f: |" ;;
        esac
    done; find . ! -name dns.zone ! -name compose.nodes.yaml ! -name unstarted -printf '%P %m %y\n' | sort)
}

# step OLDTREE NAME WHAT SETTING...: both trees run make env on a copy of
# the state as OLDTREE has it, which is put back afterwards
step() {
    local old=$1 name=$2 what=$3 d=$2.example.org; shift 3
    copy "$(st "$old" "$d")" "$(st new "$d")"
    copy "$(st "$old" "$d")" "$tmp/keep"
    mk "$old" env "$d" "$@" || { cat "$tmp/out"; check "$name, $what: $old runs" false; }
    if mk new env "$d" "$@"; then check "$name, $what: the same files, modes and bytes" same "$(st "$old" "$d")" "$(st new "$d")"
    else cat "$tmp/out"; check "$name, $what: this tree runs" false; fi
    copy "$tmp/keep" "$(st "$old" "$d")"
}

unread() { sed -E 's/PUSH_SERVICE=apushd-public/PUBLIC_PUSH=1/; /^;/s/ \((README, "[^"]*"|docs\/[a-z-]+\.md)\)$//' "$1"; }   # a zone without its comments' pointers

# run OLDTREE NAME FIRST... [-- AGAIN...]: one case. FIRST are the settings
# the deployment is made with; AGAIN those that must be given at every make
# env (a cluster node's UPLOAD_DIR is checked each time; APNS_* while
# apns.p8 is there).
run() {
    local old=$1 name=$2 d=$2.example.org first=() again=() t; shift 2
    while [ $# -gt 0 ] && [ "$1" != -- ]; do first+=("$1"); shift; done
    [ $# -eq 0 ] || shift
    again=("$@")
    echo "--- $name: ${first[*]:-(no settings)}"
    mk "$old" env "$d" ${first[@]+"${first[@]}"} ${again[@]+"${again[@]}"} ||
        { cat "$tmp/out"; check "$name: $old makes it" false; return; }
    step "$old" "$name" again ${again[@]+"${again[@]}"}
    step "$old" "$name" given ${first[@]+"${first[@]}"} ${again[@]+"${again[@]}"}
    step "$old" "$name" off TACKYGRAM=0 DELTAGRAM=0 MUX=0 $([ "$old" != old ] || echo MATRIX_GW=0) PUBLIC_PUSH=0 \
        ${again[@]+"${again[@]}"}
    copy "$(st "$old" "$d")" "$(st new "$d")"
    for t in "$old" new; do
        mk "$t" dns "$d" IP6=$IP6 ${first[@]+"${first[@]}"} || { cat "$tmp/out"; check "$name: make dns in $t" false; }
    done
    # (a comment that names where to read on is the one thing apart: the README's section then, a file of docs/ now)
    check "$name, dns: the same zone" diff <(unread "$(st "$old" "$d")/dns.zone") <(unread "$(st new "$d")/dns.zone")
    # fresh: what is there by hand (apns.p8) stays, the rest is made anew
    mkdir -p "$tmp/hand/apushd" && mv "$(st new "$d")/apushd/apns.p8" "$tmp/hand/apushd/" 2>/dev/null || :
    copy "$tmp/hand" "$(st new "$d")"
    if mk new env "$d" ${first[@]+"${first[@]}"} ${again[@]+"${again[@]}"}; then
        check "$name, fresh: the same files, modes and lines, the random values aside" \
            diff <(masked "$(st "$old" "$d")") <(masked "$(st new "$d")")
    else cat "$tmp/out"; check "$name, fresh: this tree runs" false; fi
}

run old plain
run old every TACKYGRAM=1 TG_API_ID=12345 TG_API_HASH=0123abcd TACKYGRAM_CALL_PORTS=50300-50349 TACKYGRAM_TEST_DC=1 \
    DELTAGRAM=1 LEGACY_MX=mx.example.net:25 "SMARTHOST=smtp.example.net:587 gw:pass" MUX=1 \
    PUBLIC_PUSH=1 "PUBLIC_PUSH_DENY=spam.example.net,bad.example.net" CERTS=acme FCM_KEY="$tmp/fcm.json" \
    POW_DIFFICULTY=4 REGISTRATION_TIMEOUT=60 ANONYMOUS_POW=3 UPLOAD_PORT=6445 NOFILE=65536 TACKYGRAM_HTTPS_PORT=6444
run old database SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1 SQL_PORT=6432 SQL_DATABASE=chat SQL_USER=chat SQL_SSL=1 SQL_POOL=20 MUX=1
run old first-node MODE=cluster NODE=10.0.0.1 MUX=1 "NODES=10.0.0.1 10.0.0.2" -- UPLOAD_DIR="$tmp/uploads"
run old node MODE=cluster NODE=10.0.0.2 SEED=10.0.0.1 SQL_HOST=10.0.0.1 ERL_DIST_PORT=4371 TACKYGRAM=1 -- PARTS_HERE=1 UPLOAD_DIR="$tmp/uploads"
run old-prosody prosody SERVER=prosody
run old-prosody prosody-every SERVER=prosody TACKYGRAM=1 DELTAGRAM=1 LEGACY_MX=mx.example.net:25 MUX=1 CERTS=acme USER_INVITES=1 PUBLIC_PUSH=1 \
    REGISTRATION_TIMEOUT=infinity ANONYMOUS_POW=2 SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1
run old-openfire openfire SERVER=openfire
run old-openfire openfire-every SERVER=openfire TACKYGRAM=1 DELTAGRAM=1 MUX=1 CERTS=acme PUBLIC_PUSH=1 HEAP=1g \
    POW_DIFFICULTY=4 ANONYMOUS_POW=2 SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1 SQL_POOL=20
# a deployment with ejabberd's own Matrix gateway on: this tree has none any
# more, and make env, make up and the rest go on without it, saying so once
d=gateway.example.org
mk old-gw env $d MATRIX_GW=1 MUX=1 && copy "$(st old-gw $d)" "$(st old $d)"
echo "--- gateway: made by $OLD_GW with MATRIX_GW=1"
step old gateway again
gone_said() { [ "$(grep -c "Matrix gateway is not part of this release any more" "$tmp/out")" = "$1" ]; }
without_gw() {  # no line of the gateway, every compose file there, the secrets as they were
    ! grep -q matrix-gw "$(st new $d)/compose.env" && ! grep -q "^MATRIX_GW=" "$(st new $d)/settings.env" &&
        grep -q '^EJABBERD_MACRO_MATRIX_KEY=.' "$(st new $d)/secrets.env" &&
        cmp "$(st old-gw $d)/secrets.env" "$(st new $d)/secrets.env" &&
        (cd "$tmp/new" && ls $(sed -n 's/^COMPOSE_FILE=//p' "$(st new $d)/compose.env" | tr : ' ') >/dev/null)
}
as_made() { copy "$(st old-gw $d)" "$(st new $d)"; }    # the state as OLD_GW left it
grep -q ':compose.matrix-gw.yaml' "$(st old-gw $d)/compose.env" && grep -qx MATRIX_GW=1 "$(st old-gw $d)/settings.env" ||
    check "gateway: $OLD_GW makes it with the gateway on" false
as_made
check "gateway: make env goes on without it, its signing key kept" eval 'mk new env $d && without_gw'
check "gateway: and says so in one sentence" gone_said 1
check "gateway: the next make env has nothing to say" eval 'mk new env $d && gone_said 0'
as_made
check "gateway: make env MATRIX_GW=1 is no error either: one sentence, and on without it" eval 'mk new env $d MATRIX_GW=1 && gone_said 1 && without_gw'
as_made
check "gateway: make env MATRIX_GW=0 on it, the same" eval 'mk new env $d MATRIX_GW=0 && gone_said 1 && without_gw'
check "gateway: MATRIX_GW=0 where there is none: not a word" eval 'mk new env $d MATRIX_GW=0 && gone_said 0'
for t in down logs; do
    as_made
    check "gateway: make $t alone, with no make env before it: one sentence, then compose on the files there are" \
        eval 'mk new $t $d COMPOSE="echo compose-would-run" && gone_said 1 && grep -q compose-would-run "$tmp/out" && without_gw'
done
as_made
DNSQ=/bin/false PROBE=/bin/false FETCH=/bin/false mk new check $d || :
check "gateway: make check alone (in a cluster it runs compose): one sentence, the state mended" eval 'gone_said 1 && without_gw'
as_made
check "gateway: make up alone: the sentence, and make env asked for first, as of every state of an older tree" \
    eval '! mk new up $d COMPOSE="echo compose-would-run" && gone_said 1 && grep -q "Run make env" "$tmp/out" && ! grep -q compose-would-run "$tmp/out"'
check "gateway: then make env and make up go on, with nothing more to say of it" \
    eval 'mk new env $d && gone_said 0 && mk new up $d COMPOSE="echo compose-would-run" && gone_said 0 && grep -q "compose-would-run .* up -d" "$tmp/out" && without_gw'
step old gateway off MATRIX_GW=0 MUX=0
# iOS push: apns.p8 put there by hand, its settings given at every make env
d=apns.example.org
mk old env $d && touch "$(st old $d)/apushd/apns.p8"
run old apns -- APNS_KEY_ID=ABC123 APNS_TEAM_ID=TEAM42 IOS_BUNDLE=org.example.app
# a deployment from before the people directory was removed, and a line added by hand to tackygram/env
d=older.example.org
mk old env $d TACKYGRAM=1
echo "EJABBERD_MACRO_PEOPLE_COMPONENT={people.$d: {password: pabc}}" >> "$(st old $d)/secrets.env"
echo "TACKYGRAM_LOG=debug" >> "$(st old $d)/tackygram/env"
step old older again
step old older off TACKYGRAM=0

# a deployment of the 0.1 line: not taken on, not touched, unless the operator says it was moved
echo "--- line01: made by $OLD_01"
d=line01.example.org
mk old-01 env $d MUX=1 || { cat "$tmp/out"; check "line01: $OLD_01 makes it" false; }
copy "$(st old-01 $d)" "$(st new $d)"
before=$(masked "$(st new $d)" | cksum)
if mk new env $d; then r=taken; else r=refused; fi
sed 's/^/      /' "$tmp/out" | cut -c1-330 | head -2
check "line01: this tree's make env refuses a state directory of the 0.1 line, naming :0.1 and the page of the move" \
    eval '[ $r = refused ] && grep -q "deployment of the 0.1 line" "$tmp/out" && grep -q ":0.1" "$tmp/out" && grep -q "docs/move-from-0.1.md" "$tmp/out"'
check "line01: and leaves it as it was" [ "$(masked "$(st new $d)" | cksum)" = "$before" ]
check "line01: with MOVED_FROM_01=1 it is taken, PostgreSQL's settings written, the secrets kept" \
    eval 'mk new env $d MOVED_FROM_01=1 && grep -q "^EJABBERD_MACRO_AUTH_METHOD=\[sql, anonymous\]" "$(st new $d)/settings.env" &&
          [ "$(grep COMPONENT_SECRET "$(st new $d)/secrets.env")" = "$(grep COMPONENT_SECRET "$(st old-01 $d)/secrets.env")" ]'
check "line01: and the next make env needs no flag" mk new env $d

echo "--- refused by both, the state as it was"
refused() { # refused TREE DOMAIN SETTING...: make env fails, state/<domain> not changed
    local t=$1 d=$2 before; shift 2
    # a deployment that is there, as the old tree's is: started (no mark)
    rm -f "$(st "$t" "$d")/unstarted"
    before=$(masked "$(st "$t" "$d")" | cksum)
    ! mk "$t" env "$d" "$@" && [ "$(masked "$(st "$t" "$d")" | cksum)" = "$before" ]
}
both() {    # both OLDTREE DOMAIN: every line of stdin, settings, refused by OLDTREE (- for none) and by this tree
    local s t
    while IFS= read -r s; do
        for t in ${1#-} new; do
            eval "check \"\$t refuses \$s\" refused \$t $2 $s"
            [ "$t" != new ] || sed 's/^/      /' "$tmp/out"
        done
    done
}
d=refuse.example.org
for t in old new; do mk $t env $d MUX=1 TACKYGRAM=1; done
both old $d <<'LIST'
CERTS=dns
MUX=2
MODE=cluster
MODE=cluster NODE=10.0.0.2 CERTS=acme UPLOAD_DIR=/
TACKYGRAM_CALL_PORTS=50100-50199
TACKYGRAM_CALL_PORTS=49100-49160
TACKYGRAM_CALL_PORTS=3478-3478
TACKYGRAM_HTTPS_PORT=70000
TACKYGRAM_TEST_DC=yes
DELTAGRAM=1 LEGACY_MX='a b'
PUBLIC_PUSH=2
PUBLIC_PUSH_DENY=not_a_domain
UPLOAD_PORT=0
FCM_KEY=/nonexistent
SQL_HOST='a b'
SQL_PORT=70000
SQL_USER=1abc
SQL_SSL=2
SQL_PASSWORD='12 3'
NOFILE=many
ANONYMOUS_POW=x
LIST
# what OLD (master) did not know and so did not refuse
both - $d <<'LIST'
SERVER=prosody
SERVER=jabberd2
USER_INVITES=1
OPEN_REGISTRATION=1
PROTOCOLS=xmpp,matrix
LIST
d=refuse-p.example.org
for t in old-prosody new; do mk $t env $d SERVER=prosody; done
both old-prosody $d <<'LIST'
SERVER=ejabberd
MODE=cluster
NODE=10.0.0.1
SQL_POOL=5
USER_INVITES=2
REGISTRATION_TIMEOUT=soon
UPLOAD_URL=ftp://x
LIST

echo "--- the differences that are meant"
echo "$reasons" | sed 's/^/      /'
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
