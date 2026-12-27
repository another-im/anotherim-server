#!/bin/sh
# What a server's image takes from others: <server>/upstream.txt names it, a
# line each, and <server>/patches/<project>/ has our patches on it. The images'
# builds and the Makefile use this, and so can you:
#
#   scripts/upstream.sh see SERVER PROJECT DIR   DIR/theirs: the source as it is there;
#                                          DIR/ours: with our patches (then diff -ru)
#   scripts/upstream.sh image SERVER NAME        an image by its digest
#   scripts/upstream.sh version SERVER NAME      a version
#   scripts/upstream.sh args SERVER              the --build-arg's of its Dockerfile
#   upstream.sh get FILE NAME OUT          one file, its sum checked; FILE is an upstream.txt
#   upstream.sh fetch FILE PROJECT DIR     a source, unpacked, or a project's single files
#   upstream.sh patch PATCHES DIR          every patch, by its number, exact or not at all
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "upstream.sh: $*" >&2; exit 1; }
field() {   # field FILE NAME N: the Nth word of NAME's line (version 2, sha256 3, licence 4, from 5)
    awk -v name="$2" -v n="$3" '$1 == name { print $n; found = 1; exit } END { exit !found }' "$1" || die "$1 has no line $2"
}
get() {
    version=$(field "$1" "$2" 2) sum=$(field "$1" "$2" 3) from=$(field "$1" "$2" 5)
    url=$(printf '%s\n' "$from" | sed "s/{version}/$version/g")
    mkdir -p "$(dirname "$3")"
    curl -fsSL --retry 3 -o "$3" "$url" || die "$url cannot be fetched"
    echo "$sum  $3" | sha256sum -c - >/dev/null || die "$url is not the file $1 names: another sum"
}
fetch() {
    mkdir -p "$3"
    if grep -q "^$2 " "$1"; then
        get "$1" "$2" "$3.tar.gz"
        tar xzf "$3.tar.gz" -C "$3" --strip-components=1
        rm "$3.tar.gz"
    else
        files=$(sed -n "s|^$2/\([^ ]*\) .*|\1|p" "$1")
        [ -n "$files" ] || die "$1 has nothing of $2"
        for f in $files; do get "$1" "$2/$f" "$3/$f"; done
    fi
}
apply() {
    patches=$(cd "$1" && pwd)
    for p in "$patches"/[0-9]*.patch; do
        echo "${p##*/}"
        # (Maven's image has git and no patch; neither takes a place that is not the very one)
        if command -v patch >/dev/null; then patch -d "$2" -p1 -F0 -s --no-backup-if-mismatch < "$p"
        else (cd "$2" && GIT_CEILING_DIRECTORIES=$(dirname "$(pwd)") git apply "$p"); fi || die "$p does not fit"
    done
}
image() { echo "$(field "$1" "image/$2" 5)@sha256:$(field "$1" "image/$2" 3)"; }
args() {    # the Dockerfile's ARGs without a value: NAME_IMAGE is image/name, NAME_VERSION is name's version
    for a in $(sed -n 's/^ARG \([A-Z_]*\)$/\1/p' "$here/$1/Dockerfile" | sort -u); do
        case $a in
            *_IMAGE) v=$(image "$here/$1/upstream.txt" "$(echo "${a%_IMAGE}" | tr A-Z_ a-z-)") ;;
            *_VERSION) v=$(field "$here/$1/upstream.txt" "$(echo "${a%_VERSION}" | tr A-Z_ a-z-)" 2) ;;
            *) continue ;;
        esac || exit 1
        printf -- '--build-arg %s=%s ' "$a" "$v"
    done
}
cmd=${1:-}; [ $# = 0 ] || shift
case $cmd:$# in
    get:3) get "$@" ;;
    fetch:3) fetch "$@" ;;
    patch:2) apply "$@" ;;
    image:2) image "$here/$1/upstream.txt" "$2" ;;
    version:2) field "$here/$1/upstream.txt" "$2" 2 ;;
    args:1) args "$1" ;;
    see:3)
        [ ! -e "$3/theirs" ] && [ ! -e "$3/ours" ] || die "$3 has a theirs or an ours already"
        mkdir -p "$3"
        if grep -q "^$2/amd64 " "$here/$1/upstream.txt"; then     # a Debian package: its files below usr/lib/<project>
            get "$here/$1/upstream.txt" "$2/amd64" "$3/deb"
            mkdir "$3/unpacked"; (cd "$3" && ar p deb data.tar.xz | tar xJ -C unpacked)
            mv "$3/unpacked/usr/lib/$2" "$3/theirs"; rm -r "$3/unpacked" "$3/deb"
        else fetch "$here/$1/upstream.txt" "$2" "$3/theirs"; fi
        cp -r "$3/theirs" "$3/ours"
        [ ! -d "$here/$1/patches/$2" ] || apply "$here/$1/patches/$2" "$3/ours" ;;
    *) sed -n '2,/^set /s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
