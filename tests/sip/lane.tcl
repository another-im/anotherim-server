# lane.tcl -- the SIP lane (make test-sip, tests/sip/sip.sh): romeo's two
# devices (and juliet) call phone numbers through mod_asip in the rig's
# ejabberd 26.09 to a real FreeSWITCH registered with it over TLS, and are
# called from it, at the signalling level. Checked on the devices, on
# FreeSWITCH's event socket, and on the wire as both servers logged it
# (SIP_CONF/ejabberd.log: every SIP message mod_asip took and sent, at
# debug; SIP_CONF/freeswitch.log: sofia's sip-trace). Run by libtacky's
# dist/tackyd (tests/servers/in_image.sh). SIP_ONLY: the parts to run, by
# name, separated by commas (all by default).

source [file join [file dirname [info script]] device.tcl]
source [file join [file dirname [info script]] esl.tcl]

namespace eval ::lane {
    variable conf [::e2e::env SIP_CONF ""]
    variable domain [::e2e::env SIP_DOMAIN example.local]
    variable sipPort [::e2e::env XMPP_SIP_PORT 6261]
    # what was seen of sofia and mod_asip on the wire, printed at the end
    variable seen {}
}

proc ::lane::file {name} {
    variable conf
    if {[catch {open [::file join $conf $name] rb} f]} { return "" }
    set d [read $f]
    close $f
    return [encoding convertfrom utf-8 $d]
}

proc ::lane::note {item detail} {
    variable seen
    lappend seen [list $item $detail]
}

# A SIP message's text as a dict {start LINE headers {{name value} ..} head
# TEXT body BYTES}; "" when it is none.
proc ::lane::parse {text} {
    set hend [string first "\r\n\r\n" $text]
    set sep 4
    if {$hend < 0} { set hend [string first "\n\n" $text]; set sep 2 }
    if {$hend <= 0} { return "" }
    set head [string range $text 0 $hend-1]
    set lines [split [string map {\r\n \n} $head] \n]
    set hs {}
    foreach l [lrange $lines 1 end] {
        if {[regexp {^([^:]+):\s*(.*)$} $l -> k v]} { lappend hs [list [string tolower $k] $v] }
    }
    set len 0
    foreach h $hs { if {[lindex $h 0] in {content-length l}} { set len [lindex $h 1] } }
    set body [string range $text [expr {$hend + $sep}] [expr {$hend + $sep + $len - 1}]]
    dict create start [lindex $lines 0] headers $hs head $head body $body len $len
}

# Every SIP message in ejabberd's log (mod_asip's data_in/data_out at
# debug), in order: parse's dict plus {dir in|out peer HOST:PORT}. Each
# entry is what one read brought or one write sent (a TLS record), so the
# entries of a connection and direction are joined into its stream, and the
# stream cut into messages by their Content-Length (CRLF keepalives
# skipped).
proc ::lane::messages {} {
    variable cache
    set log [file ejabberd.log]
    if {[info exists cache] && [lindex $cache 0] == [string length $log]} { return [lindex $cache 1] }
    set out {}
    set starts [lmap p [regexp -all -indices -inline {(?n)^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+} $log] { lindex $p 0 }]
    lappend starts [string length $log]
    set re {^[^\n]*\[debug\][^\n]*?SIP \[:?(?:tls|tcp|udp)/(in|out)\] ([0-9.]+:[0-9]+) -> ([0-9.]+:[0-9]+):\n(.*)$}
    for {set i 0} {$i < [llength $starts] - 1} {incr i} {
        set entry [string range $log [lindex $starts $i] [expr {[lindex $starts $i+1] - 1}]]
        if {![regexp $re $entry -> dir from to rest]} continue
        # (the logger's own line end after the data)
        if {[string index $rest end] eq "\n"} { set rest [string range $rest 0 end-1] }
        set peer [expr {$dir eq "in" ? $from : $to}]
        append buf($dir,$peer) $rest
        while 1 {
            set b [regsub {^(?:\r\n)+} $buf($dir,$peer) ""]
            set buf($dir,$peer) $b
            set hend [string first "\r\n\r\n" $b]
            if {$hend < 0} break
            set len 0
            regexp -nocase -line {^(?:content-length|l):\s*([0-9]+)} [string range $b 0 $hend] -> len
            # (the body's length is in bytes: the log is read as UTF-8, and a
            # description is ASCII)
            if {[string length $b] < $hend + 4 + $len} break
            set m [parse [string range $b 0 [expr {$hend + 3 + $len}]]]
            set buf($dir,$peer) [string range $b [expr {$hend + 4 + $len}] end]
            if {$m eq ""} continue
            dict set m dir $dir
            dict set m peer $peer
            lappend out $m
        }
    }
    set cache [list [string length $log] $out]
    return $out
}

