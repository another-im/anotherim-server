#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# The operator's commands for one sign-on (docs/sso.md), run on the host against a deployment that is up:
#
#   components/sso/ctl.sh DOMAIN list               who has which account, open or shut, and the identifier at the provider
#   components/sso/ctl.sh DOMAIN status             the connector: connected, trouble with the provider, how many
#   components/sso/ctl.sh DOMAIN check              ask the provider about everybody now
#   components/sso/ctl.sh DOMAIN believe            the same, and shut whoever is refused, however many at once
#   components/sso/ctl.sh DOMAIN off ann            shut ann's account now, whatever the provider says; `on ann` takes it back
#   components/sso/ctl.sh DOMAIN link ann ID        give the account ann, which exists, to the person with that identifier: another password at once
#   components/sso/ctl.sh DOMAIN forget ann         part the account from its person. It stays as it is, OPEN too: `off ann` before shuts it
#   components/sso/ctl.sh DOMAIN new-key            the key has leaked: another one, and with it everybody's password; asks first (YES=1: does not)
#   components/sso/ctl.sh DOMAIN logs               the connector's log
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
DOMAIN=${1:?DOMAIN COMMAND ...} cmd=${2:-}
state=$here/state/$DOMAIN
[ ! -f "$state/compose.env" ] || DOMAIN=$DOMAIN "$here/scripts/gone.sh"
. "$here/scripts/frame.sh"
[ -f "$state/compose.env" ] && was_on sso || die "$DOMAIN has no one sign-on (make env ... WITH_SSO=yes)"
! has_word sso $(saved compose.env PARTS_ELSEWHERE || :) || die "it does not run on this host: ask on the one with ENABLE_CLUSTER_PARTS=yes"
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
compose() { (cd "$here" && ${COMPOSE:-$ENGINE compose} --env-file "$state/compose.env" "$@"); }
sso() { compose exec -T sso /sso ctl "$@"; }
env_key() { # env_key OLD: the key files into the connector's env, as make env writes them, and the connector anew
    (umask 077; { grep -v '^SSO_KEY' "$state/sso/env"; echo "SSO_KEY=$(cat "$state/sso/key")"
        [ ! -s "$state/sso/key.old" ] || echo "SSO_KEY_OLD=$(cat "$state/sso/key.old")"; } > "$state/sso/env.tmp")
    mv "$state/sso/env.tmp" "$state/sso/env"
    compose up -d --no-deps --force-recreate sso
}
case $cmd in
list|status|check|believe|off|on|link|forget|limits) shift; sso "$@" ;;
logs) compose logs sso ;;
new-key)
    # one that was broken off goes on, unless it ended before there was another key
    [ "$(cat "$state/sso/key")" != "$(cat "$state/sso/key.old" 2>/dev/null)" ] || rm -f "$state/sso/key.old"
    if [ ! -s "$state/sso/key.old" ]; then
        if [ "${YES:-}" != 1 ]; then
            printf 'Everybody gets a new password and is signed out of every device; each finds it on https://sso.%s. yes to go on: ' "$DOMAIN"
            read -r a; [ "$a" = yes ] || die "nothing changed"
        fi
        (umask 077; openssl rand -hex 32 > "$state/sso/key.new")
        cp -p "$state/sso/key" "$state/sso/key.old"
        mv "$state/sso/key.new" "$state/sso/key"
    fi
    env_key
    n=0
    until sso status 2>/dev/null | grep '"xmpp":true' | grep -q '"old_key":0[,}]'; do
        n=$((n + 1)); [ $n -lt 150 ] || die "not everybody has a new password yet: $(sso status || :)
$(sso list 2>/dev/null | grep "of the old key" || :)
See: $0 $DOMAIN logs. Then run this again: it goes on"
        sleep 2
    done
    rm -f "$state/sso/key.old"
    env_key
    echo "everybody has a new password. The old key opens nothing any more: delete the backups that have it" ;;
*) sed -n '5,13s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
