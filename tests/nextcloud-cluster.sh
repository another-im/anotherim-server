#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# Nextcloud beside a cluster: the three nodes of tests/compose.cluster-test.yaml
# and one Nextcloud, as make env ENABLE_CLUSTER=1 WITH_NEXTCLOUD=1 makes it on
# the host with ENABLE_CLUSTER_PARTS=1, its files in an S3 store elsewhere (Garage).
#
#   tests/nextcloud-cluster.sh [IMAGE]     `make test-nextcloud-cluster`
#
# APUSHD_IMAGE, NEXTCLOUD_SIGNIN_IMAGE. Checked: ann signs in and stores a file;
# the node the sign-in program asked is killed: somebody who has never signed in
# does, within a minute, and ann's file is whole; that node back and the two
# others stopped: signing in goes on; all three away: 503, no wrong password; one
# back: again; a wrong password is wrong on every node; the node that is asked
# loses its database: who has never signed in does, a wrong password stays wrong. No port on the host.
# The one limit with the files sent in chats: what is sent through any node counts in Nextcloud and the reverse, sent through
# two at once too; the numbers, in the directory of the uploads, are given out by no node; the node that puts them right
# is killed, and another does. BOARD=1: this alone.
# KEEP=1 leaves it up. ~8 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=nc3.test
. "$here/cluster-rig.sh"
: "${NEXTCLOUD_SIGNIN_IMAGE:?}"
GARAGE_IMAGE=${GARAGE_IMAGE:-docker.io/dxflrs/garage:v2.1.0}
t=$work/t ncstate=$work/t/state/$DOMAIN
# Nextcloud's own project, from a copy of the tree: the deployment's files of the one host
nc() { (cd "$t" && COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME-nc COMPOSE_PROFILES= COMPOSE_FILE=components/nextcloud/compose.yaml:components/nextcloud/s3.yaml:$ncstate/compose.nodes.yaml:$ncstate/rig.yaml \
    $COMPOSE --project-directory . --env-file "$ncstate/compose.env" "$@"); }
cleanup() {
    if [ "${KEEP:-0}" != 1 ]; then
        [ ! -f "$ncstate/rig.yaml" ] || nc down -v >/dev/null 2>&1 || true
        rm -rf "$t" 2>/dev/null || as_root rm -rf "$t" 2>/dev/null || true
    fi
    rig_cleanup
}
on_exit cleanup
mkdir "$t" "$work/up" && chmod 0777 "$work/up" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$t"
printf 'KEYNAME\nits-secret\n' > "$work/key"
cluster_env() { # cluster_env DOMAIN SETTING...: make env as on a host of the cluster
    local d=$1; shift
    make -C "$t" --no-print-directory -s env DOMAIN=$d IP=$IP ENGINE="$ENGINE" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
        ENABLE_CLUSTER=1 SQL_HOST=192.0.2.9 UPLOAD_DIR="$work/up" WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="$NEXTCLOUD_SIGNIN_IMAGE" \
        S3_ENDPOINT=http://far:3900 S3_REGION=garage NEXTCLOUD_S3_BUCKET=its-files NEXTCLOUD_S3_KEY_FILE="$work/key" QUOTA_FILES=10M "$@" 2>&1
}
# the nodes' addresses are known once they run, and they need the board before: another domain's make env makes it
out=$(cluster_env first.test CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 ENABLE_CLUSTER_PARTS=0) || { echo "$out"; exit 1; }
board=$work/up/.board
check "make env makes the board in the directory of the uploads, on a host without Nextcloud too" [ -d "$board/used/cloud" ]
files=$(sed -n 's/^COMPOSE_FILE=//p' "$t/state/first.test/compose.env")
check "and has the server take it there, and Nextcloud not" eval '[[ $files == *components/nextcloud/ejabberd.yaml:components/nextcloud/ejabberd-cluster.yaml* && $files != *components/nextcloud/compose.yaml* ]]'
{ echo services:; for n in 1 2 3; do
    echo "  ejabberd$n:"; sed -n '/^    volumes:/,$p' components/nextcloud/ejabberd.yaml | sed "s#\${FILES_BOARD:?}#$board#"; echo "      - $work/up:/opt/ejabberd/upload:z"
    sed -n '/^      - /p' components/nextcloud/ejabberd-cluster.yaml | sed 's#\./state/${DOMAIN:?}/#'"$t/state/first.test/#"
done; } > "$work/board.yaml"
export COMPOSE_FILE=$COMPOSE_FILE:$work/board.yaml
# the nodes keep their addresses over a restart, as hosts do: Nextcloud is told them once
sub=10.$((100 + $$ % 100)).$(($$ / 100 % 250))
{ echo "networks: {default: {ipam: {config: [{subnet: $sub.0/24}]}}}"; echo "services:"
  for n in 1 2 3; do echo "  ejabberd$n: {networks: {default: {ipv4_address: $sub.10$n}}}"; done; } > "$work/addresses.yaml"
