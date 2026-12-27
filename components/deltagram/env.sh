# The mail side's part of make env (WITH_DELTAGRAM=yes), read by scripts/env.sh: the
# gateway deltagram 0.1 and the mail server beside it.
#
#   state/<domain>/deltagram/   0700
#     env        0600, rewritten: the gateway's two names, delta.<domain>
#                and email.<domain>, each with its component secret, the
#                mail domain, the mail host's name, and where the engine
#                meets the mail server; every other KEY=value line added by
#                hand is kept
#     key        the master key, made once by the gateway's image
#                (postimeesd keygen), 0400 owned by the container's user
#     dkim.pem   the domain's DKIM key (selector deltagram), made once the
#                same way (postimeesd dkim-keygen)
#     dkim.txt   the TXT record dkim-keygen printed, for make dns
#     old-queue  there from the make env that takes a deployment of 0.0.6
#                over to 0.1 until the make up that starts it: what ran,
#                and `drop` on a second line after DROP_OLD_QUEUE=1. make env
#                looks into that gateway's queue before it writes anything,
#                make up once more (up.sh here)
#   state/<domain>/mailhost/    0700
#     quota/sizes   the mailboxes with a size of their own (quota.sh here)
#     env        0600, rewritten: MAIL_DOMAIN, MAIL_HOSTNAME, MAIL_ADMIN,
#                XMPP_SERVER and XMPP_TLS_NAME (where the sign-in helper
#                asks whether a password is the account's), MAIL_QUOTA (from
#                QUOTA_MESSAGES), and MAIL_SIZE, MAIL_OUT_TLS, MAIL_BLOCKLISTS and web mail's
#                address when given;
#                every other KEY=value line added by hand is kept
#
# MAIL_ADMIN is the account that gets postmaster@ and abuse@: it has to be
# given once. Where strangers may make an account (REGISTRATION=open, or by
# the way captcha), they may then send mail as <name>@<domain>:
# MAIL_FOR_EVERYBODY=yes says once that this is meant. The mail host is the
# domain itself, in the MX record, the certificate and the PTR; in a cluster
# mail.<domain>, the one host mail runs on (MAIL_NAME in compose.env). WEBMAIL_ENABLED=yes adds web mail, on
# the host's loopback at WEBMAIL_PORT for the operator's HTTPS proxy. No
# password is kept on the mail side: a mail program signs in with the
# account's own, which the helper asks the XMPP server about.
#
# MAIL_SMARTHOST=NAME:PORT, MAIL_SMARTHOST_USER: every mail out goes by that
# server. Its password (MAIL_SMARTHOST_SECRET_FILE, a file copied once, or
# MAIL_SMARTHOST_PASSWORD in the environment) lies in
# state/<domain>/mailhost/secret/smarthost-password, 0600, and nowhere else.

. "$here/components/deltagram/old-queue.sh"
dg_masters="admin administrator webmaster hostmaster postmaster abuse"     # whoever reads their mail can get a certificate for the domain, or speaks for it
dg_old() {  # the deployment's gateway is of the line before 0.1
    [ -f "$state/deltagram/env" ] && ! grep -q '^DELTAGRAM_LMTP=' "$state/deltagram/env"
}
dg_bytes() {    # dg_bytes NAME VALUE: a size as bytes; K, M and G are taken
    case $2 in ''|0) echo "$2"; return ;; esac
    echo "$2" | grep -qxE '[1-9][0-9]{0,14}[KMG]?' || die "$1 is a size, such as 512M or 2G, not '$2'"
    case $2 in
        *K) echo $((${2%K} * 1024)) ;; *M) echo $((${2%M} * 1048576)) ;; *G) echo $((${2%G} * 1073741824)) ;;
        *) echo "$2" ;;
    esac
}

# A deployment of 0.0.6 names an image of that line: this tree's
# takes its place, unless another is given.
deltagram_image() {
    dg_old || return 0
    dg_was=$(saved compose.env DELTAGRAM_IMAGE || echo "deltagram 0.0.6")
    [ -n "${DELTAGRAM_IMAGE:-}" ] || DELTAGRAM_IMAGE=$(part_image deltagram || :)
}

