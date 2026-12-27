# scripts/free-name.sh: the mailbox is moved aside, and the gateway's key, contacts and files with it (docs/deltagram.md); not deleted.
# Done only when the gateway has followed: it reads what is aside once a minute and at its start, and until then it would
# serve the next owner with the old one's things. So with the gateway down the name stays shut.
deltagram_ties() { echo "the mailbox, the mail key and the mail contacts: put aside, not deleted"; }
deltagram_free() {  # deltagram_free ADDRESS
    [ "${1#*@}" = "$DOMAIN" ] || { echo "no mail at ${1#*@}"; return 0; }
    dg_said=$(compose exec -T mailhost adapter aside "$1" 2>&1) || { echo "$dg_said"; return 1; }
    dg_at=$(printf '%s\n' "$dg_said" | sed -n 's/^{"since": \([0-9]*\)}.*/\1/p') dg_n=0
    [ -n "$dg_at" ] || {
        echo "the mailbox is aside, but this mail server and its gateway are older than 0.1-rc3 and keep the old one's key and contacts (it said: $dg_said). Newer images: make env ... DELTAGRAM_IMAGE=... MAILHOST_IMAGE=..., then make up"
        return 1; }
    while [ $dg_n -lt "${DELTAGRAM_FOLLOWS:-100}" ]; do
        dg_seen=$(compose exec -T mailhost stat -c %Y /srv/mail/aside/.looked 2>/dev/null | tr -d '\r') || dg_seen=
        if [ "${dg_seen:-0}" -gt "$dg_at" ] 2>/dev/null; then sleep 3; echo "put aside, and the gateway has followed"; return 0; fi
        sleep 5; dg_n=$((dg_n + 5))
    done
    echo "the mailbox is aside, but the gateway has not followed: it still holds the old one's key and contacts. Does it run?"
    return 1
}
