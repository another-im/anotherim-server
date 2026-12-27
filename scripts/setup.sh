#!/bin/sh
# make setup: a new deployment, from its choices to the running server and
# its administrator (README.md, docs/install.md). Once:
#
#   make setup DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme [any choice of make env]
#
#   1. make env with the choices
#      with IMPORT="DIR...", what is brought from other servers (migrate/migrate.sh,
#      docs/migrate.md): while the records may still lead to the old ones
#   2. the DNS records and, with TLS_CERTS=files, the certificate: are they
#      there (make check's look at them). If not, it says what to do and stops;
#      DNS_CHECK=no, with this one command, goes on without the records
#   3. make up, and waits for the server
#   4. the administrator, ADMIN_USERNAME (admin): made as the one of this
#      server, with ADMIN_PASSWORD or one made here and shown once, at the end.
#      An account that is there already is not touched
#   5. make check, and what is left to do
#
# Stopped anywhere, by itself or by you, the same command goes on. At the end
# state/<domain>/setup says `done`, and from then on setup refuses, as it
# does on every deployment it has not made: make env and make up are for those.
#
# The password goes to the server's container by standard input, and stands in
# no command line of ours, no file and no log. The Makefile runs this as it
# runs env.sh; and COMPOSE. UP_WAIT: the seconds step 3 waits (600).
set -eu
: "${DOMAIN:?}" "${IP:?}" "${ENGINE:?}" "${COMPOSE:?}"
here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/scripts/frame.sh"
die() { echo "make setup: $*" >&2; exit 1; }
say() { echo "make setup: $*"; }
password=${ADMIN_PASSWORD:-} given=${ADMIN_PASSWORD:+1}
unset ADMIN_PASSWORD MAKEFLAGS MFLAGS MAKEOVERRIDES     # (make hands its command line on in them)
export PODMAN_COMPOSE_WARNING_LOGS=false
_who="make setup"
old_names
switches_given
case $DOMAIN in *[!a-z0-9.-]*|.*|*.|*..*|-*) die "DOMAIN is a domain in small letters (letters, digits, dots and dashes), not '$DOMAIN'" ;; esac
state=$here/state/$DOMAIN mark=$here/state/$DOMAIN/setup
same="then the same command again"

# --- may it, and who is the administrator
if [ -f "$state/compose.env" ] && ! grep -qx going "$mark" 2>/dev/null; then
    die "$DOMAIN is $(grep -qsx 'done' "$mark" && echo "set up" || echo "there") already, and setup is for a new deployment. Nothing was changed. To change it: make env DOMAIN=$DOMAIN IP=$IP <the choice>, then make up DOMAIN=$DOMAIN (docs/settings.md)"
fi
was=$(sed -n 's/^admin=//p' "$mark" 2>/dev/null || :)
admin=${ADMIN_USERNAME:-${was:-admin}}
case $admin in *@*) [ "${admin#*@}" = "$DOMAIN" ] || die "ADMIN_USERNAME=$admin is of another domain: the administrator's address is <name>@$DOMAIN"; admin=${admin%%@*} ;; esac
case $admin in [!a-z]*|*[!a-z0-9._-]*|'') die "ADMIN_USERNAME is a name in small letters (letters, digits, dot, dash and underscore, a letter first), not '$admin'" ;; esac
made=$(grep -sx made "$mark" || :)
[ -z "$made" ] || [ "$admin" = "$was" ] || die "the administrator is made already: $was@$DOMAIN. Leave ADMIN_USERNAME out"
dns=${DNS_CHECK:-1}
case $dns in 0|1) ;; *) die "DNS_CHECK is yes or no, not '$dns'" ;; esac
case $password in *[[:cntrl:]]*) die "ADMIN_PASSWORD has a control character in it" ;; esac
# the one place a made password is shown at: the terminal
tty=
if [ -t 1 ]; then tty=/dev/stdout; elif (: > /dev/tty) 2>/dev/null; then tty=/dev/tty; fi
[ -n "$given$made$tty" ] || [ "${IMPORT_DRY_RUN:-}" = 1 ] || die "there is no terminal here to show a password on: give ADMIN_PASSWORD=... Nothing was changed"

# --- what comes from other servers: IMPORT and its words are migrate.sh's
! no=$(import_words) || die "$no"
import=${IMPORT:-} dry=${IMPORT_DRY_RUN:-}
unset IMPORT IMPORT_DRY_RUN
case $dry in ''|0) ;;
    1) IMAGE=${IMAGE:-${IMAGE_DEFAULT:-}} SETUP_ADMIN=$admin IMPORT=$import exec "$here/migrate/migrate.sh" dry-run ;;
    *) die "IMPORT_DRY_RUN is yes or no, not '$dry'" ;;
