# tests/matrix.sh's content block (9), sourced after scenarios.sh, calls.sh
# and media.sh (their functions and variables: check, has, hasid, re, run,
# bg, want, compose, fed, ANN, GW, tmp). What a message carries besides its
# text, both ways (mod_matrix_gw_content, mod_matrix_gw_profile; README
# "What crosses"): profiles with avatars, XEP-0172 names, a Matrix user's
# vCard and presence, replies, mentions, places, polls (urn:fluux:poll:0 and
# MSC3381), stickers, receipts, msgtypes. Matrix user hana (mxcontent.py),
# ann on XMPP (xmppcontent.py). MATRIX_ONLY=9 or MATRIX_ONLY=content runs it
# alone.

if want 9 || want content; then
    set +e
    HANA=hana%synapse.test@$GW
    mxt() { compose exec -T client python3 /rig/mxcontent.py "$@"; }
    xmt() { compose exec -T client python3 /rig/xmppcontent.py "$@"; }
    # rxt NAME STEP...: ann online in the background (xmppcontent.py)
    rxt() { local n=$1; shift; bg "$n" xmt $ANN "$@"; sleep 3; }
    sentid() { sed -n 's/^sent \([^ ]*\)$/\1/p' "$1" | head -1; }
    P1='1️⃣' P2='2️⃣'

    # ---- profiles: ann's vCard photo is her avatar_url, an mxc of ours that
    # Synapse downloads; hana's name and avatar reach ann
    run c_v xmt $ANN "vcardphoto:Ann Example"
    asha=$(sed -n 's/^vcard result \([0-9a-f]*\)$/\1/p' "$tmp/c_v")
    run c_p fed GET '/_matrix/federation/v1/query/profile?user_id=@ann:another.test&field=avatar_url'
    check "9 query/profile answers ann's avatar_url: her vCard photo as an mxc of another.test" \
        has "$tmp/c_p" '^200 .*"avatar_url":"mxc://another.test/[A-Za-z0-9_-]+"'
    run c_mp mxt hana "displayname:Hana H" avatar:hana.png "profilefull:@ann:another.test"
    hsha=$(sed -n 's/^avatar [^ ]* \([0-9a-f]*\) .*/\1/p' "$tmp/c_mp")
    hmxc=$(sed -n 's/^avatar \([^ ]*\) .*/\1/p' "$tmp/c_mp")
    amxc=$(sed -n 's/^profile .* avatar=\(mxc:[^ ]*\).*/\1/p' "$tmp/c_mp")
    check "9 Synapse reads ann's display name and avatar over federation" \
        has "$tmp/c_mp" "^profile name=Ann Example avatar=mxc://another.test/"
    run c_mf mxt hana "fetchmxc:${amxc:-mxc://another.test/none}"
    check "9 Synapse downloads ann's avatar: her vCard photo's bytes" \
        test -n "$asha" -a "$(sed -n 's/^fetched \([0-9a-f]*\) .*/\1/p' "$tmp/c_mf")" = "$asha"

    # hana's direct chat; her messages name her (XEP-0172) and carry their
    # event id (XEP-0359)
    rxt c_a1 "expect:type=chat from=$HANA.* body=hello-ann.*:30"
    run c_h1 mxt hana dm:@ann:another.test send:dm:hello-ann "expect:dm:membership=join state_key=@ann:another.test:30"
    wait
    check "9 hana's message names her: XEP-0172 <nick/> of her m.room.member" has "$tmp/c_a1" "body=hello-ann.* nick=Hana H"
    check "9 a direct chat's message carries its event id as XEP-0359 stanza-id" \
        has "$tmp/c_a1" "^message .* id=([^ ]+) .*stanza-id=\\1"
    run c_a2 xmt $ANN "vcardget:$HANA"
    check "9 a vcard-temp get on hana's JID: her name, her avatar's bytes" \
        has "$tmp/c_a2" "^vcard fn=Hana H nick=Hana H photo=image/png,${hsha:-none}$"
    run c_a3 xmt $ANN "subscribe:$HANA" "expect:presence from=$HANA type=subscribed:20"
    check "9 a subscription to hana's JID is accepted" has "$tmp/c_a3" "type=subscribed"
    run c_a4 xmt $ANN "expect:presence from=$HANA type=unavailable photo=${hsha:-none}:30"
    check "9 ann's login probe is answered: unavailable (no m.presence), the XEP-0153 hash and the nick" \
        has "$tmp/c_a4" "type=unavailable photo=${hsha:-none} nick=Hana H"

    # ---- replies (XEP-0461 <-> m.in_reply_to), the fallbacks stripped
    rxt c_a5 "expect:type=chat from=$HANA.* body=question-1:30"
    run c_h5 mxt hana send:dm:question-1
    wait
    qid=$(sentid "$tmp/c_h5")
    rxt c_a6 "raw:$HANA:chat:<body>&gt; question-1"$'\n'"answer-1</body><reply xmlns='urn:xmpp:reply:0' to='$HANA' id='$qid'/><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'><body start='0' end='13'/></fallback>" \
        "expect:type=chat from=$HANA.* reply=:40"
    run c_h6 mxt hana "expect:dm:m.room.message from=@ann:another.test body=answer-1 relates=reply:$(re "$qid") .*mentions=@hana:synapse.test:30" \
        "raw:dm:m.room.message:{\"msgtype\":\"m.text\",\"body\":\"> <@ann:another.test> answer-1\\n\\nthanks-1\",\"m.relates_to\":{\"m.in_reply_to\":{\"event_id\":\"{seen}\"}}}"
    wait
    aid=$(sentid "$tmp/c_a6")
    check "9 ann's XEP-0461 reply is hana's m.in_reply_to, its quote cut, hana mentioned" \
        has "$tmp/c_h6" "body=answer-1 relates=reply:$(re "$qid")"
    check "9 hana's m.in_reply_to reaches ann as <reply/> to her message, Matrix's fallback stripped, a quote of her own" \
        hasid "$tmp/c_a6" "body=> answer-1\\\\nthanks-1 .*reply=" "$aid,ann@another.test fallback=urn:xmpp:reply:0:0-11"
    rxt c_a7 "expect:type=chat from=$HANA.* reply=$(re "$qid"):30"
    run c_h7 mxt hana "raw:dm:m.room.message:{\"msgtype\":\"m.text\",\"body\":\"thread-1\",\"m.relates_to\":{\"rel_type\":\"m.thread\",\"event_id\":\"$qid\",\"is_falling_back\":true,\"m.in_reply_to\":{\"event_id\":\"$qid\"}}}"
    wait
    check "9 a thread message is a reply to its parent on the XMPP side" has "$tmp/c_a7" "thread-1 .*reply=$(re "$qid")"

    # ---- mentions (XEP-0372 <-> m.mentions)
    rxt c_a8 "raw:$HANA:chat:<body>hana: look</body><reference xmlns='urn:xmpp:reference:0' type='mention' uri='xmpp:$HANA' begin='0' end='4'/>" \
        "expect:type=chat from=$HANA.* body=Ann Example: see:30"
    run c_h8 mxt hana "expect:dm:m.room.message from=@ann:another.test body=hana: look .*mentions=@hana:synapse.test:30" \
        "raw:dm:m.room.message:{\"msgtype\":\"m.text\",\"body\":\"Ann Example: see\",\"m.mentions\":{\"user_ids\":[\"@ann:another.test\"]},\"format\":\"org.matrix.custom.html\",\"formatted_body\":\"<a href=\\\"https://matrix.to/#/@ann:another.test\\\">Ann Example</a>: see\"}"
    wait
    check "9 ann's XEP-0372 mention is hana's m.mentions" has "$tmp/c_h8" "body=hana: look .*mentions=@hana:synapse.test"
    check "9 hana's m.mentions pill reaches ann as a reference over her name; the HTML dropped" \
        has "$tmp/c_a8" "body=Ann Example: see .*ref=xmpp:ann@another.test@0-11"

    # ---- places (XEP-0080 <-> m.location)
    rxt c_a9 "raw:$HANA:chat:<body>geo:52.52,13.405;u=20</body><geoloc xmlns='http://jabber.org/protocol/geoloc'><accuracy>20</accuracy><description>Berlin</description><lat>52.52</lat><lon>13.405</lon></geoloc>" \
        "expect:type=chat from=$HANA.* geoloc=:30"
    run c_h9 mxt hana "expect:dm:m.room.message from=@ann:another.test .*msgtype=m.location geo=geo:52.52,13.405;u=20:30" \
        "raw:dm:m.room.message:{\"msgtype\":\"m.location\",\"body\":\"Big Ben\",\"geo_uri\":\"geo:51.5007,-0.1246\"}"
    wait
    check "9 ann's <geoloc/> is hana's m.location" has "$tmp/c_h9" "msgtype=m.location geo=geo:52.52,13.405;u=20"
    check "9 hana's m.location reaches ann as a geo: URI body and <geoloc/>" \
        has "$tmp/c_a9" "body=geo:51.5007,-0.1246 .*geoloc=51.5007,-0.1246,Big Ben"

    # ---- polls (urn:fluux:poll:0 <-> MSC3381): ann's poll, hana's vote,
    # ann's vote by reaction, ann's close; hana's poll, ann's vote, hana's end
    rxt c_a10 "raw:$HANA:chat:<body>Poll: Lunch?</body><poll xmlns='urn:fluux:poll:0'><title>Lunch?</title><option emoji='$P1'>Pizza</option><option emoji='$P2'>Sushi</option></poll><store xmlns='urn:xmpp:hints'/>" \
        "expect:type=chat from=$HANA.* reactions=[^ ]*$P2:40" "react:$HANA:last:$P1" sleep:3 \
        "raw:$HANA:chat:<body>Poll closed: Lunch?</body><poll-closed xmlns='urn:fluux:poll:0' message-id='{last}'><title>Lunch?</title></poll-closed>"
    run c_h10 mxt hana "expect:dm:org.matrix.msc3381.poll.start from=@ann:another.test .*poll=Lunch.*$P1:Pizza,$P2:Sushi:30" \
        "raw:dm:org.matrix.msc3381.poll.response:{\"m.relates_to\":{\"rel_type\":\"m.reference\",\"event_id\":\"{seen}\"},\"org.matrix.msc3381.poll.response\":{\"answers\":[\"$P2\"]}}" \
        "expect:dm:org.matrix.msc3381.poll.response from=@ann:another.test .*answers=$P1:30" \
        "expect:dm:org.matrix.msc3381.poll.end from=@ann:another.test .*relates=m.reference:.*:30"
    wait
    check "9 ann's poll is hana's org.matrix.msc3381.poll.start, the emojis as answer ids" has "$tmp/c_h10" "poll=Lunch.*$P1:Pizza,$P2:Sushi"
    check "9 hana's poll response reaches ann as her reaction with the answer's emoji" has "$tmp/c_a10" "reactions=[^ ]*:$P2"
    check "9 ann's reaction with a poll's emoji is hana's poll response" has "$tmp/c_h10" "poll.response from=@ann:another.test .*answers=$P1"
    check "9 ann's <poll-closed/> is hana's poll end" has "$tmp/c_h10" "poll.end from=@ann:another.test .*relates=m.reference"
    rxt c_a11 "expect:type=chat from=$HANA.* poll=Tea.*$P1:Yes,$P2:No:30" \
        "raw:$HANA:chat:<reactions xmlns='urn:xmpp:reactions:0' id='{seen}'><reaction>$P2</reaction></reactions><store xmlns='urn:xmpp:hints'/>" \
        "expect:type=chat from=$HANA.* poll-closed=:40"
    run c_h11 mxt hana "raw:dm:org.matrix.msc3381.poll.start:{\"org.matrix.msc3381.poll.start\":{\"question\":{\"org.matrix.msc1767.text\":\"Tea?\"},\"kind\":\"org.matrix.msc3381.poll.disclosed\",\"max_selections\":1,\"answers\":[{\"id\":\"y\",\"org.matrix.msc1767.text\":\"Yes\"},{\"id\":\"n\",\"org.matrix.msc1767.text\":\"No\"}]},\"org.matrix.msc1767.text\":\"Tea?\"}" \
        "expect:dm:org.matrix.msc3381.poll.response from=@ann:another.test .*answers=n:30" \
        "raw:dm:org.matrix.msc3381.poll.end:{\"m.relates_to\":{\"rel_type\":\"m.reference\",\"event_id\":\"{last}\"},\"org.matrix.msc3381.poll.end\":{},\"org.matrix.msc1767.text\":\"Ended\"}"
    wait
    check "9 hana's MSC3381 poll reaches ann as urn:fluux:poll:0, emojis by order" has "$tmp/c_a11" "poll=Tea.*$P1:Yes,$P2:No"
    check "9 ann's reaction on it is hana's poll response for that answer" has "$tmp/c_h11" "answers=n"
    check "9 hana's poll end reaches ann as <poll-closed/> with the tally" has "$tmp/c_a11" "poll-closed=[^|]*[|]$P1:0,$P2:1"

    # ---- stickers (XEP-0449 <-> m.sticker)
    rxt c_a12 upload:cat.png "raw:$HANA:chat:<body>{upload}</body><file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/png</media-type><desc>Cat sticker</desc><dimensions>8x8</dimensions></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='{upload}'/></sources></file-sharing><sticker xmlns='urn:xmpp:stickers:0'/><x xmlns='jabber:x:oob'><url>{upload}</url></x>" \
        "expect:type=chat from=$HANA.* oob=.* sticker:60"
    run c_h12 mxt hana "expect:dm:m.sticker from=@ann:another.test body=Cat sticker .*url=mxc://another.test/:30" \
        "raw:dm:m.sticker:{\"body\":\"Hana sticker\",\"url\":\"${hmxc:-mxc://synapse.test/none}\",\"info\":{\"mimetype\":\"image/png\",\"w\":8,\"h\":8}}"
    wait
    check "9 ann's XEP-0449 sticker is hana's m.sticker, an mxc of another.test" has "$tmp/c_h12" "m.sticker from=@ann:another.test body=Cat sticker"
    check "9 hana's m.sticker reaches ann as a share of the store's copy with <sticker/>" has "$tmp/c_a12" "oob=https://store.test:9443/.* sticker"

    # ---- receipts: Synapse took the event (XEP-0184, XEP-0333 received)
    run c_a13 xmt $ANN "raw:$HANA:chat:<body>receipt-1</body><request xmlns='urn:xmpp:receipts'/><markable xmlns='urn:xmpp:chat-markers:0'/>" \
        "expect:type=chat from=$HANA.* receipt=:30"
    rid=$(sentid "$tmp/c_a13")
    check "9 ann's message taken by Synapse: XEP-0184 and XEP-0333 <received/> from hana" \
        hasid "$tmp/c_a13" "receipt=" "$rid mreceived=$rid"

    # ---- msgtypes: m.server_notice, HTML dropped, m.emote
    rxt c_a14 "count:type=chat from=$HANA.* body=(notice-1|plain-1|/me waves):3:30"
    run c_h14 mxt hana "raw:dm:m.room.message:{\"msgtype\":\"m.server_notice\",\"body\":\"notice-1\",\"server_notice_type\":\"m.server_notice.usage_limit_reached\"}" \
        "raw:dm:m.room.message:{\"msgtype\":\"m.text\",\"body\":\"plain-1\",\"format\":\"org.matrix.custom.html\",\"formatted_body\":\"<b>plain-1</b>\"}" \
        "raw:dm:m.room.message:{\"msgtype\":\"m.emote\",\"body\":\"waves\"}"
    wait
    check "9 m.server_notice, an HTML message (its plain body) and m.emote (/me) reach ann" has "$tmp/c_a14" "^count 3$"
fi
