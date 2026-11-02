# device.tcl -- romeo's two scripted XMPP devices for the SIP lane
# (lane.tcl), and juliet: libtacky's session (tacky::xmpp::session) with
# stanzas collected in inboxes, XEP-0353 and Jingle spoken by hand in the
# shape libtacky's calls module speaks them, the descriptions made by
# libtacky's own jinglesdp from a browser's SDP. Taken from tackysip's
# tests/e2e (e2e.tcl and calls.tcl), which played the same devices against
# tackysip; the checks are lane.tcl's. Run by libtacky's dist/tackyd.

package require tacky::xmpp
package require tacky::xmpp::session
package require sha1
package require md5
fconfigure stdout -encoding utf-8

namespace eval ::e2e {
    variable root [file normalize [file join [file dirname [info script]] .. ..]]
    variable server example.local
    variable gw sip.example.local
    # box -> session, ready, jid
    variable S
    array set S {}
    variable ready
    array set ready {}
    variable jid
    array set jid {}
    variable inbox {}
    variable inbox2 {}
    variable inbox3 {}
    variable tick 0
    variable failures 0
    variable passes 0
    variable seq 0
    variable NS_JMI urn:xmpp:jingle-message:0
    variable NS_JINGLE urn:xmpp:jingle:1
    variable NS_RTP urn:xmpp:jingle:apps:rtp:1
    variable NS_ICE urn:xmpp:jingle:transports:ice-udp:1
    variable NS_DTLS urn:xmpp:jingle:apps:dtls:0
    variable NS_INFO urn:xmpp:jingle:apps:rtp:info:1
    variable NS_DISCO http://jabber.org/protocol/disco#info
    variable NS_CAPS http://jabber.org/protocol/caps
}

# A check reads stanzas that may not have come: xsearch over nothing is
# nothing here, not an error that stops the run.
rename xsearch ::e2e::xsearch0
proc xsearch {node args} {
    if {$node eq ""} { return "" }
    tailcall ::e2e::xsearch0 $node {*}$args
}

# libtacky's Jingle <-> SDP conversion, from the tree this runs on.
apply {{} {
    package require tacky::xmpp::component
    set script [package ifneeded tacky::xmpp::component [package present tacky::xmpp::component]]
    uplevel #0 [list source [file join [file dirname [file dirname [lindex $script end]]] modules jinglesdp.tcl]]
}}

proc ::e2e::env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

proc ::e2e::attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}

# mod_asip's own SDP fixtures (Chrome's offer, FreeSWITCH's).
proc ::e2e::fixture {name} {
    variable root
    set f [open [file join $root ejabberd modules mod_asip test fixtures $name] rb]
    set d [read $f]
    close $f
    return $d
}

# --- the devices -------------------------------------------------------------------

proc ::e2e::onSession {box h ev} {
    switch -- [dict get $ev type] {
        ready {
            set ::e2e::ready($box) 1
            set ::e2e::jid($box) [dict get $ev jid]
        }
        stanza {
            tacky::xmpp::session::handled $h [dict get $ev h]
            lappend ::e2e::$box [dict get $ev node]
        }
        conn_error - auth_error - disconnected {
            puts stderr "client $box: [dict get $ev type] [dict get $ev reason]"
        }
    }
    incr ::e2e::tick
}

proc ::e2e::connect {box user password resource} {
    set ca ""
    if {[env SPOOF_SSL_CERT ""] ne ""} {
        set f [open $::env(SPOOF_SSL_CERT)]; set ca [read $f]; close $f
    }
    set ::e2e::ready($box) 0
    set s [tacky::xmpp::session::open -command [list ::e2e::onSession $box]]
    tacky::xmpp::session::configure $s -domain $::e2e::server -host [env XMPP_CONNECT_HOST 127.0.0.1] \
        -port [env XMPP_PORT 5222] -username $user -password $password -resource $resource -tls-ca-pem $ca
    tacky::xmpp::session::connect $s
    set ::e2e::S($box) $s
    return $s
}

proc ::e2e::wait {script {timeout 10000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 $script]} {
        if {[clock milliseconds] > $end} { return 0 }
        set id [after 50 [list incr ::e2e::tick]]
        vwait ::e2e::tick
        after cancel $id
    }
    return 1
}

proc ::e2e::sleep {ms} { wait {expr 0} $ms }

proc ::e2e::sendOn {box node} { tacky::xmpp::session::send $::e2e::S($box) $node }
proc ::e2e::send {node} { sendOn inbox $node }
proc ::e2e::clear {} { set ::e2e::inbox {}; set ::e2e::inbox2 {}; set ::e2e::inbox3 {} }

# The first stanza matching PRED (a lambda over the node), removed from BOX.
proc ::e2e::take {pred {timeout 10000} {box inbox}} {
    set found ""
    wait {
        set i 0
        foreach n [set ::e2e::$box] {
            if {[apply $pred $n]} {
                set found $n
                set ::e2e::$box [lreplace [set ::e2e::$box] $i $i]
                break
            }
            incr i
        }
        expr {$found ne ""}
    } $timeout
    return $found
}

