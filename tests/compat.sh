#!/usr/bin/env bash
# An existing deployment goes on: state directories as an older make env
# made them, taken on by this tree's make env, and the two compared file by
# file. No server, no container, no image (tests/compat/engine stands in
# for the engine's three small jobs). ~1 min.
#
#   tests/compat.sh       `make test-compat`
#
# OLD (default 202612.1, the first release) is the tree the deployments are
# made by; OLD_01 (v0.1.1) and OLD_DATE (20261225.1) are older ones, whose
# deployments this tree refuses. Each is checked out into a temporary directory beside a copy of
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
# the same modes and bytes. A difference that is meant is taken out in
# `explained` below, with its reason beside it. Anything else is a FAIL, shown as a diff. Then: what
# OLD refuses, this tree refuses too, leaving the state as it was.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
OLD=${OLD:-202612.1}
OLD_01=${OLD_01:-v0.1.1}
OLD_DATE=${OLD_DATE:-20261225.1}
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
tree "$OLD_01" "$tmp/old-01"
tree "$OLD_DATE" "$tmp/old-date"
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
        "$@" > "$tmp/out" 2>&1   # (every image named: the defaults move with the releases)
}
st() {      # st TREE DOMAIN: its state directory
    echo "$tmp/$1/state/$2"
}
copy() {    # copy FROM TO: TO is a copy of the directory FROM, whatever it was
    [ ! -e "$2" ] || { mv "$2" "$tmp/gone.$$" && (cd "$tmp" && rm -rf -- "gone.$$"); }
    mkdir -p "$(dirname "$2")" && cp -a "$1" "$2"
}

# explained FILE: this tree's FILE on stdin, the differences that are meant
# taken out, each with its reason beside it. 
explained() {
    case $1 in
        mux/env) sed 's/^\(# .*rewritten by every make env\))$/\1 MUX=1)/' ;;    # a comment: ROOMS=mux alone turns it on
        *) cat ;;
    esac
}

same() {    # same A B: the two state directories hold the same files, modes and bytes
    local a=$1 b=$2 f ok=0
    diff <(cd "$a" && find . -printf '%P %m %y\n' | sort) <(cd "$b" && find . -printf '%P %m %y\n' | sort) || ok=1
    while IFS= read -r f; do
        [ -f "$b/$f" ] || continue
        diff -u --label "old/$f" --label "new/$f" "$a/$f" <(explained "$f" < "$b/$f") || ok=1
    done < <(cd "$a" && find . -type f -printf '%P\n' | sort)
    return $ok
}
masked() {  # masked DIR: every file's lines, what is random in them replaced
    [ -d "$1" ] || return 0
    (cd "$1" && find . -type f ! -name dns.zone -printf '%P\n' | sort | while IFS= read -r f; do
        case $f in
            apushd/vapid.pem|apushd/register-*.key|tackygram/key|deltagram/key|deltagram/dkim.pem|deltagram/dkim.txt|certs/*)
                echo "$f: (random)" ;;
            # the lines sorted: the order secrets are first made in is no one's concern
            secrets.env|postgres.env|prosody.env|openfire.env|turn.env|apushd/settings.json|*/env)
                explained "$f" < "$f" | sed -E 's/(password: |PASSWORD=|SECRET=|COOKIE=|KEY=|"componentKey": ")[A-Za-z0-9+\/=]+/\1(random)/g' | sort | sed "s|^|$f: |" ;;
            *) explained "$f" < "$f" | sed "s|^|$f: |" ;;
        esac
    done; find . ! -name dns.zone -printf '%P %m %y\n' | sort)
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
    step "$old" "$name" off TACKYGRAM=0 DELTAGRAM=0 PUSH_SERVICE=apushd \
        ${again[@]+"${again[@]}"}
    copy "$(st "$old" "$d")" "$(st new "$d")"
    for t in "$old" new; do
        mk "$t" dns "$d" IP6=$IP6 ${first[@]+"${first[@]}"} || { cat "$tmp/out"; check "$name: make dns in $t" false; }
    done
    # (but for the comment on push.<domain>, whose public form is gone since 202612.2)
    check "$name, dns: the same zone" diff <(grep -v '^; push\.' "$(st "$old" "$d")/dns.zone") <(grep -v '^; push\.' "$(st new "$d")/dns.zone")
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
    DELTAGRAM=1 LEGACY_MX=mx.example.net:25 "SMARTHOST=smtp.example.net:587 gw:pass" ROOMS=mux \
    PUSH_SERVICE=apushd CERTS=acme FCM_KEY="$tmp/fcm.json" \
    POW_DIFFICULTY=4 REGISTRATION_TIMEOUT=60 ANONYMOUS_POW=3 UPLOAD_PORT=6445 NOFILE=65536 TACKYGRAM_HTTPS_PORT=6444