esac
# (an import that was broken off and had no time to take itself back)
[ ! -f "$state/importing" ] || "$here/migrate/migrate.sh" undo || exit 1

# --- 1. the choices
new=; [ -d "$state" ] || new=1
mkdir -p "$state"
marks() { printf '%s\n' "$1" "admin=$admin" $made > "$mark.tmp" && mv "$mark.tmp" "$mark"; }
marks going
# (the rooms that come keep their addresses. Once they are here the deployment has them, those
# out of the dumps too, and what was typed is a part of that)
[ ! -f "$state/imported" ] || unset ROOMS_AT ROOMS_ALSO
if [ -n "$import" ] && [ ! -f "$state/imported" ]; then
    names=$(IMPORT=$import "$here/migrate/migrate.sh" names) || { [ -f "$state/compose.env" ] || { rm -f "$mark"; [ -z "$new" ] || rmdir "$state" 2>/dev/null || :; }; exit 1; }
    for n in ROOMS_AT ROOMS_ALSO; do export "$n=$(printf '%s\n' "$names" | sed -n "s/^$n=//p")"; done
fi
SETUP_ADMIN=$admin "$here/scripts/env.sh" || {
    # (refused before there is anything: as if it had not been asked)
    [ -f "$state/compose.env" ] || { rm -f "$mark"; [ -z "$new" ] || rmdir "$state" 2>/dev/null || :; }
    exit 1
}
SERVER=$(saved compose.env SERVER)
make_() { make -C "$here" --no-print-directory -s "$@" DOMAIN="$DOMAIN" ENGINE="$ENGINE" COMPOSE="$COMPOSE"; }
# what compose.env says is what counts, not what this was called with (make gives the images as empty)
unset $(sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$state/compose.env" | grep -vxE 'DOMAIN|SERVER|COMPOSE_FILE|COMPOSE_PROJECT_NAME') IMAGE SETUP_ADMIN
export SERVER
[ -z "$import" ] || IMPORT=$import "$here/migrate/migrate.sh" import || exit 1

# --- 2. the records and the certificate's files
record='^WRONG +(A|AAAA|SRV|MX|TXT|PTR) ' looked=1
if ! out=$(BEFORE=1 "$here/scripts/dns.sh" check 2>&1); then
    printf '%s\n' "$out" | grep '^WRONG' >/dev/null || { printf '%s\n' "$out" >&2; exit 1; }
    [ "$dns" = 1 ] || { looked=; out=$(printf '%s\n' "$out" | grep -vE "$record"); }
fi
if printf '%s\n' "$out" | grep '^WRONG' >/dev/null; then
    # (a record that is not there at all is among those printed below)
    printf '%s\n' "$out" | grep '^WRONG' | grep -vE '^WRONG +(A|AAAA|SRV|MX) .* is: nothing; needed: ' || :
    if printf '%s\n' "$out" | grep -E "$record" >/dev/null; then
        echo; "$here/scripts/dns.sh" zone; echo
        say "these are the DNS records $DOMAIN needs. Enter them at your DNS provider, wait until they resolve, $same. Without a DNS they can be seen in from here (a LAN, a trial): the same command with DNS_CHECK=no"
    fi
    ! printf '%s\n' "$out" | grep -E '^WRONG +certs/' >/dev/null ||
        say "the certificate: put the PEM files, with the key, into state/$DOMAIN/certs/, or give TLS_CERTS=acme (Let's Encrypt), or for a trial: make certs-selfsigned DOMAIN=$DOMAIN; $same"
    exit 1
fi
tls=$(saved compose.env TLS_CERTS)
if [ -n "$looked" ]; then say "the DNS records$([ "$tls" != files ] || echo " and the certificate") are there"
else say "DNS_CHECK=no: not all the DNS records are there as seen from here, and it goes on without them$([ "$tls" != acme ] || echo ". Let's Encrypt gives a certificate only where the world sees them")"; fi

# --- 3. the server
make_ up
C() { (cd "$here" && $COMPOSE --env-file "$state/compose.env" exec -T "$SERVER" "$@"); }
say "waiting for the server"
i=0
until C "${SERVER}ctl" status </dev/null >/dev/null 2>&1; do
    i=$((i + 5)); [ $i -le "${UP_WAIT:-600}" ] || die "the server does not answer after ${UP_WAIT:-600} seconds. make logs DOMAIN=$DOMAIN says why; $same"
    sleep 5
done

# --- 4. the administrator
# ejabberd: whoever has the name is it (ejabberd.yml, the acl admin). In the
# running node: ejabberdctl takes a password as an argument alone
admin_ejabberd() {
    printf 'ejabberd_admin:register(<<"%s">>, <<"%s">>, base64:decode(<<"%s">>)).\n' "$admin" "$DOMAIN" "$(printf %s "$password" | base64 | tr -d '\n')" |
        C sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
            set -- $(ls -d /opt/ejabberd-*/erts-*/bin)
            if [ -n "${ERL_DIST_PORT:-}" ]; then at="-address 127.0.0.1:$ERL_DIST_PORT"; else at="-sname $ERLANG_NODE"; fi
            exec "$1/erl_call" $at -e'
}
# Prosody: a role of the account's, in its database. (Without a password in the call the shell asks for it, twice)
admin_prosody() {
    printf '%s\n' "$password" "$password" | C prosodyctl shell "user:create('$admin@$DOMAIN', nil, 'prosody:admin')"
}
# Openfire: whoever has the name is it (openfire.properties); the account
# admin is there from the first start, with a password nobody knows
admin_openfire() {
    if [ "$admin" = admin ]; then printf '%s\n' "$password" | C openfirectl password admin
    elif C openfirectl users </dev/null | grep -x "$admin" >/dev/null; then echo exists
    else printf '%s\n' "$password" | C openfirectl register "$admin"; fi
}
show() {
    trap '' INT TERM HUP
    [ -z "$shown" ] || { printf '\n    the administrator: %s\n    the password:      %s\n    It is shown this once and kept nowhere: write it down now.\n\n' "$admin@$DOMAIN" "$password" > "$tty"; shown=; }
}
shown=
if [ -n "$made" ]; then say "the administrator is there: $admin@$DOMAIN"
else
    [ -n "$given" ] || password=$(head -c 48 /dev/urandom | base64 | tr -d '/+=\n' | head -c 24)
    # (from here on a password of ours is told, however this ends)
    trap 'rc=$?; show; exit $rc' EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
    [ -n "$given" ] || shown=1
    said=$("admin_$SERVER" 2>&1) || said="$said (it failed)"
    case $said in
        '{ok, {ok'*|*'with role '*|*"$admin is registered"|*'admin has a new password') say "the administrator is made: $admin@$DOMAIN" ;;
        *conflict*|*' exists'*|exists) shown=
            say "the account $admin@$DOMAIN is there already: nothing about it was changed$([ "$SERVER" != prosody ] || echo ", and setup did not make it an administrator"). Its password, or a new one: docs/accounts.md, \"The administrator\"" ;;
        *) shown=; die "the administrator was not made: $(printf '%s' "$said" | tr -d '\r' | grep -vF -- "$password" | tail -n 3 | cut -c1-300); $same" ;;
    esac
    made=made; marks going