deltagram_check() {
    [ -z "${MAIL_HOSTNAME:-}" ] || [ "$MAIL_HOSTNAME" = "$DOMAIN" ] ||
        die "there is no MAIL_HOSTNAME: the mail server is $DOMAIN (in a cluster mail.$DOMAIN), in the MX record, the certificate and the reverse name of the address"
    [ -z "${MAIL_QUOTA:-}" ] || die "there is no MAIL_QUOTA: a mailbox has the size QUOTA_MESSAGES says"
    # (`isolate: strict` of its networks: an older one cannot make them, and nothing would come up)
    [ "${ENGINE##*/}" != podman ] || ! dg_v=$("$ENGINE" version --format '{{.Client.Version}}' 2>/dev/null) ||
        ! echo "$dg_v" | awk -F. '{ exit !($1 < 4 || $1 == 4 && $2 < 6) }' ||
        die "WITH_DELTAGRAM=yes needs Podman 4.6 or later, and this is $dg_v, which cannot keep the mail server's network apart from the others: take Docker or a newer Podman"
    [ -z "${LEGACY_MX:-}" ] ||
        die "LEGACY_MX is gone: with deltagram 0.1 the domain's mail comes into mailboxes here and none is passed on (docs/deltagram.md, \"From 0.0.6\")"
    case ${DELTAGRAM_IMAGE##*:} in 0.0.*|0.1.0)       # (0.1.0 was a tag alone, older than 0.1)
        die "DELTAGRAM_IMAGE=$DELTAGRAM_IMAGE is of the line before 0.1, which has no mail server beside it, and this tree runs 0.1 alone: leave DELTAGRAM_IMAGE out, or name one of 0.1 (docs/deltagram.md, \"From 0.0.6\")" ;; esac
    # an own list of reserved names has to keep the names that speak for the domain
    for n in $dg_masters; do
        [ -z "${reserved:-}" ] || has_word "$n" $reserved ||
            die "$state/reserved-names lacks $n: with WITH_DELTAGRAM=yes that name is a mailbox, and whoever reads the mail of a domain's admin, administrator, webmaster, hostmaster or postmaster can get a certificate for it. The list needs: $dg_masters"
    done
    dg_admin=$(pick mailhost/env MAIL_ADMIN '')
    dg_admin=${dg_admin%@"$DOMAIN"}
    case $dg_admin in
        '') die "WITH_DELTAGRAM=yes needs MAIL_ADMIN: the account that gets the mail for postmaster@$DOMAIN and abuse@$DOMAIN" ;;
        postmaster|abuse) die "MAIL_ADMIN is another account than postmaster and abuse, whose mail it gets" ;;
        *[!a-z0-9._-]*) die "MAIL_ADMIN is an account of $DOMAIN, not '$dg_admin'" ;;
    esac
    dg_size=$(dg_bytes MAIL_SIZE "$(keep mailhost/env MAIL_SIZE '')") || exit 1
    [ "$dg_size" != 0 ] && [ "${dg_size:-1}" -le 134217728 ] || die "MAIL_SIZE is at most 128M, the most the gateway takes, and not 0"
    dg_out_tls=$(keep mailhost/env MAIL_OUT_TLS '')
    case $dg_out_tls in ''|dane|may) ;; *) die "MAIL_OUT_TLS is dane or may, not '$dg_out_tls'" ;; esac
    # the DNS block lists a sending server's address is looked up in, as
    # Postfix writes them. Nobody is asked unless one is named; none takes them back
    dg_lists=$(keep mailhost/env MAIL_BLOCKLISTS '' | tr -s ' ,' ',,' | sed 's/^,//; s/,$//')
    [ "$dg_lists" != none ] || dg_lists=''
    for v in $(echo "$dg_lists" | tr ',' ' ' | sed 's/\[[0-9.;]*\]//g'); do
        echo "$v" | grep -qxE '[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(=[0-9.]+)?' ||
            die "MAIL_BLOCKLISTS is names of DNS block lists, such as zen.spamhaus.org, or none, not '$dg_lists'"
    done
    # how many recipients elsewhere an account's mail may have, HOUR/DAY: what
    # anybody can read, and Delta Chat's sealed mail (the engine's defaults
    # when not given)
    dg_open_out=$(keep deltagram/env MAIL_OUT_OPEN '' DELTAGRAM_OUT_OPEN) dg_sealed_out=$(keep deltagram/env MAIL_OUT_SEALED '' DELTAGRAM_OUT_SEALED)
    for v in "MAIL_OUT_OPEN=$dg_open_out" "MAIL_OUT_SEALED=$dg_sealed_out"; do
        [ -z "${v#*=}" ] || echo "${v#*=}" | grep -qxE '(0|[1-9][0-9]{0,8})/(0|[1-9][0-9]{0,8})' ||
            die "${v%%=*} is recipients in an hour and in a day, HOUR/DAY, such as 100/500 (0: no bound), not '${v#*=}'"
    done
    # mail out through another server; the password by a file or the
    # environment, kept in mailhost/secret alone
    dg_smart=$(keep mailhost/env MAIL_SMARTHOST '') dg_smart_user=$(keep mailhost/env MAIL_SMARTHOST_USER '')
    dg_smart_pass=${MAIL_SMARTHOST_PASSWORD:-}
    # (0.0.6 had all three in one: host:port user:password)
    [ -n "$dg_smart" ] || ! dg_old || printenv MAIL_SMARTHOST >/dev/null || {
        dg_smart=$(saved deltagram/env SMARTHOST || :)
        case ${dg_smart%% *} in
            '') ;;
            *[!0-9.:]*) [ -n "$dg_smart_user" ] || case $dg_smart in *' '*:*) dg_v=${dg_smart#* }; dg_smart_user=${dg_v%%:*}; [ -n "$dg_smart_pass" ] || dg_smart_pass=${dg_v#*:} ;; esac
                dg_smart=${dg_smart%% *} dg_smart_was=1 ;;
            *) echo "make env: mail: SMARTHOST was an address, $(echo "${dg_smart%% *}"), and its certificate cannot be checked: every mail leaves from here now, on port 25, unless you give MAIL_SMARTHOST=<name>:<port>" >&2; dg_smart= ;;
        esac; }
    if [ -n "${MAIL_SMARTHOST_SECRET_FILE:-}" ]; then
        [ -f "$MAIL_SMARTHOST_SECRET_FILE" ] && [ -r "$MAIL_SMARTHOST_SECRET_FILE" ] || die "MAIL_SMARTHOST_SECRET_FILE=$MAIL_SMARTHOST_SECRET_FILE: no such readable file"
        dg_smart_pass=$(cat "$MAIL_SMARTHOST_SECRET_FILE")
    fi
    if [ -n "$dg_smart" ]; then
        case $dg_smart in *:*) ;; *) dg_smart=$dg_smart:587 ;; esac
        echo "$dg_smart" | grep -qxE '([A-Za-z0-9-]+[.])+[A-Za-z][A-Za-z0-9-]*:[1-9][0-9]{0,4}' ||
            die "MAIL_SMARTHOST is the name of a mail server and its port, such as smtp.example.net:587, not '$dg_smart': a name, since its certificate is checked. The user goes into MAIL_SMARTHOST_USER, the password into a file: MAIL_SMARTHOST_SECRET_FILE"
        case $dg_smart_user in *[:[:space:]]*) die "MAIL_SMARTHOST_USER has no colon and no space in it" ;; esac
        case $dg_smart_pass in *'