run old database SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1 SQL_PORT=6432 SQL_DATABASE=chat SQL_USER=chat SQL_SSL=1 SQL_POOL=20 ROOMS=mux
run old first-node MODE=cluster NODE=10.0.0.1 ROOMS=mux "NODES=10.0.0.1 10.0.0.2" -- UPLOAD_DIR="$tmp/uploads"
run old node MODE=cluster NODE=10.0.0.2 SEED=10.0.0.1 SQL_HOST=10.0.0.1 ERL_DIST_PORT=4371 TACKYGRAM=1 -- PARTS_HERE=1 UPLOAD_DIR="$tmp/uploads"
run old prosody SERVER=prosody
run old prosody-every SERVER=prosody TACKYGRAM=1 DELTAGRAM=1 LEGACY_MX=mx.example.net:25 ROOMS=mux CERTS=acme USER_INVITES=1 PUSH_SERVICE=apushd \
    REGISTRATION_TIMEOUT=infinity ANONYMOUS_POW=2 SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1
run old openfire SERVER=openfire
run old openfire-every SERVER=openfire TACKYGRAM=1 DELTAGRAM=1 ROOMS=mux CERTS=acme PUSH_SERVICE=apushd HEAP=1g \
    POW_DIFFICULTY=4 ANONYMOUS_POW=2 SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1 SQL_POOL=20
# iOS push: apns.p8 put there by hand, its settings given at every make env
d=apns.example.org
mk old env $d && touch "$(st old $d)/apushd/apns.p8"
run old apns -- APNS_KEY_ID=ABC123 APNS_TEAM_ID=TEAM42 IOS_BUNDLE=org.example.app
# a line added by hand to tackygram/env
d=byhand.example.org
mk old env $d TACKYGRAM=1
echo "TACKYGRAM_LOG=debug" >> "$(st old $d)/tackygram/env"
step old byhand again
step old byhand off TACKYGRAM=0

# a deployment from before 202612.1: not taken on, not touched
for t in 01 date; do
    d=line$t.example.org
    echo "--- line$t: made by $(eval "echo \$OLD_$(echo $t | tr a-z A-Z)")"
    mk old-$t env $d MUX=1 || { cat "$tmp/out"; check "line$t: the older tree makes it" false; }
    copy "$(st old-$t $d)" "$(st new $d)"
    before=$(masked "$(st new $d)" | cksum)
    if mk new env $d; then r=taken; else r=refused; fi
    sed 's/^/      /' "$tmp/out" | cut -c1-330 | head -2
    check "line$t: make env refuses it, naming the release to go to first" eval '[ $r = refused ] && grep -q "Go to 202612.1 first" "$tmp/out"'
    if mk new up $d COMPOSE="echo compose-would-run"; then r=taken; else r=refused; fi
    check "line$t: and so does make up, before compose" eval '[ $r = refused ] && grep -q "Go to 202612.1 first" "$tmp/out" && ! grep -q "compose-would-run.* up" "$tmp/out"'
    check "line$t: it is left as it was" [ "$(masked "$(st new $d)" | cksum)" = "$before" ]
done

echo "--- refused by both, the state as it was"
refused() { # refused TREE DOMAIN SETTING...: make env fails, state/<domain> not changed
    local t=$1 d=$2 before; shift 2
    # a deployment that is there, as the old tree's is: started (no mark)
    rm -f "$(st "$t" "$d")/unstarted"
    before=$(masked "$(st "$t" "$d")" | cksum)
    ! mk "$t" env "$d" "$@" && [ "$(masked "$(st "$t" "$d")" | cksum)" = "$before" ]
}
both() {    # both OLDTREE DOMAIN: every line of stdin, settings, refused by OLDTREE and by this tree
    local s t
    while IFS= read -r s; do
        for t in $1 new; do
            eval "check \"\$t refuses \$s\" refused \$t $2 $s"
            [ "$t" != new ] || sed 's/^/      /' "$tmp/out"
        done
    done
}
d=refuse.example.org
for t in old new; do mk $t env $d ROOMS=mux TACKYGRAM=1; done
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
PUSH_SERVICE=2
UPLOAD_PORT=0
FCM_KEY=/nonexistent
SQL_HOST='a b'
SQL_PORT=70000
SQL_USER=1abc
SQL_SSL=2
SQL_PASSWORD='12 3'
NOFILE=many
ANONYMOUS_POW=x
SERVER=prosody
SERVER=jabberd2
USER_INVITES=1
PROTOCOLS=xmpp,matrix
LIST
d=refuse-p.example.org
for t in old new; do mk $t env $d SERVER=prosody; done
both old $d <<'LIST'
SERVER=ejabberd
MODE=cluster
NODE=10.0.0.1
SQL_POOL=5
USER_INVITES=2
REGISTRATION_TIMEOUT=soon
UPLOAD_URL=ftp://x
LIST

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