fi

# --- 5. what there is, and what is left
IP=$IP "$here/scripts/dns.sh" check || :
marks "done"
port=$(saved compose.env UPLOAD_PORT || echo 5445)
echo
say "done. What is left to you:"
echo "  - what is WRONG above, if anything. Of itself the uploads' address is, until your TLS proxy passes it on to 127.0.0.1:$port (README.md)"
echo "  - people: scripts/invite.sh $DOMAIN prints a link for one of them (docs/accounts.md has the other ways)"
for c in $(components); do      # what a part that is on waits for (docs/components.md, <name>_show)
    if was_on "$c" && cget "$c" later >/dev/null; then
        . "$here/components/$c/env.sh"; echo "  - $(cget "$c" title), if you want it ($(cget "$c" switch)=no at make env leaves it out): $("${c}_show")"
    fi
done
echo "  - a backup, state/$DOMAIN/ with it: docs/update-backup.md"
[ "$(saved settings.env UPLOAD_QUOTA || :)" != unlimited ] ||
    echo "  - an account may send as many files as it likes, and one person can fill the disk. QUOTA_FILES=1G QUOTA_MESSAGES=128M at make env sets limits, scripts/quota.sh one for a single account (docs/accounts.md)"
if [ -f "$state/imported" ]; then
    echo "  - the import: the old servers stay stopped; their dumps hold every message and password hash, delete them when you are sure (docs/migrate.md)"
    [ "$(saved compose.env UPLOAD_STORE || :)" != s3 ] || echo "  - the files that came are on the disk: make uploads-to-s3 DOMAIN=$DOMAIN moves them into the store (docs/uploads.md)"
fi
if saved compose.env SSO_PROVIDER >/dev/null; then
    echo "  - people sign on elsewhere, the administrator here, with the password of this server. Nobody there should have the name $admin (docs/sso.md)"
fi
