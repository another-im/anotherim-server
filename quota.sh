#!/bin/sh
# An account's limits, read and changed while the server runs (docs/accounts.md): the same words and the same JSON
# whichever server the deployment has. Run on the host, against a deployment that is up:
#
#   ./quota.sh DOMAIN get ann                     her limits and what she uses
#   ./quota.sh DOMAIN set ann uploads 5G          files sent in chats: 500M, 5G, unlimited; 0: none
#   ./quota.sh DOMAIN set ann messages 256M       the archive and personal data, 1M or more
#   ./quota.sh DOMAIN set ann messages 64M --yes  ... also when that DELETES her oldest messages
#   ./quota.sh DOMAIN reset ann uploads           the default again (messages: --yes as above)
#   ./quota.sh DOMAIN list                        accounts with limits of their own, and the gateways' files
#   ./quota.sh DOMAIN files ann                   her uploaded files by age
#   ./quota.sh DOMAIN files ann 365               those older than 365 days, counted
#   ./quota.sh DOMAIN files ann 365 --delete      ... and deleted
#
# A name alone is of DOMAIN; with more domains write ann@b.example, and `list b.example`. The answer is a line of JSON on
# stdout and 0, or why not on stderr and 1. It asks the server's own command in its container (ejabberdctl, prosodyctl
# shell, openfirectl); nothing listens for it.
set -eu
export PODMAN_COMPOSE_WARNING_LOGS=false
here=$(cd "$(dirname "$0")" && pwd)
. "$here/frame.sh"
usage() { sed -n '5,13s/^#   //p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
DOMAIN=$1 cmd=$2
shift 2
state=$here/state/$DOMAIN
[ -f "$state/compose.env" ] || die "there is no deployment $DOMAIN in $here/state"
SERVER=$(saved compose.env SERVER || echo ejabberd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
server() { (cd "$here" && ${COMPOSE:-$ENGINE compose} --env-file "$state/compose.env" exec -T "$SERVER" "$@"); }

yes=no
last=; for a; do last=$a; done
case $cmd:$last in
    set:--yes|reset:--yes|files:--delete) yes=yes n=$(($# - 1)) ;;
    *) n=$# ;;
esac
case $cmd:$n in get:1|set:3|reset:2|list:0|list:1|files:1|files:2) ;; *) usage ;; esac
[ "$cmd:$n:$yes" != files:1:yes ] || usage     # --delete without how old
who=${1:-$DOMAIN} what=${2:-} limit=${3:-}
case $cmd in
    list) host=$who user= ;;
    *)  user=${who%%@*} host=$DOMAIN
        [ "$user" = "$who" ] || host=${who#*@}
        case $user in ''|-*) die "whose? A name such as ann, not '$who'" ;; esac ;;
esac
[ "$host" = "$DOMAIN" ] || has_word "$host" $(saved compose.env MORE_DOMAINS | tr ',' ' ' || :) || die "$host is not a domain of this deployment"

case $SERVER in
ejabberd)
    case $cmd in
        get) set -- account_quota_get "$user" "$host" ;;
        set) set -- account_quota_set "$user" "$host" "$what" "$limit" $yes ;;
        reset) set -- account_quota_reset "$user" "$host" "$what" $yes ;;
        list) set -- account_quota_list "$host" ;;
        files) [ -z "$what" ] && set -- account_quota_files "$user" "$host" || set -- account_quota_files_delete "$user" "$host" "$what" $yes ;;
    esac
    set -- ejabberdctl "$@" ;;
prosody)
    [ $yes = yes ] || yes=
    case $cmd in
        list) set -- list "$host" ;;
        set) set -- set "$user@$host" "$what" "$limit" $yes ;;
        *) set -- $cmd "$user@$host" ${what:+"$what"} $yes ;;
    esac
    set -- prosodyctl shell quota "$@" ;;
openfire)
    [ $yes = yes ] || yes=
    case $cmd in
        list) set -- quota-list ;;
        set) set -- quota-set "$user" "$what" "$limit" $yes ;;
        *) set -- "quota-$cmd" "$user" ${what:+"$what"} $yes ;;
    esac
    set -- openfirectl "$@" ;;
*) die "SERVER=$SERVER has no quotas" ;;
esac
err=$(mktemp)
trap 'rm -f "$err"' EXIT
rc=0
out=$(server "$@" 2>"$err") || rc=$?
json=$(printf '%s\n' "$out" | grep '^{' || :)
if [ $rc = 0 ] && [ -n "$json" ]; then printf '%s\n' "$json"; exit 0; fi
# ejabberdctl says why on stdout, the others on stderr; podman compose adds that a command of its own failed
{ [ -z "$out" ] || printf '%s\n' "$out"; grep -v '^Error: executing .*compose' "$err" || :; } >&2
exit 1