# Every SIP message of FreeSWITCH's sip-trace (in freeswitch.log, its
# lines without their CR): parse's dict plus {dir recv|send peer
# HOST:PORT}, the lines joined with CRLF again and the body taken to its
# Content-Length.
proc ::lane::fsMessages {} {
    set log [file freeswitch.log]
    set out {}
    set re {(?n)^(recv|send) [0-9]+ bytes (?:from|to) [a-z]+/\[([0-9.]+)\]:([0-9]+) at [^\n]*:\n-{20,}\n}
    # (each match comes with its three groups: only the whole ones parse)
    foreach idx [regexp -all -indices -inline $re $log] {
        lassign $idx a b
        set head [string range $log $a $b]
        if {![regexp $re $head -> dir host port]} continue
        set lines [split [string range $log [expr {$b + 1}] [expr {$b + 20000}]] \n]
        set text ""
        set inBody 0
        set want 0
        foreach l $lines {
            if {!$inBody} {
                append text $l\r\n
                if {$l eq ""} { set inBody 1; if {$want == 0} break; continue }
                regexp -nocase {^(?:content-length|l):\s*([0-9]+)} $l -> want
            } else {
                append text $l\r\n
                incr want -[string length $l\r\n]
                if {$want <= 0} break
            }
        }
        set m [parse $text]
        if {$m eq ""} continue
        dict set m dir $dir
        dict set m peer $host:$port
        lappend out $m
    }
    return $out
}

proc ::lane::f {m key} { if {$m eq ""} { return "" }; dict getdef $m $key "" }
proc ::lane::h {m name} {
    if {$m eq ""} { return "" }
    foreach h [dict get $m headers] { if {[lindex $h 0] eq $name} { return [lindex $h 1] } }
    return ""
}
proc ::lane::hs {m name} {
    if {$m eq ""} { return {} }
    lmap h [dict get $m headers] { if {[lindex $h 0] ne $name} continue; lindex $h 1 }
}

# The messages of Call-ID CALLID whose start line matches GLOB, going DIR,
# in ejabberd's log (FreeSWITCH's sip-trace: FS 1). The logs reach their
# files a moment late: waited for, up to 5 s, until there is one.
proc ::lane::of {callid dir glob {fs 0}} {
    set end [expr {[clock milliseconds] + 5000}]
    while 1 {
        set r [lmap m [expr {$fs ? [fsMessages] : [messages]}] {
            if {[h $m call-id] ne $callid || [dict get $m dir] ne $dir || ![string match $glob [dict get $m start]]} continue
            set m
        }]
        if {[llength $r] || [clock milliseconds] > $end} break
        ::e2e::sleep 200
    }
    return $r
}

# The Call-ID of the newest message in ejabberd's log going DIR whose start
# line matches GLOB.
proc ::lane::lastCallId {dir glob} {
    set c ""
    foreach m [messages] {
        if {[dict get $m dir] eq $dir && [string match $glob [dict get $m start]]} { set c [h $m call-id] }
    }
    return $c
}

proc ::lane::settle {} { ::e2e::sleep 1500 }

# An SDP's lines without those mod_asip writes into a device's description
# (the candidates, end-of-candidates, the trickle option it drops, and the
# default destination of c=, m= and a=rtcp).
proc ::lane::sdpCore {sdp} {
    lmap l [::e2e::lines $sdp] {
        if {[string match a=candidate:* $l] || $l in {a=end-of-candidates a=ice-options:trickle}} continue
        regsub {^c=IN IP4 .*$} $l {c=IN IP4 *} l
        regsub {^m=audio [0-9]+ } $l {m=audio * } l
        regsub {^a=rtcp:[0-9]+ IN IP4 .*$} $l {a=rtcp:* IN IP4 *} l
        set l
    }
}

# --- the parts -----------------------------------------------------------------------

namespace eval ::e2e {}