export COMPOSE_FILE=$COMPOSE_FILE:$work/addresses.yaml
rig_env QUOTA_FILES=10M
rig_up
accounts ann bob carol dave erin gil uma vic >/dev/null
addr() { "$ENGINE" inspect --format "{{(index .NetworkSettings.Networks \"$net\").IPAddress}}" "$(box "$1")"; }
a1=$(addr 1) a2=$(addr 2) a3=$(addr 3)
node_of() { case $1 in $a1) echo 1 ;; $a2) echo 2 ;; $a3) echo 3 ;; esac; }

key=GK$(openssl rand -hex 12) secret=$(openssl rand -hex 32)
printf '%s\n%s\n' "$key" "$secret" > "$work/key"
out=$(cluster_env $DOMAIN CLUSTER_NODE="$a1" CLUSTER_NODES="$a1 $a2 $a3" TLS_CA_BUNDLE="$state/certs/server.pem") || { echo "$out"; exit 1; }
check "make env gives the sign-in program the three nodes" eval '[ "$(grep -c "nodes:" "$ncstate/compose.nodes.yaml")" = 3 ] && grep -qx NEXTCLOUD_ASKS=nodes:5222 "$ncstate/compose.env"'
printf '%s\n' 'metadata_dir = "/m"' 'data_dir = "/d"' 'db_engine = "sqlite"' 'replication_factor = 1' 'rpc_bind_addr = "[::]:3901"' \
    "rpc_secret = \"$(openssl rand -hex 32)\"" '[s3_api]' 's3_region = "garage"' 'api_bind_addr = "[::]:3900"' > "$ncstate/garage.toml"
cat > "$ncstate/rig.yaml" <<EOF
services:
  nextcloud: {ports: !reset [], cpus: 1}
  nextcloud-cron: {cpus: 0.3}
  nextcloud-db: {cpus: 0.5}
  far: {image: '$GARAGE_IMAGE', networks: [nextcloud], tmpfs: [/m, /d], volumes: ['$ncstate/garage.toml:/etc/garage.toml:ro,z'], cpus: 0.5}
networks:
  default: {name: '$net', external: true}      # where the nodes are: the private network between the hosts
EOF
nc up -d far >"$work/nc.log" 2>&1 || { cat "$work/nc.log"; exit 1; }
garage() { nc exec -T far /garage "$@"; }
wait_for 60 eval 'garage status >/dev/null 2>&1' || { nc logs far; exit 1; }
{ garage layout assign -z here -c 1G "$(garage node id -q | cut -d@ -f1)" && garage layout apply --version 1 && garage key import --yes "$key" "$secret" -n nextcloud &&
    garage bucket create its-files && garage bucket allow --read --write its-files --key "$key"; } >"$work/far.log" 2>&1 || { cat "$work/far.log"; exit 1; }
nc up -d >"$work/nc.log" 2>&1 || { tail -n 20 "$work/nc.log"; exit 1; }
cloud() { # cloud PERSON PASSWORD METHOD PATH [CURL-ARG...]: from Nextcloud's own container: the body, then a line with the status
    local u=$1 pw=$2 m=$3 p=$4; shift 4
    nc exec -T nextcloud curl -s -m 40 -w '\n%{http_code}' -H "Host: cloud.$DOMAIN" -H 'X-Forwarded-Proto: https' \
        -X "$m" -u "$u@$DOMAIN:$pw" "$@" "http://localhost/remote.php/dav/files/$u@$DOMAIN/$p" 2>/dev/null || true
}
code() { cloud "$@" | tail -n 1; }
enters() { [ "$(code "$1" "secret-$1" PROPFIND '')" = 207 ]; }
whole() { [ "$(cloud ann secret-ann GET note.txt)" = $'a note\n200' ]; }
wait_for 300 eval 'nc exec -T nextcloud curl -s -H "Host: cloud.$DOMAIN" http://localhost/status.php 2>/dev/null | grep "\"installed\":true,\"maintenance\":false" >/dev/null' ||
    { nc logs --tail 40 nextcloud nextcloud-signin; exit 1; }