'*) die "the smarthost's password is one line" ;; ' '*|*' ') die "the smarthost's password has a space at an end" ;; esac
        [ -z "$dg_smart_user" ] || [ -n "$dg_smart_pass" ] || [ -s "$state/mailhost/secret/smarthost-password" ] ||
            die "MAIL_SMARTHOST_USER=$dg_smart_user needs the password: MAIL_SMARTHOST_SECRET_FILE=<a file with it alone>, or MAIL_SMARTHOST_PASSWORD in the environment"
    else dg_smart_user= dg_smart_pass=
    fi
    # web mail: off unless given
    WEBMAIL_ENABLED=$(pick compose.env WEBMAIL_ENABLED 0)
    case $WEBMAIL_ENABLED in 0) dg_web= ;; 1) dg_web=1 ;; *) die "WEBMAIL_ENABLED is yes or no, not '$WEBMAIL_ENABLED'" ;; esac
    dg_web_port=$(pick compose.env WEBMAIL_PORT 5450)
    case $dg_web_port in 0*|*[!0-9]*) die "WEBMAIL_PORT is a port, not '$dg_web_port'" ;; esac
    [ "$dg_web_port" -le 65535 ] || die "WEBMAIL_PORT is a port, not '$dg_web_port'"
    [ -z "$dg_web" ] || {
        [ "$dg_web_port" != "$upload_port" ] || die "WEBMAIL_PORT=$dg_web_port is the uploads' port (UPLOAD_PORT)"
        ! is_on web || [ "$dg_web_port" != "$(keep compose.env WEB_PORT 5446)" ] || die "WEBMAIL_PORT=$dg_web_port is the web client's port (WEB_PORT)"
    }
    # the first three numbers of web mail's own small network: the mail
    # server knows web mail by its address there
    dg_web_net=$(pick compose.env WEBMAIL_NET 10.254.25)
    is_ip "$dg_web_net.0" || die "WEBMAIL_NET is the first three numbers of a private network, such as 10.254.25, not '$dg_web_net'"
}

