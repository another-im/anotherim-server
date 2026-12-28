#!/usr/bin/env bash
# An existing deployment goes on: state directories as an older make env
# made them, taken on by this tree's make env, and the two compared file by
# file. No server, no container, no image (tests/compat/engine stands in
# for the engine's three small jobs). ~2 min.
#
#   tests/compat.sh       `make test-compat`
#
# OLD (default 202612.1, the first release) and OLD_2 (202612.2) are the trees the deployments are
# made by, every case with each; OLD_DATE (20261225.1) is an older one, whose deployment this
# tree refuses, as it does one of 0.1.x. Each is checked out into a temporary directory beside a copy of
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
# (commits, not tags: the tags of old releases go, their commits stay in master)
OLD=${OLD:-e51ab2411681}           # 202612.1
OLD_2=${OLD_2:-3dfc3f50813d}       # 202612.2
OLD_DATE=${OLD_DATE:-7ee5374730a7} # 20261225.1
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
tree "$OLD_2" "$tmp/old-2"
tree "$OLD_DATE" "$tmp/old-date"
mkdir "$tmp/new" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/new"
mkdir "$tmp/uploads"
cat > "$tmp/fcm.json" <<'JSON'
{"type": "service_account", "project_id": "example", "client_email": "push@example.iam.gserviceaccount.com",
 "private_key": "-----BEGIN PRIVATE KEY-----\nMIIB\n-----END PRIVATE KEY-----\n"}
JSON

mk() {      # mk TREE TARGET DOMAIN SETTING...: make TARGET there, quiet; its output in $tmp/out (old names for both trees: this one takes them)
    local t=$1 target=$2 d=$3; shift 3
    # (guests came with ROOMS=mux, and have a switch now)
    [ "$t" != new ] || case " $* " in *" ROOMS=mux "*) set -- "$@" GUESTS_ENABLED=1 ;; esac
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

# in_new_names: a compose.env on stdin in the settings' new names, as the frame reads an old one
in_new_names() { (here=$root state=; . "$root/scripts/frame.sh"; new_names); }
# explained FILE PATH: PATH, either tree's FILE, the differences that are meant
# taken out, each with its reason beside it.
explained() {
    local file=$2
    case $1 in
        # the settings' names (old-names); Openfire's HEAP is in ENV_VARS now, what goes with Apple's key is kept;
        # a cluster becomes whole again by itself, where nothing else is said
        compose.env) in_new_names | grep -v '^ENV_VARS=HEAP=\|^PUSH_APNS_\|^QUOTA_MESSAGES_GIVEN=\|^ENABLE_CLUSTER_REUNITE=1$' ;;
        # the settings' names in comments; without an API id of the operator's there was none, and now it is ours
        tackygram/env) sed '/^#/{s/WITH_//g;s/=yes/=1/;s/ TACKYGRAM=1/ TELEGRAM=1/}' | if grep -q '^# the API id is the default of this tree, ' "$file"; then sed '/^# the API id is the default of this tree, /d; s/^\(TG_API_ID\|TG_API_HASH\)=.*/\1=/'; else cat; fi ;;
        deltagram/env) sed '/^#/{s/WITH_//g;s/=yes/=1/;s/ DELTAGRAM=1/ MAIL=1/}' ;;
        # the further domains' MUX, written out where it took the first one's service
        compose.rooms.yaml) sed '/^# /d; /^    \(extends\|image\|depends_on\|environment\|restart\|ports\): /d; s/: !override$/:/; /^$/d' ;;
        compose.*.yaml) sed 's/^# \(.*\)MORE_DOMAINS/# \1DOMAINS/; s/(CLUSTER)/(CLUSTER_NODES)/' ;;
        # the quotas are always written, also those a deployment had without a line (1G and 128M)
        # the registration's settings, by their new names, in no order: what a deployment had is kept, and the new words
        # beside it are checked on their own (registration, below)
        settings.env) sed -E 's/^(EJABBERD_MACRO_)?POW_DIFFICULTY=/CAPTCHA_DIFFICULTY=/; s/^(EJABBERD_MACRO_)?REGISTRATION_TIMEOUT=/REGISTRATION_INTERVAL=/; s/^USER_INVITES=/INVITES_ENABLED=/; s/^(EJABBERD_MACRO_)?ANONYMOUS_POW=/GUESTS_DIFFICULTY=/' |
            grep -vE '^(EJABBERD_MACRO_)?(UPLOAD_QUOTA=1073741824|MESSAGE_QUOTA=134217728)$|^(REGISTRATION|REGISTRATION_VIA|CAPTCHA_ENABLED|GUESTS_ENABLED|EJABBERD_MACRO_BY_ADDRESS)=|^GUESTS_DIFFICULTY=(auto|6)$|^EJABBERD_MACRO_CLUSTER_REUNITE=true$' | { if grep -q '^XMPP_DOMAIN=.*' "$file" && grep -q '^TURN_IP=' "$file" || grep -q '^EJABBERD' "$file"; then grep -v '^INVITES_ENABLED=1$'; else grep -v '^CAPTCHA_DIFFICULTY=6$'; fi; } | sort ;;
        mux/env) sed 's/^\(# .*rewritten by every make env\))$/\1 MUX=1)/' ;;    # a comment: ROOMS=mux alone turns it on
        *) cat ;;
    esac < "$file"
}