check "ann signs in" wait_for 30 enters ann
check "and stores a file" [ "$(code ann secret-ann PUT note.txt -d 'a note')" = 201 ]

# --- one limit with the files sent in chats
M=1048576
name() { printf %s "$1@$DOMAIN" | od -An -tx1 | tr -d ' \n'; }
says() { local v; v=$(as_root readlink "$board/$1/$(name "$2")" 2>/dev/null || echo missing); [ $# = 3 ] || { echo "$v"; return; }; [ "$v" = "$3" ]; }
slots() { # slots NODE PERSON ITEM...
    local n=$1 u=$2; shift 2
    out=$(x slots ejabberd$n 5223 "$u@$DOMAIN" "secret-$u" upload.$DOMAIN http://ejabberd$n:5445 "$@" 2>&1 || true); sed "s/^/      ejabberd$n: /" <<<"$out"
}
matches() { grep -qE -- "$1" <<<"$out"; }
size() { nc exec -T nextcloud sh -c "head -c $1 /dev/urandom > /tmp/f"; }
one_limit() {
    local n g p q
    slots 2 uma $((3 * M)); check "uma sends 3 MiB through node 2" has "3145728: put 201"
    check "and signs in to Nextcloud" enters uma
    check "within a minute it knows her 3 MiB" wait_for 75 says used/chat uma 3145728
    size $((6 * M)); check "6 MiB there fit" [ "$(code uma secret-uma PUT six.bin -T /tmp/f)" = 201 ]
    size $((2 * M)); check "2 MiB more do not" [ "$(code uma secret-uma PUT two.bin -T /tmp/f)" = 507 ]
    for n in 1 3; do
        slots $n uma $((2 * M))
        check "nor through node $n, and it says where they are" has "2097152: error resource-constraint wait (Your storage for files on this server is full (10 MiB: chats 3 MiB, Nextcloud 6 MiB))"
    done
    # through two nodes at once: one number, the right one
    enters vic || true; wait_for 75 says used/chat vic 0 || true
    slots 1 vic "4*$M" > "$work/v1" & p=$!; slots 3 vic "4*$M" > "$work/v3" & q=$!; wait $p $q || true; cat "$work/v1" "$work/v3"
    check "8 MiB sent through two nodes at once are 8 MiB on the board" says used/chat vic 8388608
    # a limit set at one node is there for all, and no node gives the numbers out
    on 3 account_quota_set uma $DOMAIN files 20M no >/dev/null
    check "a limit of her own, set at node 3, holds in Nextcloud at once" [ "$(code uma secret-uma PUT two.bin -T /tmp/f)" = 201 ]
    as_root sh -c "echo no upload > '$board/limit/plain'"      # what a link there never is: something to give out
    p=$("$ENGINE" exec "$(box 1)" sh -c 'cd /opt/ejabberd/upload && ls -d [0-9a-f]*/*/* | head -n 1')
    g=$(for q in "$p" .board/limit/plain; do for n in 1 2 3; do
        "$ENGINE" exec "$(box $n)" curl -s -o /dev/null -w '%{http_code} ' -H "Host: upload.$DOMAIN" "http://127.0.0.1:5445/files/$q" || true; done; done)
    echo "      a file somebody sent, and one on the board, asked of each node: $g"
    check "no node gives out what is on the board" eval 'says limit uma 20971520 && [ "$g" = "200 200 200 404 404 404 " ]'
    check "nor sees it where the uploads are" eval '[ -z "$("$ENGINE" exec "$(box 1)" ls -A /opt/ejabberd/upload/.board)" ]'
    # the node that puts the numbers right (the first by name) is killed
    as_root ln -sfn spoilt "$board/used/chat/$(name uma)"
    kill_node 1; n=$SECONDS
    check "node 1 is killed: another puts a spoilt number right" wait_for 90 says used/chat uma 3145728
    echo "      after $((SECONDS - n)) s"
    slots 2 uma $((9 * M + 1)) $((9 * M)); check "and the limit holds, to the byte" eval 'matches "9437185: error resource-constraint" && has "9437184: put 201"'
    start_node 1; wait_for 120 all_three || true
    sleep 5
    # (with the lines after each, where the reason of a process that ended stands)
    out=$(for n in 1 2 3; do "$ENGINE" logs "$(box $n)" 2>&1 | grep -aE -A 15 '\[(error|critical|warning)\].*mod_account_quota' || true; done); [ -z "$out" ] || sed 's/^/      /' <<<"$out"
    check "no error of it in the nodes' logs" [ -z "$out" ]
}
if [ "${BOARD:-0}" = 1 ]; then
    one_limit
    [ $fail = 0 ] && echo "all checks pass" || { nc logs --tail 40 nextcloud; echo "some checks FAILED"; }
    exit $fail
fi

# whom the sign-in program asks
asked_by() { # asked_by PERSON: the node their first sign-in goes to, by ejabberd's own log
    local n
    enters "$1" || return 0
    for n in 1 2 3; do [ "$("$ENGINE" logs "$(box $n)" 2>&1 | grep -c "authentication for $1@$DOMAIN" || true)" = 0 ] || { echo $n; return 0; }; done
}
at=$(asked_by bob); echo "      bob's password was asked of node ${at:-?}"
check "one node was asked" eval '[[ "$at" =~ ^[123]$ ]]'
at=${at:-1} o1=$((at % 3 + 1)) o2=$(((at + 1) % 3 + 1))
kill_node "$at"; s=$SECONDS
check "it is killed: carol, who has never signed in, does" wait_for 60 enters carol
echo "      after $((SECONDS - s)) s"
check "and ann's file is whole" whole
check "a wrong password is wrong, not a failure" [ "$(code dave wrong PROPFIND '')" = 401 ]
start_node "$at"; wait_for 120 all_three || true
check "(it has the address it had)" [ "$(addr "$at")" = "$sub.10$at" ]
stop_node "$o1" & sp=$!; stop_node "$o2"; wait $sp || true
check "it is back and the two others are stopped: dave signs in" wait_for 60 enters dave
stop_node "$at"
check "all three away: erin is told to come later (503)" [ "$(code erin secret-erin PROPFIND '')" = 503 ]
start_node "$at"; start_node "$o1"; start_node "$o2"
wait_for 90 eval 'sick=$(asked_by erin); [ -n "$sick" ]' || true
check "they are back: she signs in" [ -n "${sick:-}" ]
# the node that is asked first, without its database: the name leads nowhere, and what it had open is closed. (All
# three have started since the accounts were made, so none knows a password by heart but erin's.)
sick=${sick:-1}
direct() { x send "ejabberd$sick" 5223 "$1@$DOMAIN" "secret-$1" "ann@$DOMAIN" hello 2>&1; }      # `at TIME` once they are in
before=no; out=$(direct dave || true); ! grep "^at " <<<"$out" >/dev/null || before=yes
"$ENGINE" exec -u 0 "$(box "$sick")" sh -c 'cp /etc/hosts /tmp/hosts; echo "127.0.0.1 postgres" > /etc/hosts; cat /tmp/hosts >> /etc/hosts'
sql "select pg_terminate_backend(pid) from pg_stat_activity where client_addr = '$(addr "$sick")'" >/dev/null
sleep 3
out=$(direct gil || true); echo "      node $sick, asked directly: $(tail -n 1 <<<"$out" | cut -c1-150)"
check "node $sick has lost its database and lets nobody new in, right password or not" eval '[ "$before" = yes ] && ! grep "^at " <<<"$out" >/dev/null'
check "gil, who has never signed in, does all the same" wait_for 20 enters gil
check "and a wrong password is wrong" [ "$(code carol wrong PROPFIND '')" = 401 ]
"$ENGINE" exec -u 0 "$(box "$sick")" sh -c 'cat /tmp/hosts > /etc/hosts'
check "and ann's file is whole" whole
one_limit
[ $fail = 0 ] || nc logs --tail 40 nextcloud-signin nextcloud
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