# What needs the common settings (who may register, the quotas), after they are
# settled and still before anything is written.
deltagram_check_last() {
    # the mail host's name: the domain itself; in a cluster the domain is every
    # node's address and mail runs on one, so a name of its own
    dg_name=$DOMAIN dg_servers=$SERVER:5222
    # (the other nodes by their name `nodes`, where there are any: a name that
    # is none would leave a wrong password without a clear no)
    if [ "$mode" = cluster ]; then
        dg_name=mail.$DOMAIN
        for n in $cluster; do [ "$n" = "$node" ] || dg_servers=$SERVER:5222,nodes:5222; done
    fi
    # strangers may make an account: then they may send, signed as the domain
    dg_open=$(pick compose.env MAIL_FOR_EVERYBODY 0)
    case $dg_open in 0|1) ;; *) die "MAIL_FOR_EVERYBODY is yes or no, not '$dg_open'" ;; esac
    [ "$dg_open" = 1 ] || { [ "$registration" != open ] && ! has_word captcha $ways; } ||
        die "WITH_DELTAGRAM=yes where strangers may make an account (REGISTRATION=$registration${ways:+, by $ways}): one of them could send mail to the whole world as somebody@$DOMAIN, signed by you, until your address and your domain are on block lists; and whoever takes a name first gets that name's mail. Either REGISTRATION=restricted REGISTRATION_VIA=invite, or, if it is meant, say so once: MAIL_FOR_EVERYBODY=yes (docs/deltagram.md)"
    # a mailbox has the room a person's messages have; what is past it is refused to its sender, never deleted
    # (strangers fill a mailbox, not only its owner: where nobody named a size it is 1 GiB)
    case $quota_said/$message_quota in 0/*) dg_quota=1073741824 ;; 1/unlimited) dg_quota=0 ;; *) dg_quota=$message_quota ;; esac
    [ "$dg_quota" = 0 ] || [ "$dg_quota" -ge "${dg_size:-104857600}" ] ||
        die "QUOTA_MESSAGES is the size of a mailbox too, and the largest mail (MAIL_SIZE, ${dg_size:-104857600} bytes) would not go into one of $dg_quota: a larger QUOTA_MESSAGES or a smaller MAIL_SIZE"
    # last, since it stops the old gateway for some seconds: its queue, before
    # anything is written, so that a refusal leaves that deployment whole
    dg_drop=
    if dg_old && was_on deltagram; then
        dg_project=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}
        "$ENGINE" volume inspect "${dg_project}_deltagram" >/dev/null 2>&1 ||
            die "this deployment ran $dg_was, and its volume ${dg_project}_deltagram, with the users' store, is not here: 0.1 would start with an empty one. Restore it first (docs/update-backup.md). Nothing was written"
        if dg_queue "$dg_project" "$DELTAGRAM_IMAGE"; then dg_again
        else
            dg_again
            [ -n "$dg_count" ] || die "the new gateway does not start on the old one's store: $(echo "$dg_said" | tail -3). Nothing was written, and the deployment is as it was"
            [ "${DROP_OLD_QUEUE:-}" = 1 ] ||
                die "$dg_count still wait to be sent in the queue of $dg_was, and 0.1 cannot send them. Nothing was written$([ -z "$dg_ran" ] || echo ", and the old gateway goes on sending"). Either run this again later, when the queue is empty: what cannot be delivered goes back to its sender within days. Or give those mails up, once and for good: the same make env with DROP_OLD_QUEUE=1; make up then drops them and logs each"
            dg_drop=1
        fi
    fi
}

# The server's map for the listener, after the frame made it for
# delta.<domain>: email.<domain> beside it with a secret of its own, kept
# when it has one. Only while the part is on: a deployment without it keeps
# its line as it is.
deltagram_secrets() {
    secret_email=$(sed -n "s/^EJABBERD_MACRO_DELTA_COMPONENT=.*[{ ]email\.$DOMAIN: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env")
    if ! is_on deltagram; then
        # turned off now: what is on its way goes nowhere meanwhile
        ! was_on deltagram || {
            dg_i=$("$ENGINE" ps -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}" --filter "label=com.docker.compose.service=mailhost" 2>/dev/null) || dg_i=
            dg_n=$([ -z "$dg_i" ] || "$ENGINE" exec $dg_i postqueue -p 2>/dev/null | sed -n 's/^-- .* in \([0-9]*\) Requests*\.$/\1/p') || dg_n=
            echo "make env: mail: off from the next make up on. The mailboxes, the queue, the gateway's store and the keys stay${dg_n:+; $dg_n mails still wait to go out, and after two days without the mail server they go back as failures: before make up wait until docker compose exec mailhost postqueue -p shows none, or leave them}. Change the MX record of $DOMAIN: mail for it finds nobody here" >&2; }
        return 0
    fi
    [ -n "$secret_email" ] || secret_email=e$(rand)
    want="{delta.$DOMAIN: {password: $secret_delta}, email.$DOMAIN: {password: $secret_email}}"
    [ "$(sed -n 's/^EJABBERD_MACRO_DELTA_COMPONENT=//p' "$state/secrets.env")" = "$want" ] || {
        (umask 077; { grep -v '^EJABBERD_MACRO_DELTA_COMPONENT=' "$state/secrets.env" || :
            echo "EJABBERD_MACRO_DELTA_COMPONENT=$want"; } > "$state/secrets.env.tmp")
        mv "$state/secrets.env.tmp" "$state/secrets.env"
    }
}

deltagram_compose() {   # compose.env's lines
    printf '%s\n' "MAIL_ADMIN=$dg_admin" "MAIL_NAME=$dg_name"
    [ "$dg_open" = 0 ] || echo "MAIL_FOR_EVERYBODY=1"
    [ -z "$dg_web" ] || printf '%s\n' "WEBMAIL_ENABLED=1" "WEBMAIL_PORT=$dg_web_port" "WEBMAIL_NET=$dg_web_net"
}
deltagram_files() { [ -z "$dg_web" ] || echo compose/webmail.yaml; }

dg_env() {  # dg_env FILE NOTE LINE...: the lines, then every other KEY=value line of FILE as it was, but the settings that are gone
    f=$1 note=$2; shift 2
    own=" $(for l; do printf '%s ' "${l%%=*}"; done)$dg_gone "
    (umask 077; { printf '%s\n' "# make env: $note (rewritten by every make env WITH_DELTAGRAM=yes;" \
        '# other KEY=value lines added by hand are kept, after these)'
        for l; do [ -z "${l#*=}" ] || printf '%s\n' "$l"; done
        [ ! -f "$f" ] || grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$f" | while IFS= read -r l; do
            case $own in *" ${l%%=*} "*) ;; *) printf '%s\n' "$l" ;; esac
        done; } > "$f.tmp")
    mv "$f.tmp" "$f"
}

# the two env files, and the gateway's two keys made by its own postimeesd
# as root in a container of its image (the state directory is the host
# user's), handed to the container's user, 0400; dkim-keygen's stdout is the
# DNS record, kept for make dns
deltagram_write() {
    dir=$state/deltagram
    mkdir -p "$dir" "$state/mailhost"
    mkdir -p "$state/mailhost/secret"
    chmod 0700 "$dir" "$state/mailhost" "$state/mailhost/secret"
    # sizes of somebody's own: scripts/quota.sh writes them, and here they are taken from the server when it runs
    mkdir -p "$state/mailhost/quota"; chmod 0755 "$state/mailhost/quota"
    [ -e "$state/mailhost/quota/sizes" ] || : > "$state/mailhost/quota/sizes"
    . "$here/components/deltagram/quota.sh"
    dg_i=$("$ENGINE" ps -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}" --filter "label=com.docker.compose.service=$SERVER" 2>/dev/null | sed -n 1p) || dg_i=
    [ -z "$dg_i" ] || ! dg_l=$("$here/scripts/quota.sh" "$DOMAIN" list 2>/dev/null </dev/null) || dg_sizes "$dg_l"
    dg_secret=$state/mailhost/secret/smarthost-password
    if [ -z "$dg_smart_user" ]; then rm -f "$dg_secret"
    elif [ -n "$dg_smart_pass" ]; then
        [ "$(cat "$dg_secret" 2>/dev/null)" = "$dg_smart_pass" ] || dg_smart_since=$(date +%s)
        (umask 077; printf '%s\n' "$dg_smart_pass" > "$dg_secret.tmp"); mv "$dg_secret.tmp" "$dg_secret"
    fi
    # (the mail server reads it as it starts: the time it was changed, in its settings, makes the next make up start it anew)
    [ -z "$dg_smart_user" ] || dg_smart_since=${dg_smart_since:-$(saved mailhost/env MAIL_SMARTHOST_PASSWORD_OF || :)}
    if dg_old; then
        { echo "$dg_was"; [ -z "$dg_drop" ] || echo drop; } > "$dir/old-queue"
        echo "make env: mail: this deployment ran $dg_was, which was its own mail server. Now $DELTAGRAM_IMAGE runs with a mail server beside it: the users' store, the master key and the DKIM key are taken over. The old gateway runs until make up$([ -z "$dg_drop" ] || echo ", which drops the mails in its queue and logs each"). The MX record, the certificate and the PTR stay $DOMAIN's. LEGACY_MX and DELTAGRAM_STRANGERS are gone$(o=$(saved deltagram/env LEGACY_MX || :) && [ -n "$o" ] && echo "; mail that went on to $o now stays in mailboxes here")${dg_smart_was:+; mail still leaves by $dg_smart, whose certificate is checked now}" >&2
    fi
    # (what 0.0.6 had and 0.1 has not)
    dg_gone="LEGACY_MX SMARTHOST DELTAGRAM_STRANGERS DELTAGRAM_SMTP DELTAGRAM_QUEUE_DAYS"
    # the uploads' host, by whatever address it has from here (behind NAT, or
    # with a name server of your own, a private one, which the engine else refuses)
    dg_up=${upload_url#*://} dg_up=${dg_up%%/*}
    case $dg_up in *]|*:*) ;; *) case $upload_url in http://*) dg_up=$dg_up:80 ;; *) dg_up=$dg_up:443 ;; esac ;; esac
    dg_env "$dir/env" "the Delta Chat gateway" \
        "DELTAGRAM_DOMAIN=delta.$DOMAIN" "COMPONENT_SECRET=$secret_delta" \
        "DELTAGRAM_PLAIN_JID=email.$DOMAIN" "PLAIN_COMPONENT_SECRET=$secret_email" \
        "MAIL_DOMAIN=$DOMAIN" "MAIL_HOST=$dg_name" \
        "DELTAGRAM_MILTER=unix:/run/deltagram/milter.sock" "DELTAGRAM_LMTP=unix:/run/deltagram/lmtp.sock" \
        "DELTAGRAM_INNER=unix:/run/deltagram/inner.sock" "DELTAGRAM_INNER_SHORT=unix:/run/deltagram/inner-short.sock" \
        "DELTAGRAM_ADAPTER_CMD=/usr/local/bin/adapter" "DELTAGRAM_MEDIA_MAX=$dg_size" \
        "DELTAGRAM_FETCH_ALLOW=$dg_up" "DELTAGRAM_OUT_OPEN=$dg_open_out" "DELTAGRAM_OUT_SEALED=$dg_sealed_out"
    dg_env "$state/mailhost/env" "the mail server beside deltagram" \
        "MAIL_DOMAIN=$DOMAIN" "MAIL_HOSTNAME=$dg_name" "MAIL_ADMIN=$dg_admin@$DOMAIN" \
        "XMPP_SERVER=$dg_servers" "XMPP_TLS_NAME=$DOMAIN" \
        "MAIL_QUOTA=$dg_quota" "MAIL_SIZE=$dg_size" "MAIL_OUT_TLS=$dg_out_tls" "MAIL_BLOCKLISTS=$dg_lists" \
        "MAIL_SMARTHOST=$dg_smart" "MAIL_SMARTHOST_USER=$dg_smart_user" "MAIL_SMARTHOST_PASSWORD_OF=${dg_smart_since:-}" \
        "WEBMAIL_ADDRESS=${dg_web:+$dg_web_net.3}"
    # (on a host of a cluster where mail does not run: its settings alone. The keys are the other host's, and come with its state)
    ! elsewhere deltagram || return 0
    postimeesd() {   # postimeesd ARGS...: the gateway's engine, as root, the state directory at /k
        "$ENGINE" run --rm --user 0 --entrypoint postimeesd -v "$dir:/k:Z" "$DELTAGRAM_IMAGE" "$@"
    }
    if [ ! -e "$dir/key" ]; then
        postimeesd keygen -o /k/key -owner 65534:65534 ||
            die "the master key: postimeesd keygen in $DELTAGRAM_IMAGE failed"
    fi
    if [ ! -e "$dir/dkim.pem" ]; then
        rm -f "$dir/dkim.pem.tmp"
        postimeesd dkim-keygen -o /k/dkim.pem.tmp > "$dir/dkim.txt.tmp" ||
            { rm -f "$dir/dkim.txt.tmp"; die "the DKIM key: postimeesd dkim-keygen in $DELTAGRAM_IMAGE failed"; }
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$DELTAGRAM_IMAGE" \
            -c 'chown 65534:65534 /k/dkim.pem.tmp && chmod 0400 /k/dkim.pem.tmp && mv /k/dkim.pem.tmp /k/dkim.pem'
        mv "$dir/dkim.txt.tmp" "$dir/dkim.txt"
    fi
    echo "make env: mail: this host is now the mail server of $DOMAIN: port 25 has to be open to the world, in and out (some hosting providers block it: ask yours first; out can go by MAIL_SMARTHOST), $dg_name needs a certificate from a public CA, and the domain the records make dns DOMAIN=$DOMAIN IP=$IP WITH_DELTAGRAM=yes prints" >&2
    echo "make env: mail: delta.$DOMAIN for Delta Chat, email.$DOMAIN for ordinary mail; postmaster@ and abuse@ go to $dg_admin@$DOMAIN, an account that has to be there${dg_web:+; web mail on 127.0.0.1:$dg_web_port, for your HTTPS proxy}. Back up state/$DOMAIN/deltagram (the master key and the DKIM key), apart from the volumes (docs/update-backup.md)" >&2
    [ -z "$dg_smart" ] ||
        echo "make env: mail: every mail leaves by $dg_smart, which reads what is not encrypted. Its provider says what the SPF record of $DOMAIN must have for it, mostly an include: (docs/deltagram.md, \"Through another server\")" >&2
    [ "$quota_said" = 1 ] ||
        echo "make env: mail: a mailbox holds 1 GiB, since strangers can fill it; full, it takes no more mail, the sender is told, and nothing is deleted. QUOTA_MESSAGES= sets another size for everybody (its chats too), scripts/quota.sh $DOMAIN set ann messages 5G for one person; unlimited is a size too" >&2
    [ -z "$dg_lists" ] ||
        echo "make env: mail: $dg_lists is asked about the address of every server that brings mail, and so learns who writes to you. MAIL_BLOCKLISTS=none turns it off (docs/deltagram.md)" >&2
    # every client of a published port comes from one address there: the
    # bounds on guessing and on strangers would be one for the whole world
    if { [ "${ENGINE##*/}" = podman ] && [ "$(id -u)" != 0 ]; } || "$ENGINE" info 2>/dev/null | grep -qx ' *rootless'; then
        echo "make env: mail: WARNING: a rootless engine hides the clients' addresses from the mail server: one stranger who guesses passwords can keep everybody's new mail programs out, and SPF and the block lists do nothing. Run the mail side with Docker or Podman as root" >&2
    fi
}
