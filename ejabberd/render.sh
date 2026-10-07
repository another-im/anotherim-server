#!/usr/bin/env bash
# Render ejabberd/ejabberd.yml.in for one domain into state/<domain>/:
#
#   ejabberd/render.sh DOMAIN [POW_DIFFICULTY] [REGISTRATION_TIMEOUT] [TURN_IP] [UPLOAD_URL]
#
# writes state/<domain>/ejabberd.yml (0644: the container's uid must read it;
# it holds no secret) and state/<domain>/ejabberd.env (0600) with the macros
# the template names: COMPONENT_SECRET and STUN_SECRET, generated once, and
# S3_ACCESS_KEY and S3_SECRET, the upload bucket's key from whoever runs the
# store, which only a person can add (ejabberd refuses an empty macro;
# until they are there, uploads fail and the rest works). The defaults:
# difficulty 6, one registration per IP per 600 s, the TURN relay address
# from `hostname -I`, and https://upload.<domain>/files/ as the bucket's
# URL. Nothing here starts a container; `make up` does (Makefile).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
domain=${1:?usage: render.sh DOMAIN [POW_DIFFICULTY] [REGISTRATION_TIMEOUT] [TURN_IP] [UPLOAD_URL]}
pow=${2:-${POW_DIFFICULTY:-6}}
timeout=${3:-${REGISTRATION_TIMEOUT:-600}}
# The relay's address when none is given: the source address of the default
# route, else the first of hostname -I (which not every hostname has).
default_ip() {
    ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") print $(i + 1)}' | head -1
    hostname -I 2>/dev/null | awk '{print $1}'
    true
}
turn_ip=${4:-${TURN_IP:-$(default_ip | head -1)}}
upload_url=${5:-${UPLOAD_URL:-https://upload.$domain/files/}}
[ -n "$turn_ip" ] || { echo "render.sh: no TURN_IP (neither the default route nor hostname -I gave an address); pass it" >&2; exit 1; }
case $pow in ''|*[!0-9]*) echo "render.sh: POW_DIFFICULTY must be a number of hex digits: $pow" >&2; exit 1;; esac
case $timeout in infinity|*[0-9]) ;; *) echo "render.sh: REGISTRATION_TIMEOUT is seconds or infinity: $timeout" >&2; exit 1;; esac
case $upload_url in http://*/?*/|https://*/?*/) ;; *) echo "render.sh: UPLOAD_URL is the bucket's URL, path style, ending in /: $upload_url" >&2; exit 1;; esac
state=$root/state/$domain
mkdir -p "$state"
sed -e "s/@DOMAIN@/$domain/g" -e "s/@POW_DIFFICULTY@/$pow/g" \
    -e "s/@REGISTRATION_TIMEOUT@/$timeout/g" -e "s/@TURN_IP@/$turn_ip/g" \
    -e "s|@UPLOAD_URL@|$upload_url|g" \
    "$here/ejabberd.yml.in" > "$state/ejabberd.yml.tmp"
# Every placeholder outside a comment was substituted (the header names the
# @NAME@ form itself).
if grep -v '^[[:space:]]*#' "$state/ejabberd.yml.tmp" | grep -q '@[A-Z_]*@'; then
    echo "render.sh: a placeholder was not substituted:" >&2
    grep -v '^[[:space:]]*#' "$state/ejabberd.yml.tmp" | grep -n '@[A-Z_]*@' >&2; rm -f "$state/ejabberd.yml.tmp"; exit 1
fi
mv "$state/ejabberd.yml.tmp" "$state/ejabberd.yml"; chmod 0644 "$state/ejabberd.yml"
# The macros, each made once: an env file from before a macro existed gets
# just the new one, and nothing already there changes.
umask 077
touch "$state/ejabberd.env"
random() { head -c 48 /dev/urandom | base64 | tr -d '/+=' | head -c 40; }
for name in COMPONENT_SECRET STUN_SECRET S3_ACCESS_KEY S3_SECRET; do
    if ! grep -q "^EJABBERD_MACRO_$name=" "$state/ejabberd.env"; then
        case $name in
            S3_*) echo "render.sh: $state/ejabberd.env: add EJABBERD_MACRO_$name=<the upload store's key>" >&2 ;;
            *) echo "EJABBERD_MACRO_$name=$(random)" >> "$state/ejabberd.env"
               echo "render.sh: $state/ejabberd.env: made $name" >&2 ;;
        esac
    fi
    grep -q "\b$name\b" "$here/ejabberd.yml.in" || { echo "render.sh: the template does not use $name" >&2; exit 1; }
done
echo "render.sh: wrote $state/ejabberd.yml for $domain (captcha_pow $pow, registration_timeout $timeout, TURN $turn_ip, uploads $upload_url)" >&2
