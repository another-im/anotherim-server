# tests/matrix.sh's media block (8), sourced after scenarios.sh and calls.sh
# (their functions and variables: check, has, run, bg, rx, want, compose,
# ANN, GW, tmp). Files cross the fork through the server's upload store
# (mod_matrix_gw_media, README "Matrix files"); in the rig that store is
# tests/matrix/store.py in the client container, store.test:9443, which
# mod_s3_upload presigns its slots into (UPLOAD_URL in matrix.sh's make env).
# Matrix user gina (mxmedia.py), ann on XMPP (xmpp.py's upload, share and
# fetch). MATRIX_ONLY="8" or MATRIX_ONLY=media runs it alone.

if want 8 || want media; then
    set +e
    GINA=gina%synapse.test@$GW
    STORE=https://store.test:9443/files/
    mxm() { compose exec -T client python3 /rig/mxmedia.py "$@"; }

    # gina's direct chat with ann, as in block 2
    rx ann0 "expect:type=chat from=$GINA.* body=hello-ann:30"
    run gina0 mxm gina dm:@ann:another.test send:dm:hello-ann "expect:dm:membership=join state_key=@ann:another.test:30"
    wait
    check "8 gina's direct chat with ann is up" has "$tmp/gina0" "membership=join"

    # ann -> gina: a file put in the store through a XEP-0363 slot, shared
    # (XEP-0447) in the chat; gina gets an m.image whose mxc is another.test's,
    # and Synapse fetches it over the federation's authenticated media
    run ann1 xmpp $ANN upload:photo.png "share:$GINA:last:photo.png:image/png:0"
    asha=$(sed -n 's/^uploaded [^ ]* \([0-9a-f]*\) .*/\1/p' "$tmp/ann1")
    check "8 ann's file is in the store through a slot of upload.another.test" has "$tmp/ann1" "^uploaded $(re "$STORE")"
    run gina1 mxm gina "expect:dm:m.room.message from=@ann:another.test .*msgtype=m.image url=mxc://another.test/[A-Za-z0-9_-]+ mime=image/png:30"
    check "8 ann's XEP-0447 share is gina's m.image, an mxc of another.test" has "$tmp/gina1" "msgtype=m.image url=mxc://another.test/"
    amxc=$(sed -n 's/.* url=\(mxc:[^ ]*\).*/\1/p' "$tmp/gina1" | head -1)
    run gina2 mxm gina "download:${amxc:-mxc://another.test/none}"
    check "8 Synapse downloads it through /_matrix/federation/v1/media/download: ann's bytes" \
        test -n "$asha" -a "$(sed -n 's/^downloaded \([0-9a-f]*\) .*/\1/p' "$tmp/gina2")" = "$asha"

    # gina -> ann: an m.image uploaded to Synapse; the gateway fetches it
    # over the federation, puts it in the store, and ann gets a share of
    # the store's copy, the same bytes
    rx ann3 "expect:type=chat from=$GINA.* oob=$(re "$STORE")[^ ]+ sfs=image/png,cat.png,[0-9]+:60" fetch:last-seen
    run gina3 mxm gina image:dm:cat.png
    wait
    gsha=$(sed -n 's/^uploaded [^ ]* \([0-9a-f]*\) .*/\1/p' "$tmp/gina3")
    check "8 gina's m.image reaches ann as a share (XEP-0066, XEP-0447) of the store's copy" \
        has "$tmp/ann3" "oob=$(re "$STORE")"
    check "8 the store's copy is gina's bytes" test -n "$gsha" -a "$(sed -n 's/^fetched \([0-9a-f]*\) .*/\1/p' "$tmp/ann3")" = "$gsha"

    # AUDIT-A A1: a hostile Matrix server (tests/matrix/evil.py as
    # store.test:9444, under store.test's certificate) names the gateway's
    # own admin API (http://127.0.0.1:5280/api/register) as its file's
    # Location (and its status; the API itself answers neither without
    # the admin's token), as the legacy endpoint's redirect, and an https address
    # of the rig's private network; the gateway fetches none of them (a
    # refusal logged, not-allowed to ann, no account made), and still
    # follows a Location into the store (the control: the server was asked)
    compose exec -T client sh -c 'nohup python3 /rig/evil.py 9444 /store.crt /store.key >/tmp/evil.log 2>&1 &'
    sleep 2
    xme() { compose exec -T client python3 /rig/xmppe2e.py "$@"; }
    mf() { printf "iq:$GW:get:<media-fetch xmlns='https://ns.another.im/megolm/0' mxc='mxc://store.test:9444/%s'/>" "$1"; }
    run ssrf xme $ANN "$(mf ssrf)" "$(mf ssrfread)" "$(mf ssrfold)" "$(mf private)" "$(mf store)"
    check "8 A1: the admin API on the loopback (Location, legacy redirect) and a private https address: not-allowed" \
        test "$(grep -c '^iq error not-allowed' "$tmp/ssrf")" = 4
    check "8 A1: a Location into the store is still followed" \
        has "$tmp/ssrf" "^iq result media-fetch .*url=https://store.test:9443/files/"
    check "8 A1: the hostile server was asked for all five" \
        test "$(compose exec -T client cat /tmp/evil.log | grep -c 'GET /_matrix/federation/v1/media/download/')" -ge 5
    check "8 A1: the gateway logged its refusals" logged "refused to fetch from http://127.0.0.1" "remote server named"
    noacct() { ! ctl registered_users another.test | grep -q pwned; }
    check "8 A1: no account was made through the admin API" noacct
fi
