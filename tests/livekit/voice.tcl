# Two of libtacky's real devices in one voice channel of MUX's, and a third that tries to join, each with a tone and a drawn
# camera (tests/livekit.sh, with TACKY_SRC a built libtacky): a room and a voice channel are
# made, both join, and what each gets of the other is counted. One process, a line a result.
#
#   tclsh9.0 voice.tcl DOMAIN SECONDS     how long to stay in the call after the count
#
# /src is libtacky, /ca.crt the CA of the server and of sfu.<domain>. Results: `sfu URL` twice, `media ACC
# packets=N pictures=N level=X`, `third WHAT`, what the third one is told, then `in` each second it stays, and `out REASON` for who is out before the end.
lassign $argv domain stay
set src /src
lappend auto_path $src/tacky $src/tests/client $src/tests/driver {*}[glob -type d $src/_build/ext/*]
package require tacky::driver
file mkdir /tmp/d
tacky_init -transient 0 -config-dir /tmp/d -data-dir /tmp/d/data -cache-dir /tmp/d/cache -tls-ca /ca.crt -connect-host $domain \
    -media-backend webrtc -webrtc-lib $src/dist/libtackymedia_webrtc.so -device-name rig -client-name rig
foreach {k v} {tls_ca_file /ca.crt matrix_rtc_private_focus 1 messages_from_strangers 1} { tacky setting set -key $k -value $v }
proc say {line} { puts $line; flush stdout }
proc until {s script} {
    set end [expr {[clock milliseconds] + int($s * 1000)}]
    while 1 {
        if {![catch {uplevel #0 [list expr $script]} v] && $v} { return 1 }
        if {[clock milliseconds] >= $end} { return 0 }
        after 100 [list set ::tick 1]; vwait ::tick
    }
}
proc call {args} {
    set ::ans ""
    tacky {*}$args -command {apply {{r} { set ::ans [list ok $r] }}} -onerror {apply {{e} { set ::ans [list error $e] }}}
    until 40 {$::ans ne ""}
    if {[lindex $::ans 0] ne "ok"} { say "failed: [lrange $args 0 1]: $::ans"; exit 1 }
    return [lindex $::ans 1]
}
proc event {acc ev d} {
    switch -- $ev {
        <Joined> { set ::joined($acc) 1; if {$acc eq $::C} { say "third joined"; return }; say "sfu [dict getdef [dict getdef $d -focus {}] url ?]" }
        default { if {$acc eq $::C} { say "third [dict getdef $d -reason ?]"; return }; if {![info exists ::bye]} { say "out [dict getdef $d -reason ?]" } }
    }
}
set A ann@$domain
set B bob@$domain
set C cleo@$domain
foreach acc [list $A $B $C] {
    set up($acc) 0
    tacky listen conn <State> -acc $acc [list apply {{acc d} { set ::up($acc) [expr {[dict get $d -state] eq "connected"}] }} $acc]
    foreach ev {<Joined> <Left> <StartFailed>} { tacky listen groupcall $ev -acc $acc [list event $acc $ev] }
    set who [lindex [split $acc @] 0]
    tacky account add -acc $acc -password secret-$who -username $who -domain $domain
    tacky account enable -acc $acc
}
if {![until 60 {$::up($::A) && $::up($::B) && $::up($::C)}]} { say "failed: no connection"; exit 1 }
set svc conference.$domain
set room v[clock seconds]@$svc
call mux create -acc $A -service $svc -slug [lindex [split $room @] 0] -name Voice -public 1 -join_model open
set vc [dict get [lindex [dict get [call mux create_channel -acc $A -room $room -slug talk -name Talk -kind voice] channels] 0] jid]
call mux join -acc $B -room $room
call mux join -acc $C -room $room
foreach acc [list $A $B] {
    if {[catch {tacky groupcall join -acc $acc -jid $vc -video 1} e]} { say "failed: join: $e"; exit 1 }
}
if {![until 40 {[info exists ::joined($::A)] && [info exists ::joined($::B)]}]} { say "failed: not in the call"; exit 1 }
proc got {acc} {        ;# packets, pictures decoded, loudness of what comes in
    set sub [[tacky client $acc] muxvoice Pc $::vc sub]
    set st [::tacky::media::rtc::stats $::tacky::media::native::B $sub]
    list [dict getdef $st rtpPacketsReceived 0] [dict getdef [::tacky::media::native::TestStreams $sub] incoming 0] [dict getdef $st audioLevelReceived 0]
}
until 30 {[lindex [got $::A] 1] > 40 && [lindex [got $::B] 1] > 40 && [lindex [got $::A] 2] > 0.005 && [lindex [got $::B] 2] > 0.005}
foreach acc [list $A $B] {
    lassign [got $acc] p f l
    say "media [lindex [split $acc @] 0] packets=$p pictures=$f level=[format %.3f $l]"
}
if {[catch {tacky groupcall join -acc $C -jid $vc -video 0} e]} { say "third $e" }
set end [expr {[clock seconds] + $stay}]
while {[clock seconds] < $end} { say in; until 1 0 }
set bye 1
foreach acc [list $A $B] { catch {tacky groupcall leave -acc $acc -jid $vc} }
until 2 0
say done
exit 0