proc ::e2e::iqOn {box type to payload {timeout 10000}} {
    variable seq
    set id e2e[incr seq]
    sendOn $box [j iq -type $type -to $to -id $id { j #as-is $payload }]
    take [list n "expr {\[dict get \$n tag\] eq {iq} && \[::e2e::attr \$n id\] eq {$id}}"] $timeout $box
}
proc ::e2e::iq {type to payload {timeout 10000}} { iqOn inbox $type $to $payload $timeout }

proc ::e2e::check {name cond {detail ""}} {
    variable failures
    variable passes
    if {[uplevel 1 [list expr $cond]]} {
        incr passes
        puts "ok   $name"
    } else {
        incr failures
        puts "FAIL $name [string range $detail 0 3000]"
    }
}

proc ::e2e::nothing {box pred ms} { expr {[take $pred $ms $box] eq ""} }

# --- XEP-0353 and Jingle by hand (tackysip's tests/e2e/calls.tcl) -------------------

proc ::e2e::isJmi {n action sid from} {
    expr {[dict get $n tag] eq "message"
        && [xsearch $n $action -ns $::e2e::NS_JMI -get @id] eq $sid
        && ($from eq "-" || [::e2e::attr $n from] eq $from)}
}
proc ::e2e::takeJmi {box action sid {from -} {timeout 10000}} {
    take [list n "::e2e::isJmi \$n $action [list $sid] $from"] $timeout $box
}
proc ::e2e::isJingle {n action sid} {
    expr {[dict get $n tag] eq "iq" && [::e2e::attr $n type] eq "set"
        && [xsearch $n jingle -ns $::e2e::NS_JINGLE -get @action] eq $action
        && [xsearch $n jingle -get @sid] eq $sid}
}
# A Jingle request to the device, answered with a result.
proc ::e2e::takeJingle {box action sid {timeout 10000}} {
    set n [take [list n "::e2e::isJingle \$n $action [list $sid]"] $timeout $box]
    if {$n ne ""} { sendOn $box [j iq -type result -to [attr $n from] -id [attr $n id]] }
    return $n
}
# Every Jingle request of ACTION for SID already in BOX, answered.
proc ::e2e::takeAllJingle {box action sid {timeout 2000}} {
    set out {}
    while {[set n [takeJingle $box $action $sid $timeout]] ne ""} { lappend out $n; set timeout 500 }
    return $out
}
proc ::e2e::jingleSet {box to jingle} {
    variable seq
    set id c[incr seq]
    sendOn $box [j iq -type set -to $to -id $id { j #as-is $jingle }]
    take [list n "expr {\[dict get \$n tag\] eq {iq} && \[::e2e::attr \$n id\] eq {$id}}"] 10000 $box
}
proc ::e2e::jmiSend {box to action sid args} {
    sendOn $box [j message -type chat -to $to {
        j $action -ns $::e2e::NS_JMI -id $sid {
            foreach media $args {
                if {$media in {busy decline}} {
                    j reason -ns $::e2e::NS_JINGLE { j $media }
                } else {
                    j description -ns $::e2e::NS_RTP -media $media
                }
            }
        }
    }]
}
proc ::e2e::jingleOf {action sid role me sdp author} {
    set jingle [::jinglesdp::from_sdp $sdp -creator initiator -initiator $author]
    dict set jingle attrs action $action
    dict set jingle attrs sid $sid
    dict set jingle attrs $role $me
    return $jingle
}
# A browser's answer to the PBX's offer, its m-section named MID.
proc ::e2e::browserAnswer {mid} {
    string map [list a=setup:actpass a=setup:active a=mid:0 a=mid:$mid "a=group:BUNDLE 0" "a=group:BUNDLE $mid"] \
        [fixture chrome-offer.sdp]
}
proc ::e2e::candInfo {sid role me name ufrag args} {
    j jingle -ns $::e2e::NS_JINGLE -action transport-info -sid $sid -$role $me {
        j content -creator initiator -name $name {
            j transport -ns $::e2e::NS_ICE -ufrag $ufrag -pwd 2Ub0nbRX4NnHKzLHvpHuVvWH {
                foreach {ip port type} $args {
                    j candidate -foundation [string map {. ""} $ip] -component 1 -protocol udp -priority 1677729535 \
                        -ip $ip -port $port -type $type -generation 0 -network 1 -id c$port
                }
            }
        }
    }
}
proc ::e2e::terminate {box to sid {cond success}} {
    jingleSet $box $to [j jingle -ns $::e2e::NS_JINGLE -action session-terminate -sid $sid {
        j reason { j $cond }
    }]
}
proc ::e2e::lines {sdp} { split [string trimright [string map [list \r\n \n] $sdp] \n] \n }
proc ::e2e::grepl {sdp pattern} { lsearch -all -inline -glob [lines $sdp] $pattern }

# XEP-0115 5.1 over a disco#info <query/>.
proc ::e2e::capsVer {query} {
    set ids [lmap i [xsearch $query identity -gather node] {
        list [attr $i category] [attr $i type] [attr $i xml:lang] [attr $i name]
    }]
    set s ""
    foreach id [lsort $ids] { append s [join $id /]< }
    foreach f [lsort [xsearch $query feature -gather @var]] { append s $f< }
    binary encode base64 [sha1::sha1 -bin [encoding convertto utf-8 $s]]
}

# The device of BOX calls NUMBER: propose, the gateway's proceed, the
# session-initiate (Chrome's offer through jinglesdp), one host candidate
# at PORT. Returns the session-initiate's iq result ("" when none).
proc ::e2e::dialOut {box number sid port} {
    variable gw
    set full $number@$gw/sip
    jmiSend $box $number@$gw propose $sid audio
    set p [takeJmi $box proceed $sid $full]
    if {$p eq ""} { return "" }
    set r [jingleSet $box $full [jingleOf session-initiate $sid initiator $::e2e::jid($box) [fixture chrome-offer.sdp] 1]]
    jingleSet $box $full [candInfo $sid initiator $::e2e::jid($box) 0 Cm7q 192.0.2.10 $port host]
    return $r
}