proc ::e2e::registration {} {
    set d $::lane::domain
    set gs [::esl::api "sofia status gateway ejabberd"]
    check "reg: FreeSWITCH's gateway is REGED with mod_asip's registrar (pbx@$d over TLS, ejabberd's certificate checked)" {
        [regexp -line {^State\s+REGED} $gs]} $gs
    set log [::lane::file ejabberd.log]
    check "reg: ejabberd's log has the registration (mod_asip: pbx@$d register from 127.0.0.1)" {
        [string match "*mod_asip: pbx@$d register from 127.0.0.1*" $log]} [regexp -all -inline {[^\n]*mod_asip: pbx[^\n]*} $log]
    set regs [lmap m [::lane::messages] { if {[dict get $m dir] ne "in" || ![string match "REGISTER *" [dict get $m start]]} continue; set m }]
    set ok [lmap m [::lane::messages] { if {[dict get $m dir] ne "out" || ![string match "SIP/2.0 200*" [dict get $m start]] || ![string match "*REGISTER" [::lane::h $m cseq]]} continue; set m }]
    set c401 [lmap m [::lane::messages] { if {[dict get $m dir] ne "out" || ![string match "SIP/2.0 401*" [dict get $m start]]} continue; set m }]
    check "  the REGISTER over TLS, challenged 401 (realm $d), the digest answered, 200" {[llength $regs] >= 2
        && [llength $c401] >= 1 && [string match "*realm=\"$d\"*" [::lane::h [lindex $c401 0] www-authenticate]]
        && [llength $ok] >= 1} [list [llength $regs] [llength $c401] [llength $ok]]
    set ::lane::regPeer [::lane::f [lindex $regs end] peer]
    ::lane::note "registration" "REGISTER $::lane::regPeer -> 127.0.0.1:$::lane::sipPort, Contact [::lane::h [lindex $regs end] contact], expires [::lane::h [lindex $ok end] contact]"
    set ms [::lane::file mod_sip.txt]
    check "reg: the release's mod_sip is not loaded (restart_module refuses it); no mod_sip line in the log" {
        ![string match "*restarted*" $ms] && ![regexp {\mmod_sip\M[^_]} [regsub -all {mod_sip is loaded} $log ""]]} $ms
    check "  and mod_asip complained of nothing at start (no mod_sip, a SIP listener)" {
        ![string match "*mod_asip at $d: *" $log]} [regexp -all -inline {[^\n]*mod_asip at[^\n]*} $log]
}

proc ::e2e::basics {} {
    variable gw
    set num 3724444000@$gw
    set r [iq get $gw [j query -ns $::e2e::NS_DISCO]]
    check "disco#info of the service: identity gateway/sip, jabber:iq:gateway" {
        [xsearch $r query identity @category gateway -get @type] eq "sip"
        && "jabber:iq:gateway" in [xsearch $r query feature -gather @var]} $r
    set r [iq get $gw [j query -ns jabber:iq:gateway]]
    check "jabber:iq:gateway: the prompt" {[xsearch $r query prompt -get body] eq "Phone number"} $r
    set r [iq set $gw [j query -ns jabber:iq:gateway { j prompt -body "+372 444 4000" }]]
    check "jabber:iq:gateway: a typed number is its JID" {[xsearch $r query jid -get body] eq "+3724444000@$gw"} $r
    set r [iq get $num [j query -ns $::e2e::NS_DISCO]]
    set features [xsearch $r query feature -gather @var]
    check "disco#info of a number: client/phone with JMI and Jingle audio over ICE-UDP and DTLS" {
        [xsearch $r query identity -get {@category @type}] eq {client phone}
        && "urn:xmpp:jingle-message:0" in $features && "urn:xmpp:jingle:1" in $features
        && "urn:xmpp:jingle:apps:rtp:audio" in $features && "urn:xmpp:jingle:transports:ice-udp:1" in $features
        && "urn:xmpp:jingle:apps:dtls:0" in $features} $r
    set ver [capsVer [xsearch $r query -get node]]
    send [j presence -type subscribe -to $num]
    set p1 [take [list n "expr {\[dict get \$n tag\] eq {presence} && \[::e2e::attr \$n type\] eq {subscribed} && \[::e2e::attr \$n from\] eq {$num}}"]]
    set p2 [take [list n "expr {\[dict get \$n tag\] eq {presence} && \[::e2e::attr \$n type\] eq {subscribe} && \[::e2e::attr \$n from\] eq {$num}}"]]
    set p3 [take [list n "expr {\[dict get \$n tag\] eq {presence} && \[::e2e::attr \$n type\] eq {} && \[::e2e::attr \$n from\] eq {$num/sip}}"]]
    set c [xsearch $p3 c -ns $::e2e::NS_CAPS -get node]
    check "presence: subscribe to a number is subscribed, subscribe back, available from /sip" {$p1 ne "" && $p2 ne "" && $p3 ne ""} [list $p1 $p2 $p3]
    check "  with caps whose ver hashes its disco#info" {$c ne "" && [attr $c ver] eq $ver} "$p3 vs $ver"
    send [j message -type chat -to $num -id m1 { j body -body "hello?" }]
    set e [take {n { expr {[dict get $n tag] eq "message" && [::e2e::attr $n type] eq "error" && [::e2e::attr $n id] eq "m1"} }}]
    check "a plain message to a number bounces: feature-not-implemented" {[xsearch $e error feature-not-implemented -get tag] ne ""} $e
    set r [jingleSet inbox $num/sip [j jingle -ns $::e2e::NS_JINGLE -action session-terminate -sid nosuch { j reason { j success } }]]
    check "a session-terminate of no call: item-not-found, unknown-session" {[attr $r type] eq "error"
        && [xsearch $r error unknown-session -get tag] ne ""} $r
    clear
}