same() {    # same A B: the two state directories hold the same files, modes and bytes
    local a=$1 b=$2 f ok=0
    diff <(cd "$a" && find . -printf '%P %m %y\n' | sort) <(cd "$b" && find . -printf '%P %m %y\n' | sort) || ok=1
    while IFS= read -r f; do
        [ -f "$b/$f" ] || continue
        diff -u --label "old/$f" --label "new/$f" <(explained "$f" "$a/$f") <(explained "$f" "$b/$f") || ok=1
    done < <(cd "$a" && find . -type f -printf '%P\n' | sort)
    return $ok
}
masked() {  # masked DIR: every file's lines, what is random in them replaced
    [ -d "$1" ] || return 0
    (cd "$1" && find . -type f ! -name 'dns.*zone' -printf '%P\n' | sort | while IFS= read -r f; do
        case $f in
            apushd/vapid.pem|apushd/register-*.key|tackygram/key|deltagram/key|deltagram/dkim.pem|deltagram/dkim.txt|certs/*)
                echo "$f: (random)" ;;
            # the lines sorted: the order secrets are first made in is no one's concern
            secrets.env|postgres.env|prosody.env|openfire.env|turn.env|apushd/settings.json|*/env)
                explained "$f" "$f" | sed -E 's/(password: |PASSWORD=|SECRET=|COOKIE=|KEY=|"componentKey": ")[A-Za-z0-9+\/=]+/\1(random)/g' | sort | sed "s|^|$f: |" ;;
            *) explained "$f" "$f" | sed "s|^|$f: |" ;;
        esac
    done; find . ! -name 'dns.*zone' -printf '%P %m %y\n' | sort)
}

not_old() { cmp "$1/compose.env" <(in_new_names < "$1/compose.env"); }

