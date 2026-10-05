#!/usr/bin/env bash
# Render ejabberd/ejabberd.yml.in for one domain into state/<domain>/:
#
#   ejabberd/render.sh DOMAIN [POW_DIFFICULTY] [REGISTRATION_TIMEOUT] [TURN_IP]
#
# writes state/<domain>/ejabberd.yml (0644: the container's uid must read it;
# it holds no secret) and, when missing, state/<domain>/ejabberd.env (0600)
# with the two macros the template names, COMPONENT_SECRET and STUN_SECRET,
# freshly generated. The defaults: difficulty 6, one registration per IP per
# 600 s, and the TURN relay address from `hostname -I`. Nothing here starts a
# container; `make up` does (Makefile).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
domain=${1:?usage: render.sh DOMAIN [POW_DIFFICULTY] [REGISTRATION_TIMEOUT] [TURN_IP]}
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
[ -n "$turn_ip" ] || { echo "render.sh: no TURN_IP (neither the default route nor hostname -I gave an address); pass it" >&2; exit 1; }
case $pow in ''|*[!0-9]*) echo "render.sh: POW_DIFFICULTY must be a number of hex digits: $pow" >&2; exit 1;; esac
case $timeout in infinity|*[0-9]) ;; *) echo "render.sh: REGISTRATION_TIMEOUT is seconds or infinity: $timeout" >&2; exit 1;; esac
state=$root/state/$domain
mkdir -p "$state"
sed -e "s/@DOMAIN@/$domain/g" -e "s/@POW_DIFFICULTY@/$pow/g" \
    -e "s/@REGISTRATION_TIMEOUT@/$timeout/g" -e "s/@TURN_IP@/$turn_ip/g" \
    "$here/ejabberd.yml.in" > "$state/ejabberd.yml.tmp"
# Every placeholder outside a comment was substituted (the header names the
# @NAME@ form itself).
if grep -v '^[[:space:]]*#' "$state/ejabberd.yml.tmp" | grep -q '@[A-Z_]*@'; then
    echo "render.sh: a placeholder was not substituted:" >&2
    grep -v '^[[:space:]]*#' "$state/ejabberd.yml.tmp" | grep -n '@[A-Z_]*@' >&2; rm -f "$state/ejabberd.yml.tmp"; exit 1
fi
mv "$state/ejabberd.yml.tmp" "$state/ejabberd.yml"; chmod 0644 "$state/ejabberd.yml"
if [ ! -f "$state/ejabberd.env" ]; then
    umask 077
    {
        echo "EJABBERD_MACRO_COMPONENT_SECRET=$(head -c 32 /dev/urandom | base64 | tr -d '/+=' | head -c 40)"
        echo "EJABBERD_MACRO_STUN_SECRET=$(head -c 32 /dev/urandom | base64 | tr -d '/+=' | head -c 40)"
    } > "$state/ejabberd.env"
    echo "render.sh: wrote $state/ejabberd.env (the component and STUN secrets; give the first to the push daemon)" >&2
fi
# Every macro the template names outside a comment has a value in the env file.
for m in $(grep -v '^[[:space:]]*#' "$here/ejabberd.yml.in" | grep -o -E '\b[A-Z][A-Z_]+_SECRET\b' | sort -u); do
    grep -q "^EJABBERD_MACRO_$m=" "$state/ejabberd.env" || { echo "render.sh: $state/ejabberd.env lacks EJABBERD_MACRO_$m" >&2; exit 1; }
done
echo "render.sh: wrote $state/ejabberd.yml for $domain (captcha_pow $pow, registration_timeout $timeout, TURN $turn_ip)" >&2
