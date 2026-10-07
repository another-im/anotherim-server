#!/bin/sh
# The Telegram gateway's settings for one deployment (make env TACKYGRAM=1
# runs it):
#
#   tackygram/settings.sh state/<domain> <domain>
#
# writes into state/<domain>/tackygram/:
#
#   env    (0600, rewritten) TACKYGRAM_DOMAIN telegram.<domain>, the
#          component secret from secrets.env, and TG_API_ID and TG_API_HASH
#          (https://my.telegram.org): from the environment when given, else
#          kept from the file as it was.
#   key    the gateway's master key, made the first time only, then handed
#          to the container's user (65534) at 0400 through a container of
#          $IMAGE, since the gateway refuses a key others can read. Back it
#          up (podman unshare cat, or root's cat with docker): without it
#          the sessions in the volume are lost.
set -eu
state=${1:?usage: tackygram/settings.sh state/<domain> <domain>}
domain=${2:?usage: tackygram/settings.sh state/<domain> <domain>}
dir=$state/tackygram
mkdir -p "$dir"
chmod 0700 "$dir"

old() {     # old NAME: its value in the env file as it was
    [ -f "$dir/env" ] && sed -n "s/^$1=//p" "$dir/env" || true
}
api_id=${TG_API_ID:-$(old TG_API_ID)}
api_hash=${TG_API_HASH:-$(old TG_API_HASH)}
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
(
    umask 077
    printf '%s\n' '# tackygram/settings.sh: the gateway (rewritten by every make env TACKYGRAM=1)' \
        "TACKYGRAM_DOMAIN=telegram.$domain" "COMPONENT_SECRET=$secret" \
        "TG_API_ID=$api_id" "TG_API_HASH=$api_hash" > "$dir/env.tmp"
)
mv "$dir/env.tmp" "$dir/env"

if [ ! -e "$dir/key" ]; then
    (umask 077; openssl rand -hex 32 > "$dir/key")
    "${ENGINE:?}" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "${IMAGE:?}" \
        -c 'chown 65534:65534 /k/key && chmod 0400 /k/key'
fi

echo "tackygram/settings.sh: $dir: telegram.$domain$([ -n "$api_id" ] && [ -n "$api_hash" ] || echo "; no Telegram API credentials yet: make env ... TACKYGRAM=1 TG_API_ID= TG_API_HASH=")" >&2