proc ::e2e::outAnswered {} {
    variable gw
    set d $::lane::domain
    set num 3724444000
    set full $num@$gw/sip
    set r [dialOut inbox $num ro1 50000]
    check "out: propose is answered proceed, the session-initiate taken" {[attr $r type] eq "result"} $r
    set acc [takeJingle inbox session-accept ro1 15000]
    set tr [xsearch $acc jingle content transport -ns $::e2e::NS_ICE -get node]
    check "out: FreeSWITCH's 200 is session-accept from $full with its fingerprint, no candidates" {$acc ne ""
        && [attr $acc from] eq $full && [xsearch $tr fingerprint -ns $::e2e::NS_DTLS -get @hash] eq "sha-256"
        && [attr $tr ufrag] ne "" && [llength [xsearch $tr candidate -gather node]] == 0} $acc
    set tis [takeAllJingle inbox transport-info ro1]
    set cands [concat {*}[lmap t $tis { xsearch $t jingle content transport candidate -gather node }]]
    set trs [lmap t $tis { xsearch $t jingle content transport -get node }]
    check "  then its candidates as transport-info, with its ufrag and pwd" {[llength $cands] >= 1
        && [lsort -unique [lmap t $trs { attr $t ufrag }]] eq [list [attr $tr ufrag]]
        && [lsort -unique [lmap t $trs { attr $t pwd }]] eq [list [attr $tr pwd]]} [list $tis $acc]
    check "out: FreeSWITCH has one channel up" {[waitChannels 1]}
    set uuid [lindex [::esl::channels] 0]
    set v [lmap n {destination_number sip_h_X-XMPP-From sip_from_user sip_from_host sip_via_protocol} { ::esl::var $uuid $n }]
    check "  its dialplan saw the number as destination_number, X-XMPP-From romeo@$d, From romeo@$d, over TLS" {
        $v eq [list $num romeo@$d romeo $d tls]} $v
    set callid [::esl::var $uuid sip_call_id]
    ::lane::settle
    set inv [lindex [::lane::of $callid out "INVITE *"] 0]
    set fsSdp [::lane::f [lindex [::lane::of $callid recv "INVITE *" 1] 0] body]
    check "  the INVITE: Request-URI sip:$num@$d, From romeo@$d, To the number, X-XMPP-From" {
        [::lane::f $inv start] eq "INVITE sip:$num@$d SIP/2.0" && [string match "*<sip:romeo@$d>*" [::lane::h $inv from]]
        && [string match "*sip:$num@$d*" [::lane::h $inv to]] && [::lane::h $inv x-xmpp-from] eq "romeo@$d"} [::lane::f $inv head]
    check "  down the registered connection ($::lane::regPeer)" {[::lane::f $inv peer] eq $::lane::regPeer} [::lane::f $inv peer]
    set body [::lane::f $inv body]
    check "  its SDP: the device's candidate written in, end-of-candidates, no trickle, c= and m= at it" {
        [llength [grepl $body "a=candidate:* 192.0.2.10 50000 typ host*"]] == 1
        && [llength [grepl $body a=end-of-candidates]] == 1 && [llength [grepl $body a=ice-options:trickle]] == 0
        && [llength [grepl $body "c=IN IP4 192.0.2.10"]] >= 1 && [llength [grepl $body "m=audio 50000 *"]] == 1} $body
    check "  FreeSWITCH read that SDP byte for byte ([string length $body] bytes; its sip-trace)" {$body ne ""
        && $fsSdp eq $body} "\n$fsSdp\n---\n$body"
    set sent [::jinglesdp::to_sdp [jingleOf session-initiate ro1 initiator $::e2e::jid(inbox) [fixture chrome-offer.sdp] 1]]
    check "  and it is the device's own description (libtacky's jinglesdp of its session-initiate) but for what mod_asip writes in" {
        [::lane::sdpCore $body] eq [::lane::sdpCore $sent]} "\n[join [::lane::sdpCore $body] \n]\n---\n[join [::lane::sdpCore $sent] \n]"
    set ok200 [lindex [::lane::of $callid in "SIP/2.0 200*"] 0]
    set fsUfrag [lindex [grepl [::lane::f $ok200 body] a=ice-ufrag:*] 0]
    check "  the session-accept's ufrag is FreeSWITCH's 200's ($fsUfrag)" {"a=ice-ufrag:[attr $tr ufrag]" eq $fsUfrag} $fsUfrag
    set ack [lindex [::lane::of $callid out "ACK *"] 0]
    check "  our ACK of the 200 went" {$ack ne ""}
    check "  our Contact and Via: the contact option (the domain, the listener's port, maddr), not the socket's address" {
        [::lane::h $inv contact] eq "<sip:romeo@$d:$::lane::sipPort;transport=tls;maddr=127.0.0.1>"
        && [string match "SIP/2.0/TLS $d:$::lane::sipPort;*" [::lane::h $inv via]]} [list [::lane::h $inv contact] [::lane::h $inv via]]
    ::lane::note "our Contact on the INVITE" [::lane::h $inv contact]
    ::lane::note "our Via on the INVITE" [::lane::h $inv via]
    ::lane::note "FreeSWITCH's Contact on its 200" [::lane::h $ok200 contact]

    # busy both ways while it runs
    jmiSend inbox2 3724444002@$gw propose ro1b audio
    set rj [takeJmi inbox2 reject ro1b 3724444002@$gw/sip]
    check "busy: romeo's second call while one runs is rejected busy" {[xsearch $rj reject reason busy -get tag] eq "busy"} $rj
    set res [::esl::api "originate {origination_caller_id_number=3725550009,sip_cid_type=pid,media_webrtc=true,absolute_codec_string='OPUS,PCMU,PCMA'}sofia/gateway/ejabberd/romeo &park"]
    check "busy: FreeSWITCH's call to romeo while he is on one: 486 (USER_BUSY), no device rings" {
        [string match "*USER_BUSY*" $res]
        && [nothing inbox2 {n { expr {[xsearch $n propose -ns $::e2e::NS_JMI -get node] ne ""} }} 1000]} $res

    # a stranger's session-terminate of romeo's call
    set r [jingleSet inbox3 $full [j jingle -ns $::e2e::NS_JINGLE -action session-terminate -sid ro1 { j reason { j success } }]]
    check "a stranger's (juliet's) session-terminate of romeo's call: unknown-session, the call goes on" {[attr $r type] eq "error"
        && [xsearch $r error unknown-session -get tag] ne "" && [llength [::esl::channels]] == 1} $r
    set r [jingleSet inbox2 $full [j jingle -ns $::e2e::NS_JINGLE -action session-terminate -sid ro1 { j reason { j success } }]]
    check "  romeo's other device's: unknown-session too (the call is bound to the device that placed it)" {[attr $r type] eq "error"
        && [llength [::esl::channels]] == 1} $r

    terminate inbox $full ro1
    check "out: the device's hangup ends FreeSWITCH's channel" {[waitChannels 0]}
    set f [takeJmi inbox finish ro1 - 2000]
    ::lane::settle
    set bye [lindex [::lane::of $callid out "BYE *"] 0]
    set bye200 [lindex [::lane::of $callid in "SIP/2.0 200*"] end]
    check "  our BYE to FreeSWITCH's Contact, down the registered connection, 200" {$bye ne ""
        && [::lane::f $bye peer] eq $::lane::regPeer && [string match "*BYE" [::lane::h $bye200 cseq]]} [::lane::f $bye head]
    clear
}

