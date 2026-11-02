# esl.tcl -- FreeSWITCH's event socket for the SIP lane (lane.tcl):
# api commands, the channels, their variables, and the bridge leg a
# dialplan names. Sourced after device.tcl; from tackysip's
# tests/freeswitch/esl.tcl.

namespace eval ::esl {
    variable port 8121
}

# One api command over the event socket; its body.
proc ::esl::api {cmd} {
    variable port
    set s [socket 127.0.0.1 $port]
    fconfigure $s -translation binary -blocking 1
    Read $s
    puts -nonewline $s "auth ClueCon\n\n"; flush $s
    Read $s
    puts -nonewline $s "api $cmd\n\n"; flush $s
    set body [Read $s]
    close $s
    return [encoding convertfrom utf-8 $body]
}

proc ::esl::Read {s} {
    set len 0
    while {[gets $s line] >= 0} {
        if {$line eq ""} break
        regexp {^Content-Length: ([0-9]+)} $line -> len
    }
    if {$len > 0} { return [read $s $len] }
    return ""
}

# The UUIDs of the live channels.
proc ::esl::channels {} {
    set out {}
    foreach line [split [api "show channels"] \n] {
        if {[regexp {^([0-9a-f-]{36}),} $line -> uuid]} { lappend out $uuid }
    }
    return $out
}

# Whether the channel is answered (uuid_dump's Answer-State; an outbound
# leg's variables do not carry it).
proc ::esl::answered {uuid} { regexp -line {^Answer-State: answered} [api "uuid_dump $uuid"] }

proc ::esl::var {uuid name} { string trim [api "uuid_getvar $uuid $name"] }

# The UUID of the dialplan's bridge leg to the gateway (its asip_leg,
# set on the caller's side of the loopback, ORIGIN's other leg), "" while
# there is none; an outbound leg is not in `show channels` before it is
# answered.
proc ::esl::bridgeLeg {origin} {
    set b [var $origin other_loopback_leg_uuid]
    if {![regexp {^[0-9a-f-]{36}$} $b]} { return "" }
    set leg [var $b asip_leg]
    if {![regexp {^[0-9a-f-]{36}$} $leg]} { return "" }
    return $leg
}

proc ::esl::uuid {} {
    set h [binary encode hex [::tacky::crypto::random 16]]
    return "[string range $h 0 7]-[string range $h 8 11]-[string range $h 12 15]-[string range $h 16 19]-[string range $h 20 31]"
}

proc ::e2e::waitChannels {n {ms 10000}} {
    wait [list expr "\[llength \[::esl::channels\]\] == $n"] $ms
}

