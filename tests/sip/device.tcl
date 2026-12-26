# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# device.tcl -- a person's device in the telephone's rig (tests/sip.sh): libtacky's
# own client with its real media (libwebrtc), its microphone a 440 Hz tone.
#
#   tclsh9.0 device.tcl serve NAME ADDRESS PASSWORD     in the background: signed in, /tmp/NAME.port
#   tclsh9.0 device.tcl NAME VERB ARG...                one line back, the exit status its verdict
#
#   up                    connected, now (after a break the client waits longer and longer before it tries again)
#   contact JID           asks for its presence;  callable JID SECONDS: it takes calls
#   asked SECONDS         who asked to be a contact;  approve JID: accepted, and asked back
#   call JID              prints the session's id
#   wait EVENT SECONDS    the next calls event of that name since the last wait: its fields
#   gone SECONDS          the last call is over: how
#   accept | reject | hangup | mute 0|1 | hold 0|1      the last call
#   hear SECONDS          what comes in over that time: PACKETS LEVEL (0 to 1, the loudest)
#   said REGEX SECONDS    a message that matches
#   forget                the events seen so far
#
# Environment: SERVER (its host name), PORT (5222), CA (its certificate), TACKY_SRC (/src).
fconfigure stdout -encoding utf-8 -buffering line
set src [expr {[info exists env(TACKY_SRC)] ? $env(TACKY_SRC) : "/src"}]

if {[lindex $argv 0] ne "serve"} {
    set f [open /tmp/[lindex $argv 0].port]; set port [gets $f]; close $f
    set ch [socket 127.0.0.1 $port]
    fconfigure $ch -encoding utf-8 -buffering line
    puts $ch [lrange $argv 1 end]
    gets $ch line
    puts [string range $line 2 end]
    exit [string index $line 0]
}
lassign $argv - Name Acc Password

set env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) 440
set env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
lappend auto_path [file join $src tacky] {*}[lsort [glob -nocomplain -type d [file join $src _build ext *]]] \
    [file join $src tests client] [file join $src tests driver]
package require tacky::driver
file mkdir /tmp/$Name
tacky_init -transient 1 -config-dir /tmp/$Name -data-dir /tmp/$Name/data -tls-ca $env(CA) -connect-host $env(SERVER) -connect-port [expr {[info exists env(PORT)] ? $env(PORT) : 5222}] \
    -media-backend webrtc -webrtc-lib [file join $src dist libtackymedia_webrtc.so]
catch {jlog set_file -path /tmp/$Name/tacky.log}

set Events {}; set Said {}; set Sid ""; set tick 0
proc event {name ev} {
    lappend ::Events [list $name [dict remove $ev -acc]]
    if {[dict exists $ev -sid] && $name in {<Incoming> <Outgoing>}} { set ::Sid [dict get $ev -sid] }
}
foreach e {<Incoming> <Outgoing> <Ringing> <Active> <Ended> <Failed> <Missed> <Warning>} { tacky listen -tag d calls $e [list event $e] }
set Asks {}
tacky listen -tag d roster <Subscribe> {apply {{ev} { if {[dict getdef $ev -type ""] eq "subscribe"} { lappend ::Asks [dict get $ev -jid] } }}}
tacky listen -tag d message <New> {apply {{ev} { lappend ::Said [string map [list \n " "] $ev] }}}

proc until {seconds script} {
    set end [expr {[clock milliseconds] + int($seconds * 1000)}]
    while {![uplevel 1 $script]} {
        if {[clock milliseconds] > $end} { return 0 }
        after 50 {incr ::tick}
        vwait ::tick
    }
    return 1
}
set Connected 0
tacky listen -tag d conn <State> {apply {{ev} { set ::Connected [expr {[dict get $ev -state] eq "connected"}] }}}
proc stat {} {
    if {[catch {tacky calls stats -acc $::Acc -sid $::Sid} st]} { return {-1 -1} }
    list [dict getdef $st packets_received 0] [dict getdef $st audio_level_received 0]
}

proc verb {line} {
    lassign $line what a b
    set acc $::Acc
    switch -- $what {
        up { list [until 90 {set ::Connected}] signed-in }
        contact { tacky roster subscribe -acc $acc -jid $a; list 1 asked }
        asked { list [until $a {expr {$::Asks ne {}}}] $::Asks }
        approve { tacky roster approve -acc $acc -jid $a; list 1 approved }
        callable { list [until $b {[tacky client $acc] caps callable $a}] callable }
        call { set ::Sid [tacky calls start -acc $acc -to $a]; list 1 $::Sid }
        wait {
            set found ""
            until $b {
                for {set i 0} {$i < [llength $::Events]} {incr i} {
                    if {[lindex $::Events $i 0] eq "<$a>"} {
                        set found [lindex $::Events $i 1]
                        set ::Events [lreplace $::Events $i $i]
                        break
                    }
                }
                expr {$found ne ""}
            }
            if {$found ne ""} { list 1 $found } else { list 0 "no $a; seen: $::Events" }
        }
        gone {
            set found ""
            until $a { foreach e $::Events { if {[lindex $e 0] in {<Ended> <Failed>} && [dict getdef [lindex $e 1] -sid ""] eq $::Sid} { set found $e } }; expr {$found ne ""} }
            list [expr {$found ne ""}] [expr {$found ne "" ? $found : "still there; seen: $::Events"}]
        }
        accept - hangup - reject { tacky calls $what -acc $acc -sid $::Sid; list 1 $what }
        mute - hold { tacky calls set_$what -acc $acc -sid $::Sid -on $a; list 1 "$what $a" }
        hear {
            lassign [stat] p0
            set level 0
            until $a { set level [expr {max($level, [lindex [stat] 1])}]; expr 0 }
            list 1 "[expr {[lindex [stat] 0] - $p0}] $level"
        }
        said { list [until $b {expr {[lsearch -regexp $::Said $a] >= 0}}] [lindex $::Said end] }
        forget { set ::Events {}; set ::Said {}; list 1 forgotten }
        default { list 0 "no such verb: $what" }
    }
}
proc serve {ch args} {
    fconfigure $ch -encoding utf-8 -buffering line
    gets $ch line
    if {[catch {verb $line} r]} { set r [list 0 "error: $r"] }
    catch { puts $ch "[expr {[lindex $r 0] ? 0 : 1}] [string map [list \n " "] [lindex $r 1]]"; close $ch }
}
tacky account add -acc $Acc -password $Password -domain [lindex [split $Acc @] 1] -username [lindex [split $Acc @] 0]
tacky account enable -acc $Acc
set s [socket -server serve -myaddr 127.0.0.1 0]
set f [open /tmp/$Name.port.new w]; puts $f [lindex [fconfigure $s -sockname] 2]; close $f
file rename -force /tmp/$Name.port.new /tmp/$Name.port
vwait forever