proc ::e2e::outPbxHangup {} {
    variable gw
    set num 3724444000
    set full $num@$gw/sip
    dialOut inbox $num ro2 50002
    set acc [takeJingle inbox session-accept ro2 15000]
    waitChannels 1
    set uuid [lindex [::esl::channels] 0]
    set callid [::esl::var $uuid sip_call_id]
    sleep 500
    ::esl::api "uuid_kill $uuid"
    set t [takeJingle inbox session-terminate ro2 15000]
    set f [takeJmi inbox finish ro2 $full 5000]
    check "out: FreeSWITCH's hangup (uuid_kill) is session-terminate success and <finish/>" {$acc ne ""
        && [xsearch $t jingle reason success -get tag] eq "success" && $f ne ""} [list $t $f]
    ::lane::settle
    set bye [lindex [::lane::of $callid in "BYE *"] 0]
    set ok [lindex [::lane::of $callid out "SIP/2.0 200*"] 0]
    check "  FreeSWITCH's BYE reached mod_asip and was answered 200" {$bye ne "" && $ok ne ""} [list [::lane::f $bye head] [::lane::f $ok start]]
    check "  sofia sent it to our Contact down the registered connection (no new one)" {
        [string match "BYE sip:romeo@$::lane::domain:$::lane::sipPort;transport=tls;maddr=127.0.0.1 *" [::lane::f $bye start]]
        && [::lane::f $bye peer] eq $::lane::regPeer} [list [::lane::f $bye start] [::lane::f $bye peer] $::lane::regPeer]
    ::lane::note "FreeSWITCH's BYE (in-dialog, of our call)" "Request-URI [::lane::f $bye start], from [::lane::f $bye peer] (the registration's: $::lane::regPeer), Route [::lane::hs $bye route]"
    clear
}

