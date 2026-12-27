#!/bin/sh
# An invitation: a link with which one person makes an account in an app that opens it (docs/accounts.md), the same
# command whichever server the deployment has. Run on the host, against a deployment that is up:
#
#   scripts/invite.sh DOMAIN                  prints the link, one line and nothing else;
#                                       with the web client on a second line, the same for a browser
#   scripts/invite.sh DOMAIN b.example.org    an account on another of the deployment's domains
#
# It asks the server's own command in its container (ejabberdctl, prosodyctl shell, openfirectl). Where that fails, what
# it said is on stderr, and 1.
set -eu
export PODMAN_COMPOSE_WARNING_LOGS=false
here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/scripts/frame.sh"
case $# in 1|2) ;; *) sed -n '5,7s/^#   //p' "$0" >&2; exit 2 ;; esac
DOMAIN=$1 host=${2:-$1}
state=$here/state/$DOMAIN
[ -f "$state/compose.env" ] || die "there is no deployment $DOMAIN in $here/state"
DOMAIN=$DOMAIN "$here/scripts/gone.sh"
SERVER=$(saved compose.env SERVER || echo ejabberd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
[ "$host" = "$DOMAIN" ] || has_word "$host" $(others) || die "$host is not a domain of this deployment"
by=$(accounts_by was_on)
[ -z "$by" ] || die "no invitations here: people get their accounts at $(accounts_page "$by") (docs/accounts.md)"
case $SERVER in
ejabberd) set -- ejabberdctl generate_invite "$host" ;;
prosody) set -- prosodyctl shell invite create_account "$host" ;;
openfire) set -- openfirectl invite ;;
*) die "SERVER=$SERVER has no invitations" ;;
esac
rc=0
out=$(cd "$here" && ${COMPOSE:-$ENGINE compose} --env-file "$state/compose.env" exec -T "$SERVER" "$@" 2>&1) || rc=$?
# the link alone: ejabberdctl puts a tab behind it, with which an app refuses it
link=$(printf '%s\n' "$out" | grep -o 'xmpp:[^[:space:]]*?register;[^[:space:]]*' | head -n 1 || :)
if [ $rc = 0 ] && [ -n "$link" ]; then
    printf '%s\n' "$link"
    # behind the #, which a browser sends to nobody: no web server logs the token. Written as encodeURIComponent does
    ! was_on web || printf 'https://web.%s/i/#%s\n' "$DOMAIN" "$(printf '%s' "$link" |
        sed 's/%/%25/g; s/:/%3A/g; s/?/%3F/g; s/;/%3B/g; s/=/%3D/g; s/@/%40/g; s,/,%2F,g; s/&/%26/g; s/+/%2B/g; s/#/%23/g; s/,/%2C/g; s/\$/%24/g')"
    exit 0
fi
printf '%s\n' "$out" >&2
exit 1