# step OLDTREE NAME WHAT SETTING...: both trees run make env on a copy of
# the state as OLDTREE has it, which is put back afterwards
step() {
    local old=$1 name=$2 what=$3 d=$2.example.org; shift 3
    copy "$(st "$old" "$d")" "$(st new "$d")"
    copy "$(st "$old" "$d")" "$tmp/keep"
    mk "$old" env "$d" "$@" || { cat "$tmp/out"; check "$name, $what: $old runs" false; }
    if mk new env "$d" "$@"; then check "$name, $what: no old name is left" not_old "$(st new "$d")"; check "$name, $what: the same files, modes and bytes" same "$(st "$old" "$d")" "$(st new "$d")"
    else cat "$tmp/out"; check "$name, $what: this tree runs" false; fi
    copy "$tmp/keep" "$(st "$old" "$d")"
}
# ways DOMAIN: how this tree's state says people come in
ways() { sed -n 's/^REGISTRATION=//p; s/^REGISTRATION_VIA=//p' "$(st new "$1")/settings.env" | paste -sd: -; }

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
    # (but for the comment on push.<domain>, whose public form is gone since 202612.2, and the settings' names in comments)
    zone() { sed '/^; push\./d; /^;/s/WITH_//g; /^;/s/TLS_CERTS/CERTS/g; /^;/s/=yes/=1/g' "$(st "$1" "$d")/dns.zone"; }
    check "$name, dns: the same zone" diff <(zone "$old") <(zone new)
    # fresh: what is there by hand (apns.p8) stays, the rest is made anew
    mkdir -p "$tmp/hand-$old-$name/apushd" && mv "$(st new "$d")/apushd/apns.p8" "$tmp/hand-$old-$name/apushd/" 2>/dev/null || :
    copy "$tmp/hand-$old-$name" "$(st new "$d")"
    # (a new one has no quotas, those from before had 1G and 128M)
    local q=(QUOTA_FILES=1G QUOTA_MESSAGES=128M)
    case " ${first[*]-} ${again[*]-} " in *UPLOAD_QUOTA=*|*QUOTA_FILES=*) q=(QUOTA_MESSAGES=128M) ;; esac
    case " ${first[*]-} ${again[*]-} " in *MESSAGE_QUOTA=*|*QUOTA_MESSAGES=*) unset 'q[-1]' ;; esac
    # (and on Prosody everybody may invite, where 202612.2 left it to the administrators)
    case " ${first[*]-} ${again[*]-} " in *INVITES*) ;; *" SERVER=prosody "*) q+=(INVITES_ENABLED=0) ;; esac
    if mk new env "$d" ${first[@]+"${first[@]}"} ${again[@]+"${again[@]}"} ${q[@]+"${q[@]}"}; then
        check "$name, fresh: the same files, modes and lines, the random values aside" \
            diff <(masked "$(st "$old" "$d")") <(masked "$(st new "$d")")
    else cat "$tmp/out"; check "$name, fresh: this tree runs" false; fi
}

# (DELTAGRAM=1 is in none of these: deltagram 0.1 is another shape than the
# 0.0.6 the older trees knew, a pod with a mail server; tests/component.sh
# has its cases)
for o in old old-2; do
echo "=== made by $([ $o = old ] && echo "$OLD" || echo "$OLD_2")"
run $o plain
run $o every TACKYGRAM=1 TG_API_ID=12345 TG_API_HASH=0123abcd TACKYGRAM_CALL_PORTS=50300-50349 TACKYGRAM_TEST_DC=1 \
    ROOMS=mux \
    PUSH_SERVICE=apushd CERTS=acme FCM_KEY="$tmp/fcm.json" \
    POW_DIFFICULTY=4 REGISTRATION_TIMEOUT=60 ANONYMOUS_POW=3 UPLOAD_PORT=6445 NOFILE=65536 TACKYGRAM_HTTPS_PORT=6444
run $o database SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1 SQL_PORT=6432 SQL_DATABASE=chat SQL_USER=chat SQL_SSL=1 SQL_POOL=20 ROOMS=mux
run $o first-node MODE=cluster NODE=10.0.0.1 ROOMS=mux "NODES=10.0.0.1 10.0.0.2" -- UPLOAD_DIR="$tmp/uploads"
run $o node MODE=cluster NODE=10.0.0.2 SEED=10.0.0.1 SQL_HOST=10.0.0.1 ERL_DIST_PORT=4371 TACKYGRAM=1 -- PARTS_HERE=1 UPLOAD_DIR="$tmp/uploads"
run $o domains "MORE_DOMAINS=b.example.org c.example.net" ROOMS=mux
run $o domains-muc "MORE_DOMAINS=b.example.org c.example.net" SQL_POOL=20
run $o prosody SERVER=prosody
run $o prosody-every SERVER=prosody TACKYGRAM=1 ROOMS=mux CERTS=acme USER_INVITES=1 PUSH_SERVICE=apushd \
    REGISTRATION_TIMEOUT=infinity ANONYMOUS_POW=2 SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1
run $o openfire SERVER=openfire
run $o openfire-every SERVER=openfire TACKYGRAM=1 ROOMS=mux CERTS=acme PUSH_SERVICE=apushd HEAP=1g \
    POW_DIFFICULTY=4 ANONYMOUS_POW=2 SQL_HOST=db.example.org SQL_PASSWORD=sEcret-1 SQL_POOL=20