proc ::e2e::outFailures {} {
    variable gw
    foreach {number sid cond what} {3724444002 ro3 busy "486 is busy" *21# ro4 decline "*21# is 603 decline"} {
        dialOut inbox $number ro_$sid 50006
        set t [takeJingle inbox session-terminate ro_$sid 15000]
        set f [takeJmi inbox finish ro_$sid - 3000]
        check "out: $what (session-terminate $cond, <finish/>)" {[xsearch $t jingle reason $cond -get tag] eq $cond && $f ne ""} $t
        clear
    }
    ::lane::settle
    set cid [::lane::lastCallId out "INVITE sip:\\*21%23@*"]
    set inv [lindex [::lane::of $cid out "INVITE *"] 0]
    check "  the feature code's # escaped on the wire (INVITE sip:*21%23@$::lane::domain)" {
        [::lane::f $inv start] eq "INVITE sip:*21%23@$::lane::domain SIP/2.0"} [::lane::f $inv start]
    check "  and reached the dialplan as *21# (FreeSWITCH's log)" {[string match {*asip call from romeo@example.local to \[\*21#\]*} [::lane::file freeswitch.log]]}
}

proc ::e2e::outCancel {} {
    variable gw
    set full 3724444003@$gw/sip
    dialOut inbox 3724444003 ro5 50010
    set ring [takeJingle inbox session-info ro5 15000]
    check "out: FreeSWITCH's 180 is session-info <ringing/>" {[xsearch $ring jingle ringing -ns $::e2e::NS_INFO -get tag] eq "ringing"} $ring
    set r [jingleSet inbox $full [j jingle -ns $::e2e::NS_JINGLE -action session-terminate -sid ro5 { j reason { j success } }]]
    check "out: the device's hangup while it rings is answered" {[attr $r type] eq "result"} $r
    check "  and ends FreeSWITCH's channel (CANCEL)" {[waitChannels 0]}
    ::lane::settle
    set cid [::lane::lastCallId out "CANCEL *"]
    set c487 [::lane::of $cid in "SIP/2.0 487*"]
    check "  CANCEL on the wire, FreeSWITCH's 487 back, ACKed" {$cid ne "" && [llength $c487] >= 1} $cid
    check "  the device is told nothing more (it ended the call)" {[nothing inbox {n { expr {[::e2e::isJingle $n session-terminate ro5]} }} 1000]}
    clear
}

# FreeSWITCH calls romeo: a bgapi originate (through the dialplan's public
# context or straight at the gateway), the propose of each device.
proc ::e2e::ring {caller {via loopback}} {
    set uuid [::esl::uuid]
    set vars "origination_uuid=$uuid,origination_caller_id_number=$caller,origination_caller_id_name=PBX"
    if {$via eq "loopback"} {
        ::esl::api "bgapi originate {$vars}loopback/3725551234/public &park"
    } else {
        ::esl::api "bgapi originate {$vars,sip_cid_type=pid,media_webrtc=true,absolute_codec_string='OPUS,PCMU,PCMA'}sofia/gateway/ejabberd/romeo &park"
    }
    return $uuid
}
proc ::e2e::isPropose {n} { expr {[dict get $n tag] eq "message" && [xsearch $n propose -ns $::e2e::NS_JMI -get node] ne ""} }

proc ::e2e::inAnswered {} {
    variable gw
    set d $::lane::domain
    set origin [ring 3725550000]
    set p1 [take {n { ::e2e::isPropose $n }} 15000]
    set p2 [take {n { ::e2e::isPropose $n }} 5000 inbox2]
    set sid [xsearch $p1 propose -get @id]
    set from 3725550000@$gw/sip
    check "in: FreeSWITCH's call rings both devices: propose from $from (P-Asserted-Identity), audio" {$p1 ne "" && $p2 ne ""
        && [attr $p1 from] eq $from && [attr $p2 from] eq $from && [xsearch $p2 propose -get @id] eq $sid
        && [xsearch $p1 propose description -get @media] eq "audio"} [list $p1 $p2]
    set uuid [::esl::bridgeLeg $origin]
    set incid [::esl::var $uuid sip_call_id]
    ::lane::settle
    set inv [lindex [::lane::of $incid in "INVITE *"] end]
    check "  its INVITE: From pbx@$d, Request-URI romeo@$d, P-Asserted-Identity 3725550000, on the registered connection" {
        [string match "*<sip:pbx@$d>*" [::lane::h $inv from]] && [string match "INVITE sip:romeo@$d*" [::lane::f $inv start]]
        && [string match "*3725550000@*" [::lane::h $inv p-asserted-identity]] && [::lane::f $inv peer] eq $::lane::regPeer} [::lane::f $inv head]
    set r180 [lindex [::lane::of $incid out "SIP/2.0 180*"] 0]
    check "  answered 180 at once" {$r180 ne ""}
    jmiSend inbox2 $from proceed $sid
    set init [takeJingle inbox2 session-initiate $sid]
    set mid [xsearch $init jingle content -get @name]
    set itr [xsearch $init jingle content transport -ns $::e2e::NS_ICE -get node]
    check "in: the first device's proceed brings session-initiate with FreeSWITCH's offer (actpass, no candidates)" {$init ne ""
        && [xsearch $itr fingerprint -ns $::e2e::NS_DTLS -get @setup] eq "actpass"
        && [llength [xsearch $itr candidate -gather node]] == 0 && [attr $init from] eq $from} $init
    set tis [takeAllJingle inbox2 transport-info $sid]
    check "  then FreeSWITCH's candidates as transport-info" {[llength $tis] >= 1
        && [xsearch [lindex $tis 0] jingle content transport candidate -get @ip] ne ""} $tis
    jmiSend inbox $from proceed $sid
    set rt [takeJmi inbox retract $sid $from 5000]
    check "in: the other device, proceeding later, is sent <retract/>" {$rt ne ""} $rt
    jingleSet inbox2 $from [jingleOf session-accept $sid responder $::e2e::jid(inbox2) [browserAnswer $mid] 0]
    jingleSet inbox2 $from [candInfo $sid responder $::e2e::jid(inbox2) $mid Cm7q 192.0.2.10 50004 host]
    check "in: session-accept and a candidate: FreeSWITCH's channel is answered" {[wait {::esl::answered $uuid} 10000]}
    ::lane::settle
    set ok [lindex [::lane::of $incid out "SIP/2.0 200*"] 0]
    set fsSdp [::lane::f [lindex [::lane::of $incid recv "SIP/2.0 200*" 1] 0] body]
    set body [::lane::f $ok body]
    check "  our 200 carries the device's candidate, FreeSWITCH read it byte for byte, it ACKed" {
        [llength [grepl $body "a=candidate:* 192.0.2.10 50004 typ host*"]] == 1
        && $fsSdp eq $body && [llength [::lane::of $incid in "ACK *"]] >= 1} "\n$fsSdp\n---\n$body"
    set sent [::jinglesdp::to_sdp [jingleOf session-accept $sid responder $::e2e::jid(inbox2) [browserAnswer $mid] 0]]
    check "  and it is the device's own answer but for what mod_asip writes in" {
        [::lane::sdpCore $body] eq [::lane::sdpCore $sent]} "\n[join [::lane::sdpCore $body] \n]\n---\n[join [::lane::sdpCore $sent] \n]"
    ::lane::note "our Contact on the 200 (in)" [::lane::h $ok contact]
    ::esl::api "uuid_kill $uuid"
    set t [takeJingle inbox2 session-terminate $sid 10000]
    set f [takeJmi inbox2 finish $sid $from 5000]
    check "in: FreeSWITCH's hangup (its BYE) is session-terminate and <finish/>" {$t ne "" && $f ne ""} [list $t $f]
    waitChannels 0
    ::lane::settle
    set bye [lindex [::lane::of $incid in "BYE *"] 0]
    check "  its BYE came down the registered connection" {[::lane::f $bye peer] eq $::lane::regPeer} [::lane::f $bye peer]
    ::lane::note "FreeSWITCH's BYE (in-dialog, of its call)" "Request-URI [::lane::f $bye start], from [::lane::f $bye peer] (the registration's: $::lane::regPeer)"
    clear
}

proc ::e2e::inDeviceHangup {} {
    variable gw
    set uuid [ring 3725550001 gateway]
    set p1 [take {n { ::e2e::isPropose $n }} 15000]
    set sid [xsearch $p1 propose -get @id]
    set from 3725550001@$gw/sip
    jmiSend inbox $from proceed $sid
    set init [takeJingle inbox session-initiate $sid]
    set mid [xsearch $init jingle content -get @name]
    jingleSet inbox $from [jingleOf session-accept $sid responder $::e2e::jid(inbox) [browserAnswer $mid] 0]
    jingleSet inbox $from [candInfo $sid responder $::e2e::jid(inbox) $mid Cm7q 192.0.2.10 50012 host]
    wait {::esl::answered $uuid} 10000
    set incid [::esl::var $uuid sip_call_id]
    sleep 500
    terminate inbox $from $sid
    check "in: the device's hangup ends FreeSWITCH's channel (our BYE)" {[waitChannels 0]}
    ::lane::settle
    set bye [lindex [::lane::of $incid out "BYE *"] 0]
    check "  our BYE down the registered connection, FreeSWITCH's 200" {[::lane::f $bye peer] eq $::lane::regPeer
        && [string match "*BYE" [::lane::h [lindex [::lane::of $incid in "SIP/2.0 200*"] end] cseq]]} [::lane::f $bye head]
    clear
}

proc ::e2e::inReject {} {
    variable gw
    foreach {how cause status} {busy USER_BUSY 486 decline CALL_REJECTED 603} {
        set uuid [ring 3725550002 gateway]
        set p1 [take {n { ::e2e::isPropose $n }} 15000]
        set sid [xsearch $p1 propose -get @id]
        jmiSend inbox 3725550002@$gw/sip reject $sid $how
        check "in: <reject/> ($how) ends FreeSWITCH's leg" {[waitChannels 0]}
        ::lane::settle
        set cid [::lane::lastCallId out "SIP/2.0 $status*"]
        check "  with $status" {$cid ne ""}
        clear
    }
}

proc ::e2e::inTimeout {} {
    variable gw
    set uuid [ring 3725550003 gateway]
    set p1 [take {n { ::e2e::isPropose $n }} 15000]
    set p2 [take {n { ::e2e::isPropose $n }} 5000 inbox2]
    set sid [xsearch $p1 propose -get @id]
    set incid [::esl::var $uuid sip_call_id]
    set r1 [takeJmi inbox retract $sid - 15000]
    set r2 [takeJmi inbox2 retract $sid - 3000]
    check "in: nobody answers in ring_timeout (8 s): both devices get <retract/> (timeout)" {$r1 ne "" && $r2 ne ""
        && [xsearch $r1 retract reason timeout -get tag] eq "timeout"} [list $r1 $r2]
    check "  and FreeSWITCH's leg ends with 480" {[waitChannels 0]
        && [llength [::lane::of $incid out "SIP/2.0 480*"]] == 1} $incid
    clear
}

proc ::e2e::inCancel {} {
    variable gw
    set uuid [ring 3725550004 gateway]
    set p1 [take {n { ::e2e::isPropose $n }} 15000]
    set sid [xsearch $p1 propose -get @id]
    set incid [::esl::var $uuid sip_call_id]
    sleep 500
    ::esl::api "uuid_kill $uuid"
    set r1 [takeJmi inbox retract $sid - 10000]
    set r2 [takeJmi inbox2 retract $sid - 3000]
    check "in: FreeSWITCH's CANCEL while it rings: both devices get <retract/>" {$r1 ne "" && $r2 ne ""} [list $r1 $r2]
    check "  CANCEL in, 487 out" {[llength [::lane::of $incid in "CANCEL *"]] == 1
        && [llength [::lane::of $incid out "SIP/2.0 487*"]] == 1} $incid
    clear
}

proc ::e2e::inNobody {} {
    set res [::esl::api "originate {media_webrtc=true,absolute_codec_string='OPUS,PCMU,PCMA'}sofia/gateway/ejabberd/nobody &park"]
    check "in: a call to no account of the host is 404 (UNALLOCATED_NUMBER)" {[string match "*UNALLOCATED_NUMBER*" $res]} $res
}

proc ::e2e::run {} {
    connect inbox romeo romeopass lane1
    connect inbox2 romeo romeopass lane2
    connect inbox3 juliet julietpass lane3
    if {![wait {expr {$::e2e::ready(inbox) && $::e2e::ready(inbox2) && $::e2e::ready(inbox3)}} 20000]} {
        puts "FAIL the devices never ready"; exit 1
    }
    foreach b {inbox inbox2 inbox3} { sendOn $b [j presence] }
    sleep 500
    clear
    set all registration,basics,outAnswered,outPbxHangup,outFailures,outCancel,inAnswered,inDeviceHangup,inReject,inTimeout,inCancel,inNobody
    foreach part [split [env SIP_ONLY $all] ,] {
        if {$part ni [split $all ,]} { puts "FAIL no part $part"; incr ::e2e::failures; continue }
        if {$part ne "registration" && ![info exists ::lane::regPeer]} {
            set ::lane::regPeer [::lane::f [lindex [lmap m [::lane::messages] { if {[dict get $m dir] ne "in" || ![string match "REGISTER *" [dict get $m start]]} continue; set m }] end] peer]
        }
        # a part that stops is a failure; the next ones still run
        if {[catch $part err]} {
            puts "FAIL $part stopped: $err"
            incr ::e2e::failures
            clear
        }
    }
    variable failures
    variable passes
    puts "\n>>> seen on the wire:"
    foreach n $::lane::seen { puts "  [lindex $n 0]: [lindex $n 1]" }
    puts "\nsip lane: $passes passed, $failures failed"
    exit [expr {$failures ? 1 : 0}]
}

after 0 {
    if {[catch ::e2e::run err]} {
        puts "FAIL the run stopped: $err"
        puts $::errorInfo
        exit 1
    }
}
vwait forever
