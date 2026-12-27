#!/bin/sh
# An account's limits, read and changed while the server runs (docs/accounts.md): the same words and the same JSON
# whichever server the deployment has. Run on the host, against a deployment that is up:
#
#   scripts/quota.sh DOMAIN get ann                     her limits and what she uses
#   scripts/quota.sh DOMAIN set ann files 5G            files sent in chats: 500M, 5G, unlimited; 0: none
#   scripts/quota.sh DOMAIN set ann messages 256M       the archive and personal data, 1M or more
#   scripts/quota.sh DOMAIN set ann messages 64M --yes  ... also when that DELETES her oldest messages
#   scripts/quota.sh DOMAIN reset ann files             the default again (messages: --yes as above)
#   scripts/quota.sh DOMAIN reset ann                   ... for both
#   scripts/quota.sh DOMAIN list                        accounts with limits of their own, and the gateways' files
#   scripts/quota.sh DOMAIN files ann                   her uploaded files by age
#   scripts/quota.sh DOMAIN files ann 365               those older than 365 days, counted
#   scripts/quota.sh DOMAIN files ann 365 --delete      ... and deleted
#   scripts/quota.sh DOMAIN files ann 0 --delete        all of a DELETED account's, until its name is freed (not on ejabberd: gone)
#   scripts/quota.sh DOMAIN files --nobody 365          those whose account's name was freed; --delete as above
#
# A name alone is of DOMAIN; with more domains write ann@b.example, and `list b.example`. The answer is a line of JSON on
# stdout and 0, or why not on stderr and 1. It asks the server's own command in its container (ejabberdctl, prosodyctl
# shell, openfirectl); nothing listens for it. `uploads` is what `files` was called in 202612.1 and .2: understood, and
# in the JSON beside it, until 2027.02.
set -eu
export PODMAN_COMPOSE_WARNING_LOGS=false
here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/scripts/frame.sh"
usage() { sed -n '5,16s/^#   //p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
DOMAIN=$1 cmd=$2
shift 2
state=$here/state/$DOMAIN
[ -f "$state/compose.env" ] || die "there is no deployment $DOMAIN in $here/state"
DOMAIN=$DOMAIN "$here/scripts/gone.sh"
SERVER=$(saved compose.env SERVER || echo ejabberd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
server() { (cd "$here" && ${COMPOSE:-$ENGINE compose} --env-file "$state/compose.env" exec -T "$SERVER" "$@"); }

yes=no
last=; for a; do last=$a; done
case $cmd:$last in
    set:--yes|reset:--yes|files:--delete) yes=yes n=$(($# - 1)) ;;
    *) n=$# ;;
esac
case $cmd:$n in get:1|set:3|reset:1|reset:2|list:0|list:1|files:1|files:2) ;; *) usage ;; esac
[ "$cmd:$n:$yes" != files:1:yes ] || usage     # --delete without how old
who=${1:-$DOMAIN} what=${2:-} limit=${3:-}
[ "$cmd:$n" != reset:1 ] || what=all
case $cmd:$who in
    list:*) host=$who user= ;;
    files:--nobody) host=$DOMAIN user=--nobody ;;
    *)  user=${who%%@*} host=$DOMAIN
        [ "$user" = "$who" ] || host=${who#*@}
        case $user in ''|-*) die "whose? A name such as ann, not '$who'" ;; esac ;;
esac
[ "$host" = "$DOMAIN" ] || has_word "$host" $(others) || die "$host is not a domain of this deployment"

# With one sign-on the provider may say a person's limits (docs/sso.md). What it says holds, and would come back over
# what is set here: so it is said, and not lost. The one it says may be set, for the --yes that deletes messages.
if [ "$host" = "$DOMAIN" ] && was_on sso && case $cmd in set|reset|get) true ;; *) false ;; esac; then
    if says=$("$here/components/sso/ctl.sh" "$DOMAIN" limits "$user" 2>/dev/null); then
        for w in files messages; do
            l=$(printf '%s\n' "$says" | sed -n "s/.*\"$w\":\"\([^\"]*\)\".*/\1/p")
            [ -n "$l" ] || continue
            case $cmd:$what in
                get:*) echo "quota.sh: the limit of $w is the provider's: $l" >&2 ;;
                *:$w|*:all|*:$([ $w = files ] && echo uploads)) [ "$cmd:$limit" = "set:$l" ] ||
                    die "$user's limit of $w is the provider's ($l), and would come back within minutes: change quota_$w there, for the person or their groups (docs/sso.md). Nothing was changed" ;;
            esac
        done
    elif [ "$cmd" != get ]; then echo "quota.sh: one sign-on cannot be asked here: should the provider say another limit, that one comes back" >&2; fi
fi

case $SERVER in
ejabberd)
    [ "$user" != --nobody ] || die "ejabberd deletes an account's files with the account: none are left that are nobody's"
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
        files) [ "$user" = --nobody ] && set -- nobodys_files "$host" ${what:+"$what"} $yes || set -- files "$user@$host" ${what:+"$what"} $yes ;;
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
if [ $rc = 0 ] && [ -n "$json" ]; then
    printf '%s\n' "$json"
    [ "$SERVER:$user:$yes" != openfire:--nobody: ] ||
        echo "quota.sh: in a deployment that began before 202612.1 files of people who are still here are among these: until then Openfire did not write down whose a file is. --delete takes them too (docs/accounts.md)" >&2
    # a part with a store of its own that the limit holds for too (components/<part>/quota.sh: <part>_quota ADDRESS JSON)
    case $cmd in set|reset)
        for c in $(components); do
            was_on "$c" && [ -f "$here/components/$c/quota.sh" ] || continue
            . "$here/components/$c/quota.sh"
            hook "${c}_quota" "$user@$host" "$json"
        done ;;
    esac
    exit 0
fi
# ejabberdctl says why on stdout, the others on stderr; podman compose adds that a command of its own failed
{ [ -z "$out" ] || printf '%s\n' "$out"; grep -v '^Error: executing .*compose' "$err" || :; } >&2
exit 1