# who may register: a deployment that is there keeps it and is told once, a new one goes by invitation
for s in ejabberd prosody openfire; do
    d=ways-$s.example.org want="restricted:invite captcha"; [ $s != prosody ] || want=restricted:invite
    mk $o env $d SERVER=$s; copy "$(st $o $d)" "$(st new $d)"; mk new env $d
    check "$s: registration stays as it was ($(ways $d)), and make env says so" eval '[ "$(ways $d)" = "$want" ] && grep -q "stays as it was: REGISTRATION=restricted REGISTRATION_VIA=" "$tmp/out"'
    mk new env $d
    check "$s: once" eval '[ "$(ways $d)" = "$want" ] && ! grep -q "stays as it was" "$tmp/out"'
    mk new env new-$o-$d SERVER=$s
    check "$s: a new deployment goes by invitation, with nothing to say" eval '[ "$(ways new-$o-$d)" = restricted:invite ] && ! grep -q REGISTRATION "$tmp/out"'
done
d=ways-openfire.example.org
mk $o env $d SERVER=openfire POW_DIFFICULTY=0; copy "$(st $o $d)" "$(st new $d)"; mk new env $d
sed 's/^/      /' "$tmp/out" | cut -c1-300
check "openfire without a proof of work: by invitation from now on, in words" \
    eval '[ "$(ways $d)" = restricted:invite ] && grep -qx CAPTCHA_ENABLED=0 "$(st new $d)/settings.env" && grep -q "It asked no proof of anybody" "$tmp/out"'
# guests: they stay where they came with ROOMS=mux, and are told of once; a new deployment has none
for s in ejabberd prosody openfire; do
    d=guests-$s.example.org
    mk $o env $d SERVER=$s ROOMS=mux MUX_WEB=https://im.example.net/; copy "$(st $o $d)" "$(st new $d)"; mk new env $d
    check "$s: the rooms' guests stay, and make env says so" \
        eval 'grep -qx GUESTS_ENABLED=1 "$(st new $d)/settings.env" && grep -qx GUESTS_DIFFICULTY=auto "$(st new $d)/settings.env" && grep -qx "MUX_WEB=https://im.example.net/" "$(st new $d)/mux/env" && grep -q "ENABLE_GUESTS=no shuts them out" "$tmp/out"'
    mk new env $d
    check "$s: once" eval 'grep -qx GUESTS_ENABLED=1 "$(st new $d)/settings.env" && ! grep -q ENABLE_GUESTS "$tmp/out"'
done
# iOS push: apns.p8 put there by hand, its settings given at every make env
d=apns.example.org
mk $o env $d && touch "$(st $o $d)/apushd/apns.p8"
run $o apns -- APNS_KEY_ID=ABC123 APNS_TEAM_ID=TEAM42 IOS_BUNDLE=org.example.app
# a line added by hand to tackygram/env
d=byhand.example.org
mk $o env $d TACKYGRAM=1
echo "TACKYGRAM_LOG=debug" >> "$(st $o $d)/tackygram/env"
step $o byhand again
step $o byhand off TACKYGRAM=0

# several domains: one list, the first in front, before compose reads it too
d=lists.example.org
mk $o env $d "MORE_DOMAINS=b.example.org c.example.net"; copy "$(st $o $d)" "$(st new $d)"
check "(the older tree made it with two domains more)" grep -qx "MORE_DOMAINS=b.example.org c.example.net" "$(st new $d)/compose.env"
mk new up $d COMPOSE="echo compose-would-run" || true
check "several domains: the first command that runs compose makes one list of them" \
    eval 'grep -qx "DOMAINS=$d,b.example.org,c.example.net" "$(st new $d)/compose.env" && ! grep -q MORE_DOMAINS "$(st new $d)/compose.env"'
rm -f "$(st new $d)/unstarted"
mk new env $d DOMAINS=$d,b.example.org || true
check "and one left out is refused, as before" eval 'grep -q "DOMAINS is fixed once a deployment has started.*with c.example.net taken out" "$tmp/out" && grep -qx "DOMAINS=$d,b.example.org,c.example.net" "$(st new $d)/compose.env"'

# ejabberd's uploads at each domain's own address: what the update changes there is said, once, also when gone.sh went before
d=hosts.example.org
mk $o env $d SERVER=ejabberd MORE_DOMAINS=b.example.org UPLOAD_URL=https://@HOST@:5443/files/; copy "$(st $o $d)" "$(st new $d)"
mk new up $d COMPOSE="echo compose-would-run" || true
mk new env $d || true
check "@HOST@ in UPLOAD_URL and several domains: make env says that the further ones' old links stop" grep -q "links its people sent before this update open no more" "$tmp/out"
mk new env $d || true
check "  and not a second time" eval '! grep -q "open no more" "$tmp/out"'

