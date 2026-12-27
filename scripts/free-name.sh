#!/bin/sh
# The name of a deleted account, free for somebody else (docs/accounts.md, "Deleted accounts"): one command whichever server
# and whatever parts the deployment has. Run on the host, against a deployment that is up:
#
#   scripts/free-name.sh DOMAIN ann                     asks once, ends what each part ties to ann, then frees the name
#   scripts/free-name.sh DOMAIN ann --yes               without asking
#   scripts/free-name.sh DOMAIN ann --with-rights       Openfire: also when she had rights in rooms, groups or the administration
#   scripts/free-name.sh DOMAIN ann --leave PART        not that part (tackygram, mux, ...): WHOEVER GETS THE NAME HAS WHAT IT KEEPS OF HER
#
# A name alone is of DOMAIN; with more domains write ann@b.example. The server's name comes last: when a part refuses, or
# does not run, the name stays shut, and the command can be given again. What a part does is in
# components/<part>/free.sh: <part>_ties, a line that says what goes, and <part>_free ADDRESS.
set -eu
export PODMAN_COMPOSE_WARNING_LOGS=false
here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/scripts/frame.sh"
usage() { sed -n '5,8s/^#   //p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
DOMAIN=$1 who=$2 yes= rights= leave=
shift 2
while [ $# -gt 0 ]; do
    case $1 in
        --yes) yes=1 ;;
        --with-rights) rights=yes ;;
        --leave) [ $# -ge 2 ] && [ -f "$here/components/$2/free.sh" ] || usage; leave="$leave $2"; shift ;;
        *) usage ;;
    esac
    shift
done
state=$here/state/$DOMAIN
[ -f "$state/compose.env" ] || die "there is no deployment $DOMAIN in $here/state"
DOMAIN=$DOMAIN "$here/scripts/gone.sh"
SERVER=$(saved compose.env SERVER || echo ejabberd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
compose() { (cd "$here" && ${COMPOSE:-$ENGINE compose} --env-file "$state/compose.env" "$@" </dev/null); }
server() { compose exec -T "$SERVER" "$@"; }
# newer PART: how to get this release's image of it, for a part's refusal; an update keeps the image a deployment has
newer() { echo "make env DOMAIN=$DOMAIN IP=<its address> $(cget "$1" image)=dev.another.im/another-im/$(cget "$1" image_default), then make up DOMAIN=$DOMAIN"; }
user=${who%%@*} host=$DOMAIN
[ "$user" = "$who" ] || host=${who#*@}
case $user in ''|-*|*[A-Z]*|*[[:space:]]*) die "whose? A name such as ann, in small letters, not '$who'" ;; esac
[ "$host" = "$DOMAIN" ] || has_word "$host" $(others) || die "$host is not a domain of this deployment"

# --- a deleted account's, and nobody's now: for a living one the parts would take that person's things away.
# A server that does not answer has said nothing: only a list that came whole counts
case $SERVER in
ejabberd) shut() { server ejabberdctl list_tombstones "$host"; }; accounts() { server ejabberdctl registered_users "$host"; } ;;
prosody) # its list of shut names says which has an account all the same
    shut() { server prosodyctl shell tombstones list "$host"; }
    accounts() { _l=$(shut) && printf '%s\n' "$_l" | sed -n 's/^| //; s/ .*has an account.*//p'; } ;;
openfire) shut() { server openfirectl tombstones; }; accounts() { server openfirectl users; } ;;
*) die "SERVER=$SERVER keeps no deleted names" ;;
esac
among() { printf '%s\n' "$1" | tr -d '\r' | sed 's/^| //' | awk -v n="$user" -v a="$user@$host" '$1 == n || $1 == a { f = 1 } END { exit !f }'; }
nobodys() {
    all=$(accounts) || die "the server does not say who has an account: nothing was done. $all"
    ! among "$all" || die "$user@$host has an account: nothing was done"
}
names=$(shut) || die "the server does not say whose names are shut: nothing was done. $names"
among "$names" ||
    die "no deleted account had the name $user@$host: nothing to free (is the account still there? Delete it first, docs/accounts.md)"
nobodys

# --- the parts, all looked at before the first is touched. One that is off keeps what it has, and would give it when it is on again
parts=
for c in $(components); do
    [ -f "$here/components/$c/free.sh" ] || continue
    if has_word "$c" $leave; then ! was_on "$c" && [ ! -d "$state/$c" ] || echo "free-name.sh: $(cget "$c" title) is left out: what it keeps of $user@$host is the next owner's" >&2; continue; fi
    if was_on "$c"; then
        ! has_word "$c" $(saved compose.env PARTS_ELSEWHERE || :) || die "$(cget "$c" title) runs on another host of the cluster: run this there, on the one with ENABLE_CLUSTER_PARTS=yes"
        . "$here/components/$c/free.sh"; parts="$parts $c"
    elif [ -d "$state/$c" ]; then
        die "$(cget "$c" title) is off now, and may keep something of $user@$host for the day it is on again. Turn it on, or say --leave $c if it has nothing or never comes back. The name stays shut"
    fi
done
# (its files are the server's to say; one without that command, or without files, has nothing to say)
n=$(ENGINE=$ENGINE "$here/scripts/quota.sh" "$DOMAIN" files "$user@$host" 2>/dev/null </dev/null | sed -n 's/.*{"older_than_days":0,"files":\([0-9]*\).*/\1/p') || n=
case $n in ''|0) files= ;; *) files="$n files that $user@$host sent stay, for others have links to them, and are nobody's then. To delete them, first: scripts/quota.sh $DOMAIN files $user@$host 0 --delete" ;; esac
if [ -z "$yes" ]; then
    echo "$user@$host may be registered again, by whoever comes first. Before that, for good:"
    for c in $parts; do echo "  - $("${c}_ties")"; done
    echo "  - what the server still has of the account"
    [ -z "$files" ] || echo "$files"
    printf 'The name again to go on: '
    read -r a || a=
    [ "$a" = "$user" ] || [ "$a" = "$user@$host" ] || die "nothing was done"
fi
[ -z "$yes" ] || [ -z "$files" ] || echo "$files" >&2
nobodys     # asked again: minutes may have gone by with the question
for c in $parts; do
    said=$("${c}_free" "$user@$host" 2>&1) || die "$(cget "$c" title): ${said:-no answer; does it run?}
The name stays shut. Mend that and give the command again"
    echo "$(cget "$c" title): ${said:-done}"
done

# --- and the server
case $SERVER in
ejabberd) # (its own command refuses while make env's BY_ADDRESS names a part, also one that is left out here)
    set -- ejabberdctl "remove_tombstone$(! saved settings.env BY_ADDRESS >/dev/null || echo _parts_done)" "$user" "$host" ;;
prosody) set -- prosodyctl shell tombstones free "$user@$host" parts-done ;;
openfire) set -- openfirectl free "$user" parts-done $rights ;;
esac
said=$(server "$@" 2>&1) || die "the server did not free the name: $said$([ "$SERVER" != openfire ] || [ -n "$rights" ] || echo "
(rights that may stay: this command with --with-rights)")"
printf '%s\n' "$said"
