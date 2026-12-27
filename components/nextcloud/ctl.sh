#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# The operator's commands for Nextcloud (docs/nextcloud.md), run on the host against a deployment that is up:
#
#   components/nextcloud/ctl.sh DOMAIN usage          who stores how much in Nextcloud, and all together
#   components/nextcloud/ctl.sh DOMAIN usage ann      ann's files, and what she has on the XMPP server
#   components/nextcloud/ctl.sh DOMAIN off ann        her account is gone or shut: no sign-in, no link, every device signed out for good; the files stay
#   components/nextcloud/ctl.sh DOMAIN on ann         and back: she signs in anew, her devices too
#   components/nextcloud/ctl.sh DOMAIN delete ann     her files too, for good; asks first (YES=1: does not). If it breaks off, nobody signs in under the name: run it again
#   components/nextcloud/ctl.sh DOMAIN same ann       her account on the chat server was made anew or restored: whoever signs in next as ann has the files that are here
#   components/nextcloud/ctl.sh DOMAIN occ ...        Nextcloud's own command
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
DOMAIN=${1:?DOMAIN COMMAND ...} cmd=${2:-} user=${3:-}
state=$here/state/$DOMAIN
[ ! -f "$state/compose.env" ] || DOMAIN=$DOMAIN "$here/scripts/gone.sh"
. "$here/scripts/frame.sh"
[ -f "$state/compose.env" ] && was_on nextcloud || die "$DOMAIN has no Nextcloud (make env ... WITH_NEXTCLOUD=yes)"
! has_word nextcloud $(saved compose.env PARTS_ELSEWHERE || :) || die "Nextcloud runs on another host of the cluster, the one with ENABLE_CLUSTER_PARTS=yes: run this there"
. "$here/components/nextcloud/env.sh"
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
compose() { (cd "$here" && ${COMPOSE:-$ENGINE compose} --env-file "$state/compose.env" "$@"); }
occ() { compose exec -T -u www-data nextcloud php /var/www/html/occ --no-ansi "$@"; }
case $cmd in off|on|same|delete)
    echo "$user" | grep -qxE '[a-z0-9_.-]+' || die "$cmd: whose? The name before the @, in small letters, not '$user'" ;;
esac
case $cmd in
usage)
    occ anotherim:usage ${user:+"$user@$DOMAIN"}
    [ -n "$user" ] || exit 0
    echo
    echo "her limits, and what she has here and in chats, in bytes (scripts/quota.sh, which sets them too):"
    COMPOSE=${COMPOSE:-} ENGINE=$ENGINE "$here/scripts/quota.sh" "$DOMAIN" get "$user" ;;
off)
    occ user:disable "$user@$DOMAIN"
    # one sign-on's mark goes (app/anotherim/lib/Job/Leave.php): whom you shut out does not come back when the provider lets them in
    occ user:setting "$user@$DOMAIN" anotherim shut_by_sso --delete
    # and every session and device's password: Nextcloud itself would only let them rest until `on` (the date is the last its column takes)
    occ user:auth-tokens:delete "$user@$DOMAIN" --last-used-before=2147483647 ;;
on) occ user:enable "$user@$DOMAIN" ;;
same) # app/anotherim/lib/Owner.php
    occ user:setting "$user@$DOMAIN" anotherim account_mark next
    occ user:setting "$user@$DOMAIN" anotherim sso_person next ;;
delete)
    if [ "${YES:-}" != 1 ]; then
        printf 'All files of %s are deleted for good. The name again to go on: ' "$user@$DOMAIN"
        read -r a; [ "$a" = "$user" ] || [ "$a" = "$user@$DOMAIN" ] || die "nothing deleted"
    fi
    occ anotherim:delete "$user@$DOMAIN" ;;
occ) shift 2; occ "$@" ;;
*) sed -n '5,16s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
