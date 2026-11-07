# tests/matrix.sh's rooms block, sourced after scenarios.sh, calls.sh and
# media.sh (their functions and variables: check, has, hasid, re, run, bg,
# want, compose, fed, ANN, GW, tmp). A Matrix room as a complete MUC room,
# both ways (mod_matrix_gw_muc.erl; README "Rooms"): Matrix users rhea,
# remy and rex on synapse.test (mxroom.py), ann on XMPP (xmpproom.py).
# MATRIX_ONLY=rooms runs it alone.

if want rooms; then
    set +e
    mr() { compose exec -T client python3 /rig/mxroom.py "$@"; }
    xr() { compose exec -T client python3 /rig/xmpproom.py "$@"; }
    R1="#rooms1%synapse.test@$GW"
    RHEA=rhea%synapse.test@$GW
    REMY=remy%synapse.test@$GW

    # ---- Matrix -> XMPP: members, their roles, the room's identity
    run r1a mr rhea "create:rooms1:Topic one"
    run r1b mr remy "join:#rooms1:synapse.test"
    bg annr1 xr $ANN "join:$R1/ann:0" \
        "expect:presence from=$R1/rhea:synapse.test affiliation=owner role=moderator jid=$RHEA .*occupant-id:30" \
        "expect:presence from=$R1/remy:synapse.test affiliation=member role=participant jid=$REMY:30" \
        "expect:presence from=$R1/ann:another.test .*codes=110:30" \
        "expect:presence from=$R1/remy:synapse.test affiliation=admin role=moderator:60" \
        "expect:presence from=$R1/rhea:synapse.test .*nick=Rhea R:60" \
        "expect:type=groupchat from=$R1/rhea:synapse.test .*subject=Topic two:60" \
        "expect:type=groupchat from=$R1 .*codes=104:60" \
        "expect:presence from=$R1 photo=[0-9a-f]{40}:60" \
        "roomvcard:$R1" "disco:$R1" \
        "expect:presence from=$R1/remy:synapse.test type=unavailable .*codes=307 .*actor=rhea:synapse.test reason=go away:60" \
        "expect:presence from=$R1/remy:synapse.test affiliation=:60" \
        "expect:presence from=$R1/remy:synapse.test type=unavailable affiliation=outcast .*codes=301:60" sleep:2
    run r1c mr rhea "expect:rooms1:membership=join state_key=@ann:another.test:30" \
        "power:rooms1:@remy:synapse.test:50" "displayname:Rhea R" "topic:rooms1:Topic two" \
        "name:rooms1:Rooms One" avatar:rooms1 sleep:8 "kickr:rooms1:@remy:synapse.test:go away"
    run r1d mr remy sleep:2 "join:#rooms1:synapse.test"
    run r1e mr rhea sleep:3 "ban:rooms1:@remy:synapse.test:banned"
    wait
    check "rooms occupants: affiliation and role from the power levels, the real JID, occupant-id (XEP-0421)" \
        has "$tmp/annr1" "from=$R1/rhea:synapse.test affiliation=owner role=moderator jid=$RHEA .*occupant-id"
    check "rooms a member made moderator (power level 50) is admin + moderator, live" \
        has "$tmp/annr1" "from=$R1/remy:synapse.test affiliation=admin role=moderator"
    check "rooms a display name change is the occupant's presence with XEP-0172 <nick/>" has "$tmp/annr1" "nick=Rhea R"
    check "rooms m.room.topic changed: a subject message from the setter" has "$tmp/annr1" "subject=Topic two"
    check "rooms m.room.name changed: status 104, disco#info's name" \
        sh -c "grep -q 'codes=104' '$tmp/annr1' && grep -q '^disco name=Rooms One ' '$tmp/annr1'"
    check "rooms disco#info: muc_open, muc_nonanonymous, occupant-id" \
        sh -c "grep '^disco ' '$tmp/annr1' | grep -q 'muc_nonanonymous.*muc_open.*urn:xmpp:occupant-id:0'"
    avsha=$(sed -n 's/^avatar [^ ]* \([0-9a-f]*\)$/\1/p' "$tmp/r1c")
    check "rooms m.room.avatar: the room's presence carries its SHA-1 (XEP-0153)" \
        hasid "$tmp/annr1" "from=$R1 photo=" "$avsha"
    check "rooms and the room's vCard has the picture" has "$tmp/annr1" "^vcard fn=Rooms One photo=image/png,[1-9]"
    check "rooms a kick is unavailable + 307 with actor and reason" has "$tmp/annr1" "codes=307 .*actor=rhea:synapse.test reason=go away"
    check "rooms a ban is unavailable + 301, affiliation outcast" has "$tmp/annr1" "type=unavailable affiliation=outcast .*codes=301"

    # ---- XMPP -> Matrix: admin requests, subject, form, invites, moderation
    bg annr2 xr $ANN "join:$R1/ann:0" "expect:presence from=$R1/ann:another.test .*codes=110:30" \
        "kick:$R1:rhea:synapse.test" \
        "expect:presence from=$R1/ann:another.test affiliation=owner role=moderator codes=110:60" \
        "aff:$R1:$REMY:none" "invite:$R1:$REMY" \
        "expect:presence from=$R1/remy:synapse.test affiliation=:90" \
        "role:$R1:remy:synapse.test:participant" "role:$R1:remy:synapse.test:moderator" sleep:2 \
        "kick:$R1:remy:synapse.test:bye remy" "aff:$R1:$REMY:outcast:no more" "list:$R1:outcast" \
        "subject:$R1:Topic three" "config:$R1:Rooms Uno:Topic three" \
        "expect:type=groupchat from=$R1/rhea:synapse.test .* body=moderate-me .*stanza-id=:90" \
        "moderate:$R1:last-seen:not here" sleep:3
    bg remy2 mr remy accept:60
    run r2 mr rhea "expect:rooms1:membership=join state_key=@ann:another.test:30" \
        "power:rooms1:@ann:another.test:100" sleep:20 "send:rooms1:moderate-me" \
        "expect:rooms1:m.room.member from=@ann:another.test membership=leave state_key=@remy:synapse.test id=:60" \
        "expect:rooms1:m.room.power_levels from=@ann:another.test users=[^ ]* id=:60" \
        "expect:rooms1:m.room.power_levels from=@ann:another.test .*@remy:synapse.test:50:60" \
        "expect:rooms1:m.room.member from=@ann:another.test membership=leave state_key=@remy:synapse.test reason=bye remy:60" \
        "expect:rooms1:m.room.member from=@ann:another.test membership=ban state_key=@remy:synapse.test reason=no more:60" \
        "expect:rooms1:m.room.topic from=@ann:another.test topic=Topic three:60" \
        "expect:rooms1:m.room.name from=@ann:another.test name=Rooms Uno:60" \
        "expect:rooms1:m.room.redaction from=@ann:another.test redacts=:60"
    wait
    check "rooms an admin request without the power is refused before Matrix sees it" \
        has "$tmp/annr2" "^iq error forbidden"
    check "rooms the power given to ann on Matrix makes her owner + moderator" \
        has "$tmp/annr2" "from=$R1/ann:another.test affiliation=owner role=moderator codes=110"
    check "rooms affiliation none of a banned user: unban (m.room.member leave by ann)" \
        has "$tmp/r2" "from=@ann:another.test membership=leave state_key=@remy:synapse.test id="
    check "rooms a mediated invite (XEP-0045) is remy's Matrix invite; he joins" has "$tmp/remy2" "^joined "
    check "rooms role participant, then moderator: power levels changes (remy's level out, then 50)" \
        sh -c "grep 'm.room.power_levels from=@ann:another.test' '$tmp/r2' | head -1 | grep -vq '@remy' && grep -q 'm.room.power_levels from=@ann:another.test .*@remy:synapse.test:50' '$tmp/r2'"
    check "rooms role none is a kick with the reason" has "$tmp/r2" "membership=leave state_key=@remy:synapse.test reason=bye remy"
    check "rooms affiliation outcast is a ban with the reason, listed" \
        sh -c "grep -q 'membership=ban state_key=@remy:synapse.test reason=no more' '$tmp/r2' && grep -q '^item $REMY outcast' '$tmp/annr2'"
    check "rooms a subject from XMPP is m.room.topic" has "$tmp/r2" "m.room.topic from=@ann:another.test topic=Topic three"
    check "rooms the configuration form's name is m.room.name" has "$tmp/r2" "m.room.name from=@ann:another.test name=Rooms Uno"
    check "rooms XEP-0425 moderation of rhea's message is an m.room.redaction by ann" \
        has "$tmp/r2" "m.room.redaction from=@ann:another.test redacts=\\\$"

    # ---- redactions from Matrix: rhea's moderation, rhea's own
    bg annr3 xr $ANN "join:$R1/ann:0" "expect:presence from=$R1/ann:another.test .*codes=110:30" "gc:$R1:ann-says" \
        "expect:type=groupchat from=$R1/ann:another.test .* body=ann-says .*occupant-id:30" \
        "expect:type=groupchat from=$R1 .*retract=\\\$[^ ]+ moderated-by=$R1/rhea:synapse.test:60" \
        "expect:type=groupchat from=$R1/rhea:synapse.test .* body=Message retracted .*retract=\\\$:60" sleep:2
    run r3 mr rhea "expect:rooms1:body=ann-says:30" "redact:rooms1:seen" "send:rooms1:rhea-oops" "redact:rooms1:last"
    wait
    check "rooms groupchat messages carry the sender's occupant-id" has "$tmp/annr3" "body=ann-says .*occupant-id"
    check "rooms a moderator's redaction of ann's message is a XEP-0425 retraction from the room" \
        has "$tmp/annr3" "retract=\\\$[^ ]+ moderated-by=$R1/rhea:synapse.test"
    check "rooms rhea's redaction of her own message is her XEP-0424 retraction" \
        has "$tmp/annr3" "from=$R1/rhea:synapse.test .* body=Message retracted .*retract="

    # ---- typing and read receipts in a room
    bg annr4 xr $ANN "join:$R1/ann:0" "expect:presence from=$R1/ann:another.test .*codes=110:30" sleep:3 \
        "gccomposing:$R1" sleep:3 "gcpaused:$R1" \
        "expect:type=groupchat from=$R1/rhea:synapse.test .* body=read-this .*stanza-id=:60" "gcdisplayed:$R1:last-seen" \
        "expect:type=groupchat from=$R1/rhea:synapse.test .*chatstate=composing:60" sleep:2
    run r4 mr rhea "expect:rooms1:membership=join state_key=@ann:another.test:30" \
        "expect:rooms1:typing users=.*@ann:another.test:30" send:rooms1:read-this \
        "expect:rooms1:receipt \\\$[^ ]+ @ann:another.test:60" "typing:rooms1:on"
    wait
    check "rooms ann composing in the room is rhea's m.typing" has "$tmp/r4" "typing users=.*@ann:another.test"
    check "rooms ann's displayed marker (stanza-id) is rhea's m.read receipt" has "$tmp/r4" "^receipt \\\$[^ ]+ @ann:another.test"
    check "rooms rhea typing is ann's composing from her occupant JID" has "$tmp/annr4" "from=$R1/rhea:synapse.test .*chatstate=composing"

    # ---- a room made from XMPP: #annlounge%another.test, its alias, invites
    AR="#annlounge%another.test@$GW"
    bg annr5 xr $ANN "join:$AR/ann:0" "expect:presence from=$AR/ann:another.test affiliation=owner role=moderator codes=110,201:30" \
        "config:$AR:Ann lounge:Made on XMPP" "invite:$AR:$RHEA" \
        "expect:presence from=$AR/rhea:synapse.test affiliation=member role=participant:90" \
        "dinvite:$REMY:$AR" \
        "expect:presence from=$AR/remy:synapse.test affiliation=member role=participant:90" \
        "expect:type=groupchat from=$AR/rhea:synapse.test .* body=hello-lounge:60" "gc:$AR:hello-matrix" sleep:5
    sleep 5
    run r5x mr remy "join:#annlounge:another.test"
    run r5f fed GET '/_matrix/federation/v1/query/directory?room_alias=%23annlounge:another.test'
    bg r5r mr remy waitinvite:90 "join:#annlounge:another.test" "expect:#annlounge:another.test:body=hello-matrix:90"
    run r5 mr rhea accept:60 "state:invited:m.room.canonical_alias" "state:invited:m.room.name" sleep:20 \
        send:invited:hello-lounge "expect:invited:body=hello-matrix:60"
    wait
    check "rooms ann's join of #annlounge%another.test makes the room (110, 201), she its owner" \
        has "$tmp/annr5" "from=$AR/ann:another.test affiliation=owner role=moderator codes=110,201"
    check "rooms its alias is answered by /query/directory" has "$tmp/r5f" '^200 .*"room_id":"![^"]+:another.test"'
    check "rooms uninvited, remy cannot join it by its alias" has "$tmp/r5x" "^join error"
    check "rooms its state has the alias and the form's name" \
        sh -c "grep -q '\"alias\": \"#annlounge:another.test\"' '$tmp/r5' && grep -q '\"name\": \"Ann lounge\"' '$tmp/r5'"
    check "rooms a mediated invite of rhea: she joins over federation" has "$tmp/annr5" "from=$AR/rhea:synapse.test affiliation=member"
    check "rooms a direct invite (XEP-0249) of remy: he joins by the alias #annlounge:another.test" \
        sh -c "grep -q '^joined ' '$tmp/r5r' && grep -q 'from=$AR/remy:synapse.test affiliation=member' '$tmp/annr5'"
    check "rooms messages both ways in the room made on XMPP" \
        sh -c "grep -q 'body=hello-lounge' '$tmp/annr5' && grep -q 'body=hello-matrix' '$tmp/r5' && grep -q 'body=hello-matrix' '$tmp/r5r'"

    # ---- history: 100 of 110 messages, through /backfill pages
    H="#hist6%synapse.test@$GW"
    run r6 mr rex "create:hist6" sendn:hist6:old:110
    run annr6 xr $ANN "join:$H/ann:100" "count:type=groupchat from=$H/rex:synapse.test .* body=old [0-9]+ delay:100:60" sleep:2
    check "rooms <history maxstanzas='100'/>: the last 100 messages, through /backfill pages" has "$tmp/annr6" '^count 100$'
    check "rooms and not the oldest ten" sh -c "! grep -Eq 'body=old ([1-9]|10) delay' '$tmp/annr6'"
fi