# a deployment nobody ran make env on yet: read as it is, and its compose.env in new names before compose reads it
d=names.example.org
mk $o env $d MODE=cluster NODE=10.0.0.1 CERTS=files UPLOAD_DIR="$tmp/uploads" TACKYGRAM=1 PUSH_SERVICE= NOFILE=65536; copy "$(st $o $d)" "$(st new $d)"
before=$(cksum < "$(st new $d)/compose.env")
mk new show $d
check "make show reads old names, and writes nothing" \
    eval 'grep -q "ENABLE_CLUSTER *yes: node 10.0.0.1" "$tmp/out" && grep -q "WITH_PUSH *no" "$tmp/out" && grep -q "WITH_TELEGRAM=yes" "$tmp/out" && [ "$(cksum < "$(st new $d)/compose.env")" = "$before" ]'
mk new down $d COMPOSE="echo compose-would-run"
check "make down writes them anew first, once, and says so" \
    eval 'grep -q "new names now" "$tmp/out" && not_old "$(st new $d)" && grep -qx CLUSTER_NODE=10.0.0.1 "$(st new $d)/compose.env" && grep -qx SERVER_NOFILE=65536 "$(st new $d)/compose.env" && mk new down $d COMPOSE="echo compose-would-run" && ! grep -q "new names" "$tmp/out"'
done

# a deployment from before 202612.1: not taken on, not touched
for t in 01 date; do
    d=line$t.example.org
    echo "--- line$t: made by $OLD_DATE$([ $t = date ] || echo ", with the logins of 0.1.x")"
    mk old-date env $d MUX=1 || { cat "$tmp/out"; check "line$t: the older tree makes it" false; }
    # (0.1.x is no history of ours to build on: its accounts in Mnesia are what it is known by)
    [ $t = date ] || sed -i "s/^EJABBERD_MACRO_AUTH_METHOD=.*/EJABBERD_MACRO_AUTH_METHOD=mnesia/" "$(st old-date $d)/settings.env"
    copy "$(st old-date $d)" "$(st new $d)"
    before=$(masked "$(st new $d)" | cksum)
    if mk new env $d; then r=taken; else r=refused; fi
    sed 's/^/      /' "$tmp/out" | cut -c1-330 | head -2
    check "line$t: make env refuses it, naming the release to go to first" eval '[ $r = refused ] && grep -q "Go to 202612.1 first" "$tmp/out"'
    if mk new up $d COMPOSE="echo compose-would-run"; then r=taken; else r=refused; fi
    check "line$t: and so does make up, before compose" eval '[ $r = refused ] && grep -q "Go to 202612.1 first" "$tmp/out" && ! grep -q "compose-would-run.* up" "$tmp/out"'
    check "line$t: it is left as it was" [ "$(masked "$(st new $d)" | cksum)" = "$before" ]
done

# one of the two releases before 0.1.0, by their own trees: in mnesia as well, and 202612.1 would not see it
for t in ab370041 16ac0bfd; do
    d=line$t.example.org
    tree $t "$tmp/old-$t"; mk old-$t env $d || { cat "$tmp/out"; check "$t: the older tree makes it" false; }
    copy "$(st old-$t $d)" "$(st new $d)"; before=$(masked "$(st new $d)" | cksum)
    for x in env up; do
        if mk new $x $d COMPOSE="echo compose-would-run"; then r=taken; else r=refused; fi
        [ $x = up ] || sed 's/^/      /' "$tmp/out" | cut -c1-400 | head -2
        check "$(git -C "$root" log -1 --format=%cs $t), before 0.1.0: make $x refuses it, and sends nobody to 202612.1" \
            eval '[ $r = refused ] && grep -q "Do NOT run 202612.1 on it" "$tmp/out" && ! grep -q "Go to 202612.1\|compose-would-run.* up" "$tmp/out"'
    done
    check "  it is left as it was" [ "$(masked "$(st new $d)" | cksum)" = "$before" ]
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
TACKYGRAM_TEST_DC=perhaps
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
