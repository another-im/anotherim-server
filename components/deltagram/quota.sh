# The mail side's part of scripts/quota.sh and make env: somebody's own limit on
# messages is their mailbox's size too. The mail server reads it from
# state/<domain>/mailhost/quota/sizes, a line for each (Dovecot's passwd-file),
# which it looks at anew when it changes; so it need not run here.
dg_line() { echo "$1:::::::userdb_quota_storage_size=${2}B"; }    # dg_line ADDRESS BYTES, 0 for no bound
dg_put() {  # stdin: the file, whole
    (umask 022; cat > "$state/mailhost/quota/sizes.tmp") && chmod 0644 "$state/mailhost/quota/sizes.tmp" && mv "$state/mailhost/quota/sizes.tmp" "$state/mailhost/quota/sizes"
}
# deltagram_quota ADDRESS JSON: the server's answer to a limit set or taken back
deltagram_quota() {
    [ -d "$state/mailhost/quota" ] && [ "${1#*@}" = "$DOMAIN" ] || return 0
    dg_m=$(echo "$2" | sed -n 's/.*"messages":{\([^}]*\)}.*/\1/p')
    dg_v=$(echo "$dg_m" | sed -n 's/.*"limit":\(null\|[0-9][0-9]*\).*/\1/p')
    [ -n "$dg_v" ] || return 0
    [ "$dg_v" != null ] || dg_v=0
    { awk -F: -v a="$1" '$1 != a' "$state/mailhost/quota/sizes" 2>/dev/null || :
      ! echo "$dg_m" | grep '"own":true' >/dev/null || dg_line "$1" "$dg_v"; } | dg_put
    ! has_word deltagram $(saved compose.env PARTS_ELSEWHERE || :) ||
        echo "quota.sh: mail runs on another host of the cluster: run the same there, for the size of the mailbox" >&2
}
# dg_sizes JSON: all of them, from the server's list of those with limits of their own
dg_sizes() {
    case $1 in *'"accounts":['*) ;; *) return 0 ;; esac
    # (an entry a line; the accounts' end where the gateways' list begins, and those have no "account")
    echo "$1" | sed 's/.*"accounts":\[//; s/"gateways":.*//; s/{"account":/\n&/g' | while read -r dg_a; do
        dg_v=$(echo "$dg_a" | sed -n 's/.*"messages":\(null\|[0-9][0-9]*\).*/\1/p')
        [ -z "$dg_v" ] || dg_line "$(echo "$dg_a" | sed -n 's/.*"account":"\([^"]*\)".*/\1/p')" "$([ "$dg_v" = null ] && echo 0 || echo "$dg_v")"
    done | dg_put
}
