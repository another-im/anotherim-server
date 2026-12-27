#!/usr/bin/env bash
# What `migrate.sh undo` takes away of an import that was broken off, and what
# it must not: another project's containers, anything at all when the project's
# name is lost or the engine does not answer, a database of somebody's own. The
# engine is a stand-in that writes down what it is told. No container.
#
#   tests/migrate-undo.sh      `make test-migrate-undo`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
W=$(mktemp -d)
on_exit 'rm -rf -- "$W"'
mkdir "$W/tree" "$W/pr"
tar -cf - -C "$root" --exclude=./.git --exclude=./state . | tar -xf - -C "$W/tree"
cd "$W/tree"
export W
# have: a line "KIND ID PROJECT" for each thing. An empty project's name finds everything, as with Podman 6.
# away: from this call on it does not answer
cat > "$W/engine" <<'S'
#!/usr/bin/env bash
echo "$*" >> "$W/told"
[ ! -s "$W/away" ] || [ "$(wc -l < "$W/told")" -lt "$(cat "$W/away")" ] || { echo "Cannot connect to the engine" >&2; exit 125; }
case $1 in ps) kind=container ;; volume|network) kind=$1; shift ;; rm) kind=container ;; *) exit 0 ;; esac
case $1 in
    ps|ls) for p in "$@"; do case $p in label=com.docker.compose.project=*) p=${p##*=}; awk -v k=$kind -v p="$p" '$1 == k && (p == "" || $3 == p) { print $2 }' "$W/have" ;; esac; done ;;
    rm) for i in "$@"; do :; done; grep -v "^$kind $i " "$W/have" > "$W/have.new" || true; mv "$W/have.new" "$W/have" ;;
esac
S
chmod +x "$W/engine"
s=state/red.example
env SERVER=ejabberd ENGINE="$ENGINE" DOMAIN=red.example IP=192.0.2.1 IMAGE_DEFAULT=x/s:1 APUSHD_IMAGE_DEFAULT=x/a:1 TURN_IMAGE=x/t:1 POSTGRES_IMAGE=x/p:1 REGISTRY=r.example/x scripts/env.sh > "$W/out" 2>&1 || { cat "$W/out"; exit 1; }
project=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' $s/compose.env)
cp -a $s "$W/kept"
others=$'container c9 another\nvolume v9 another\nnetwork n9 another'
# begin: an import that was killed: its mark and its things, and another project's beside them
begin() {
    rm -rf $s; cp -a "$W/kept" $s; : > "$W/told"; : > "$W/away"
    printf '%s\n' "$project" 999999999 "the PostgreSQL of this deployment" > $s/importing; mkdir $s/old-files
    printf '%s\n' "container c1 $project" "container c2 $project" "volume v1 $project" "network n1 $project" "$others" > "$W/have"
    cp "$W/have" "$W/had"
}
undo() { env -u COMPOSE_PROJECT_NAME ENGINE="$W/engine" DOMAIN=red.example migrate/migrate.sh undo > "$W/out" 2>&1; }
untouched() { cmp -s "$W/had" "$W/have" && ! grep -qE '(^| )rm ' "$W/told" && [ -e $s/importing ] && [ -d $s/old-files ]; }

begin
check "the import's own go, and its mark" eval 'undo && [ ! -e $s/importing ] && [ ! -e $s/old-files ] && grep -q "is taken away again" "$W/out"'
check "another project's stay" [ "$(cat "$W/have")" = "$others" ]

echo "--- another database is named after the import broke off"
begin; cp -a $s "$W/before"
e() { make --no-print-directory -s "$@" DOMAIN=red.example IP=192.0.2.1 ENGINE="$ENGINE" > "$W/out" 2>&1; }
check "make env SQL_HOST=... is refused, and says whose import it was" eval '! e env SQL_HOST=b.example SQL_PASSWORD=x && grep -q "was broken off (compose.s project $project)" "$W/out"'
check "so is make env with nothing new" eval '! e env && grep -q "was broken off" "$W/out"'
check "nothing was written" diff -r "$W/before" $s
check "make up is refused" eval '! e up && grep -q "was broken off" "$W/out"'
# (and were it written there by hand)
sed -i 's/^\(EJABBERD_MACRO_SQL_HOST\)=.*/\1=b.example/' $s/settings.env; rm -f $s/postgres.env
check "the undo speaks to no database" eval 'undo && ! grep -qE "^(run|exec|compose)|b.example" "$W/told" && [ "$(cat "$W/have")" = "$others" ]'
for c in setup env; do
    check "make $c IMPORT=... SQL_HOST=...: one sentence, and nothing written" eval '! make --no-print-directory -s $c IMPORT="$W/pr" SQL_HOST=b.example SQL_PASSWORD=x DOMAIN=new.example IP=192.0.2.1 ADMIN_PASSWORD=long-secret-word ENGINE="$ENGINE" > "$W/out" 2>&1 && grep -q "not into one of yours (SQL_HOST=b.example)" "$W/out" && [ ! -e state/new.example ]'
done

echo "--- the project's name is lost"
begin; : > $s/importing
check "an empty mark: compose.env has the name" eval 'undo && [ "$(cat "$W/have")" = "$others" ]'
begin; : > $s/importing; : > $s/compose.env
check "both empty: nothing is looked for and nothing goes" eval '! undo && untouched && [ ! -s "$W/told" ] && grep -q "nothing was taken away" "$W/out"'
begin; echo '*' > $s/importing
check "a name that is none: the same" eval '! undo && untouched && [ ! -s "$W/told" ] && [ "$(grep -c . "$W/out")" = 1 ] && grep -q "is no name of a compose project" "$W/out"'

echo "--- the engine goes away"
begin; echo 1 > "$W/away"
check "from the first question: nothing goes, the mark stays" eval '! undo && untouched && grep -q "does not answer" "$W/out"'
begin; undo; n=$(wc -l < "$W/told"); bad=
for at in $(seq "$n"); do
    begin; echo "$at" > "$W/away"
    ! undo || bad+=" $at(ended well)"
    [ -e $s/importing ] || bad+=" $at(the mark is gone)"
    ! grep -q "is taken away again" "$W/out" || bad+=" $at(said it was done)"
    : > "$W/away"; undo && [ "$(cat "$W/have")" = "$others" ] && [ ! -e $s/importing ] || bad+=" $at(not whole afterwards)"
done
check "at each of its $n calls: never done, and the same again is$bad" [ -z "$bad" ]

echo "--- the import had come to its end"
begin; echo x > $s/imported
check "its mark goes, and nothing else" eval 'undo && [ ! -e $s/importing ] && cmp -s "$W/had" "$W/have" && [ ! -s "$W/told" ]'
begin; echo x > $s/imported; : > $s/unstarted
check "make env then changes nothing that is fixed" eval '! e env SQL_HOST=b.example SQL_PASSWORD=x && grep -q "is fixed" "$W/out" && ! grep -q b.example $s/settings.env'
begin; bash -c 'sleep 60; :' migrate.sh & p=$!
printf '%s\n' "$project" $p > $s/importing
check "one that is still going on is left alone" eval '! undo && untouched && grep -q "is going on (process $p)" "$W/out"'
kill $p 2>/dev/null || true; wait $p 2>/dev/null || true
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
