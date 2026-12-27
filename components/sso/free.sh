# scripts/free-name.sh: the person at the provider who had the account has it no more; the page would give them the next owner's
sso_ties() { echo "the tie to the person at the provider (shut them there first, else their next visit makes the account anew)"; }
sso_free() {    # sso_free ADDRESS
    [ "${1#*@}" = "$DOMAIN" ] || { echo "nobody of ${1#*@} is there"; return 0; }
    sso_said=$(compose exec -T sso /sso ctl forget "${1%@*}" 2>&1) || {
        case $sso_said in *"no person has the account"*) echo "nobody had it"; return 0 ;; esac
        echo "$sso_said"; return 1; }
    echo "nobody's now"
}
