# The libtacky device of tests/megolm.sh's rig (tests/megolm/channels.sh): a
# person's real device -- libtacky's backend in-process (tacky::driver over
# the checkout mounted at /src, the libtacky-build image) with the
# Olm/Megolm of its Matrix module and a store on disk -- signed in to
# another.test over the rig's network.
#
#   tclsh9.0 device.tcl PROFILE STEP...
#
# PROFILE is a device: its letters are the account's local part on
# another.test (dora1 and dora2 are dora's two devices), its password
# `secret-<local>`; its store, its port and its log are under
# $DEVICE_SCRATCH/PROFILE (/scratch, the device container's volume), so a
# device keeps its Olm account, its sessions and its rows across steps and
# across a stop and a start, as an installation does.
#
# The first step `up` starts the device as a daemon of its own (the same
# script with --serve) unless it runs already; every step after, in this
# run or a later one, is sent to the daemon over a loopback socket, and the
# daemon prints one line per result. Each STEP is `:`-separated (the last
# field may hold colons); a CHAT is a bare JID or `room`, the last Megolm
# channel (C?join, the channel's own chat); MROOM is a MUX room's bare JID
# or `mux`, the last one made or joined.
#
#   up[:SECONDS]          start (or find) the daemon, signed in and caught
#                         up; then wait until the device has its megolm/0 id
#                         and keys (published in the account's PEP): prints
#                         `up device=ID mxid=MXID xsigned=0|1`
#   down                  sign out politely (the stream closed, the OMEMO
#                         device kept) and stop the daemon
#   link:PROFILE          a device link (XEP-0484 token, OMEMO link) for
#                         PROFILE's first `up`, which then signs in from it
#   keys                  `own device=ID mxid=MXID ed25519=K master=K xsigned=0|1`
#   send:CHAT:BODY        a message (`message send`): `sent ts=TS`
#   expect:CHAT:REGEX:SECONDS   wait until a row of CHAT, rendered as one line
#                         (below), matches REGEX and was not matched before in
#                         that form; prints the line or `timeout REGEX`
#   request_keys:CHAT     m.room_key_request again for the chat's pending sessions
#   online:SECONDS        wait until the stream is up (again, after a server
#                         restart): `online`
#   sleep:SECONDS
#   caps                  `caps megolm=0|1` (our caps name megolm/0)
#   muxcreate:SERVICE:NAME   a MUX room: `muxroom ROOM`
#   muxinvite[:MROOM]     an invite token: `muxinvite token=T`
#   muxjoin:MROOM[:TOKEN] join the room (a member's native join; with an
#                         invite's token, or none for the room's owner): `muxjoined ROOM`
#   muxleave[:MROOM]      leave it: `muxleft ROOM`
#   megchan:SLUG[:KIND]   a Megolm channel (create_channel -requires
#                         https://ns.another.im/megolm/0, KIND text, the
#                         default, or voice: a voice channel's chat, mux-voice-0
#                         §12) in the last MUX room, then as megwait
#   megwait:SLUG:SECONDS[:MROOM]  wait until the room (MROOM, else the last) lists
#                         the channel SLUG as requiring megolm/0 and this
#                         device has joined its chat (a bookmark with
#                         autojoin, as the app keeps one): `channel JID
#                         kind=K megolm=1 requires=R,..` and `megjoined C`
#                         (`timeout ...` with what it saw); `room` is then C
#   outsessions:CHAT      `outsession SESSION_ID` per Megolm event this
#                         device wrote to CHAT, oldest first (its stream's
#                         console)
#   claims                `claim to=JID device=ID` and its answer, per one-time
#                         key this device asked for: `-> key ID`, `-> missing`
#                         or `-> CONDITION` (the refusal), from its console
#   otk                   `otk published=N notices=N`: the keys this device put
#                         into its account's pool node (megolm/0#otk), and the
#                         messages it was sent about that node
#
# A row is rendered `row ts=TS dir=in|out from=JID body=BODY enc=E
# unread=U retracted=0|1 origin=ID status=S fp=K` (fields with nothing in
# them left out, the body's newlines as \n).

set here [file dirname [file normalize [info script]]]
set src [expr {[info exists env(TACKY_SRC)] ? $env(TACKY_SRC) : "/src"}]
set scratch [expr {[info exists env(DEVICE_SCRATCH)] ? $env(DEVICE_SCRATCH) : "/scratch"}]
set domain [expr {[info exists env(XMPP_DOMAIN)] ? $env(XMPP_DOMAIN) : "another.test"}]
set ca [expr {[info exists env(DEVICE_CA)] ? $env(DEVICE_CA) : "/ca.crt"}]

proc usage {} {
    puts stderr "usage: device.tcl PROFILE STEP..."
    exit 2
}

proc profileDir {profile} { file join $::scratch $profile }

# ---------------------------------------------------------------- the client

# Send STEPS to PROFILE's daemon and copy its lines out; the exit status is
# the daemon's verdict (0: every step held).
proc remote {profile steps} {
    set pf [file join [profileDir $profile] port]
    if {![file exists $pf] || [catch {
        set f [open $pf]; set port [string trim [read $f]]; close $f
        set ch [socket 127.0.0.1 $port]
    }]} {
        puts "down $profile"
        return 1
    }
    fconfigure $ch -translation lf -encoding utf-8 -buffering line
    puts $ch [list {*}$steps]
    set rc 1
    while {[gets $ch line] >= 0} {
        if {[string match "\x04 *" $line]} { set rc [string range $line 2 end]; break }
        puts $line
        flush stdout
    }
    catch {close $ch}
    return $rc
}

# Whether PROFILE's daemon answers.
proc alive {profile} {
    set pf [file join [profileDir $profile] port]
    if {![file exists $pf]} { return 0 }
    if {[catch {
        set f [open $pf]; set port [string trim [read $f]]; close $f
        set ch [socket 127.0.0.1 $port]
        close $ch
    }]} { return 0 }
    return 1
}

proc client {profile steps} {
    fconfigure stdout -encoding utf-8
    set rc 0
    if {[lindex $steps 0] eq "up" || [string match up:* [lindex $steps 0]]} {
        set dir [profileDir $profile]
        file mkdir $dir
        if {![alive $profile]} {
            file delete -force [file join $dir port]
            exec setsid [info nameofexecutable] [info script] --serve $profile \
                >>& [file join $dir device.log] < /dev/null &
            set deadline [expr {[clock milliseconds] + 60000}]
            while {![alive $profile]} {
                if {[clock milliseconds] > $deadline} {
                    puts "up error: the daemon never listened (see [file join $dir device.log])"
                    exit 1
                }
                after 200
            }
        }
    }
    set rc [remote $profile $steps]
    # a stop asked: the daemon gone before the next `up` looks for it
    if {[lsearch -regexp $steps {^(down|crash)$}] >= 0} {
        set deadline [expr {[clock milliseconds] + 15000}]
        while {[alive $profile] && [clock milliseconds] < $deadline} { after 200 }
    }
    exit $rc
}

# ---------------------------------------------------------------- the daemon

proc out {line} {
    regsub -all {\n} $line {\\n} line
    if {$::Out ne ""} { catch {puts $::Out $line} }
    puts stderr "[clock format [clock seconds] -format %H:%M:%S] $::Profile: $line"
}

# Spin the event loop for MS.
proc pause {ms} {
    set v ::pause[incr ::PauseN]
    after $ms [list set $v 1]
    vwait $v
    unset $v
}

# Evaluate SCRIPT every 100 ms until it is true or SECONDS have passed; its
# last value.
proc until {seconds script} {
    set deadline [expr {[clock milliseconds] + int($seconds * 1000)}]
    while 1 {
        if {[catch {uplevel 1 [list expr $script]} v]} { set v 0 }
        if {$v} { return 1 }
        if {[clock milliseconds] >= $deadline} { return 0 }
        pause 100
    }
}

proc C {} { tacky client $::Acc }

# The Megolm session ids of the events the stream's console shows going to
# the chat TO, oldest first.
proc outSessions {to} {
    set sids {}
    foreach f [[C] conn console 1] {
        if {![string match out* [dict get $f dir]]} continue
        set x [dict get $f xml]
        if {![string match "*<event*$::NS_MG*" $x] || ![string match "*to='$to*" $x] && ![string match "*to=\"$to*" $x]} continue
        if {[regexp {session_id(?:"|&quot;):(?:"|&quot;)([^"&]+)} $x -> sid]} { lappend sids $sid }
    }
    return $sids
}

# The claims the stream's console shows this device asking, with the answer.
proc claims {} {
    set asked [dict create]
    foreach f [[C] conn console 1] {
        set x [dict get $f xml]
        if {![regexp {^\s*<iq\y[^>]*} $x head] || ![regexp {\yid=["']([^"']+)} $head -> id]} continue
        if {[string match out* [dict get $f dir]]} {
            if {![regexp {<claim\y} $x] || ![regexp {\ytype=["']get} $head]} continue
            regexp {\yto=["']([^"']+)} $head -> to
            regexp {<key\y[^>]*\ydevice=["']([^"']+)} $x -> dev
            dict set asked $id "claim to=$to device=$dev"
        } elseif {[dict exists $asked $id]} {
            if {[regexp {<claim\y.*} $x x2] && [regexp {<key\y[^>]*\yid=["']([^"']+)} $x2 -> key]} {
                set how "key $key"
            } elseif {[regexp {<missing\y} $x]} {
                set how missing
            } elseif {![regexp {<((?!text)[a-z-]+)[^>]*urn:ietf:params:xml:ns:xmpp-stanzas} $x -> how]} {
                set how unreadable
            }
            out "[dict get $asked $id] -> $how"
            dict unset asked $id
        }
    }
    dict for {id line} $asked { out "$line -> no answer yet" }
}

# megolm/0's namespace and the steps' state: the last MUX room, the last
# Megolm channel.
set ::NS_MG https://ns.another.im/megolm/0
set ::MuxRoom ""
set ::Chan ""
# A request method's answer: `tacky MODULE METHOD ARGS -command -onerror`,
# waited for up to SECS; its reply, or an error with the refusal.
proc call {secs args} {
    set v ::call[incr ::CallN]
    set $v ""
    tacky {*}$args -command [list apply {{v r} { set $v [list ok $r] }} $v] \
        -onerror [list apply {{v e} { set $v [list error $e] }} $v]
    until $secs {[set $v] ne ""}
    set ans [set $v]
    unset $v
    if {$ans eq ""} { error "no answer in $secs s" }
    lassign $ans verdict r
    if {$verdict ne "ok"} { error $r }
    return $r
}
set ::CallN 0
proc muxRoomOf {ref} { expr {$ref eq "" || $ref eq "mux" ? $::MuxRoom : $ref} }
proc isMegolm {c} { expr {$::NS_MG in [dict getdef $c requires {}]} }
proc chanLine {c} {
    format "channel %s kind=%s megolm=%s requires=%s" [dict get $c jid] \
        [dict getdef $c kind ""] [isMegolm $c] [join [dict getdef $c requires {}] ,]
}
# Wait until the last MUX room lists SLUG as a channel requiring megolm/0,
# and this device has joined its chat (a bookmark with autojoin, as the
# app keeps one; a MUC join of its own after 20 s).
proc megWait {slug secs} {
    set deadline [expr {[clock milliseconds] + int($secs * 1000)}]
    set seen {}
    while 1 {
        if {![catch {call 30 mux channels -acc $::Acc -room $::MuxRoom} chs]} {
            set seen $chs
            foreach c $chs {
                set m [dict get $c jid]
                if {![string match "$slug@*" $m] && ![string match "*.$slug@*" $m]} continue
                if {![isMegolm $c]} continue
                if {![info exists ::Marked($m)]} {
                    catch {tacky bookmarks item -acc $::Acc -jid $m -autojoin 1}
                    set ::Marked($m) [clock milliseconds]
                } elseif {[clock milliseconds] - $::Marked($m) > 20000 && ![info exists ::Asked($m)]} {
                    set ::Asked($m) 1
                    catch {tacky muc join -acc $::Acc -jid $m -nick $::Profile}
                }
                if {[catch {tacky muc is_joined -acc $::Acc -jid $m} j] || $j ne "1"} continue
                set ::Chan $m
                set ::Room $m?join
                out [chanLine $c]
                out "megjoined $m"
                return 1
            }
        }
        if {[clock milliseconds] >= $deadline} break
        pause 500
    }
    out "timeout megolm channel $slug"
    foreach c $seen { out "  seen: [chanLine $c]" }
    return 0
}

proc chatOf {ref} {
    if {$ref eq "room"} { return $::Room }
    return $ref
}

proc rowsOf {chat} {
    set out {}
    foreach r [[C] message messagestore rows $chat] {
        if {[dict get $r kind] ne "message"} continue
        if {[dict getdef $r notice ""] ne ""} continue
        lappend out $r
    }
    # A room's rows may be kept under room?join too.
    if {![llength $out] && ![string match {*\?join} $chat]} {
        foreach r [[C] message messagestore rows $chat?join] {
            if {[dict get $r kind] ne "message" || [dict getdef $r notice ""] ne ""} continue
            lappend out $r
        }
    }
    return $out
}

proc render {r} {
    set parts [list row ts=[dict get $r timestamp] \
        dir=[expr {[dict get $r own_id] ne "" ? "out" : "in"}]]
    set from [dict get $r from_jid]
    if {[dict get $r from_resource] ne ""} { append from /[dict get $r from_resource] }
    lappend parts from=$from body=[dict get $r body]
    foreach {k col} {enc encryption unread unreadable status server_status origin origin_id} {
        set v [dict getdef $r $col ""]
        if {$v ne ""} { lappend parts $k=$v }
    }
    lappend parts retracted=[dict get $r retracted]
    set fp [dict getdef $r sender_fp ""]
    if {$fp ne ""} { lappend parts fp=$fp }
    join $parts " "
}

# The rows of CHAT matching RE in a form not matched before, at most N.
proc matching {chat re n} {
    set found {}
    foreach r [rowsOf $chat] {
        set line [render $r]
        set key [list $chat [dict get $r timestamp] $line]
        if {[dict exists $::Matched $key]} continue
        if {[regexp -- $re $line]} {
            lappend found $r $line
            if {[llength $found] >= 2 * $n} break
        }
    }
    return $found
}

proc take {chat found} {
    foreach {r line} $found {
        dict set ::Matched [list $chat [dict get $r timestamp] $line] 1
    }
}

proc ownKeys {} {
    if {[catch {[C] matrix own_keys} k]} { return {} }
    return $k
}

proc onReady {args} { set ::Connected 1 }
proc onState {args} {
    set d [lindex $args 0]
    if {[dict get $d -state] eq "connected"} { set ::Connected 1 } else { set ::Connected 0 }
}

proc start {} {
    global src profile Acc Profile domain ca dir
    lappend ::auto_path [file join $src tacky] {*}[lsort [glob -nocomplain -type d [file join $src _build ext *]]] \
        [file join $src tests client] [file join $src tests driver]
    package require tacky::driver
    set dir [profileDir $Profile]
    package require tacky::mockmedia
    tacky_init -transient 0 -config-dir $dir -data-dir [file join $dir data] \
        -cache-dir [file join $dir cache] -tls-ca $ca -connect-host $domain \
        -media-backend remote -device-name "rig $Profile" -client-name "Megolm rig ($Profile)"
    tacky setting set -key messages_from_strangers -value 1
    # Megolm on: off by default since libtacky 1.2.0
    catch {tacky setting set -key matrix_e2e_enabled -value 1}
    # the library's own log in the profile's tacky.log (what the device
    # shared, claimed, dropped); DEVICE_LOG_LEVEL (info by default) e.g. debug
    catch {jlog set_level -level [expr {[info exists ::env(DEVICE_LOG_LEVEL)] ? $::env(DEVICE_LOG_LEVEL) : "info"}]}
    catch {jlog set_file -path [file join $dir tacky.log]}
    mockmedia::reset
    ::tacky::media open mock
    tacky listen conn <State> -acc $Acc onState
    if {![tacky account exists -acc $Acc]} {
        set lf [file join $dir link-uri]
        if {[file exists $lf]} {
            set f [open $lf]; set uri [string trim [read $f]]; close $f
            set j [tacky account add_from_uri -uri $uri]
            out "linked $j"
        } else {
            tacky account add -acc $Acc -password secret-[lindex [split $Acc @] 0] \
                -username [lindex [split $Acc @] 0] -domain $domain
        }
    }
    tacky account enable -acc $Acc
}

# up[:SECONDS]: connected, then the device's keys there (megolm/0 §2).
proc stepUp {seconds} {
    if {$seconds eq ""} { set seconds 60 }
    if {![until 60 {$::Connected}]} {
        out "up error: not connected"
        return 0
    }
    set c [C]
    # the stream's console kept (outsessions reads the events it wrote)
    catch {$c conn console_backlog 2000}
    until $seconds {[dict getdef [ownKeys] device_id ""] ne ""}
    # The cross-signing: a moment for the bootstrap or the sealed seeds.
    until 60 {[dict getdef [ownKeys] cross_signing_ready 0]}
    set k [ownKeys]
    out [format "up device=%s mxid=%s xsigned=%s" [dict getdef $k device_id ""] \
        [dict getdef $k mxid ""] [dict getdef $k cross_signing_ready 0]]
    return [expr {[dict getdef $k device_id ""] ne ""}]
}

proc runStep {step} {
    set cmd [lindex [split $step :] 0]
    set rest [string range $step [string length $cmd]+1 end]
    set c [C]
    switch -- $cmd {
        up { return [stepUp $rest] }
        down {
            catch {tacky account disable -acc $::Acc}
            set h ""
            catch {set h [[C] conn Handle]}
            pause 1500
            out "down"
            after 200 { catch {tacky destroy}; exit 0 }
            return 1
        }
        link {
            set ::LinkDone ""
            tacky account link_device -acc $::Acc -device-name "rig $rest" \
                -command {apply {{r} { set ::LinkDone [list ok $r] }}} \
                -onerror {apply {{e} { set ::LinkDone [list error $e] }}}
            until 40 {$::LinkDone ne ""}
            lassign $::LinkDone verdict r
            if {$verdict ne "ok"} { out "link error $r"; return 0 }
            set d [profileDir $rest]
            file mkdir $d
            set f [open [file join $d link-uri] w]; puts $f [dict get $r uri]; close $f
            out "link omemo=[dict getdef $r omemo_device ""]"
            return 1
        }
        keys {
            set k [ownKeys]
            out [format "own device=%s mxid=%s ed25519=%s master=%s xsigned=%s" [dict getdef $k device_id ""] \
                [dict getdef $k mxid ""] [dict getdef $k ed25519 ""] [dict getdef $k master_key ""] \
                [dict getdef $k cross_signing_ready 0]]
            return 1
        }
        send {
            set chat [chatOf [lindex [split $rest :] 0]]
            set body [string range $rest [string length [lindex [split $rest :] 0]]+1 end]
            out "sent ts=[tacky message send -acc $::Acc -chat $chat -body $body]"
            return 1
        }
        expect {
            set chat [chatOf [lindex [split $rest :] 0]]
            set tail [string range $rest [string length [lindex [split $rest :] 0]]+1 end]
            set secs [lindex [split $tail :] end]
            set re [string range $tail 0 end-[expr {[string length $secs] + 1}]]
            set deadline [expr {[clock milliseconds] + int($secs * 1000)}]
            while 1 {
                set found [matching $chat $re 1]
                if {[llength $found] || [clock milliseconds] >= $deadline} break
                pause 200
            }
            take $chat $found
            if {[llength $found]} { out [lindex $found 1]; return 1 }
            out "timeout $re"
            foreach r [lrange [rowsOf $chat] end-4 end] { out "  seen: [render $r]" }
            return 0
        }
        request_keys {
            tacky matrix request_keys -acc $::Acc -jid [chatOf $rest]
            out "requested"
            return 1
        }
        muxcreate {
            lassign [split $rest :] service name
            if {[catch {call 60 mux create -acc $::Acc -service $service -name $name} r]} { out "muxcreate error $r"; return 0 }
            set ::MuxRoom [dict get $r room]
            out "muxroom $::MuxRoom"
            return 1
        }
        muxinvite {
            if {[catch {call 60 mux invite -acc $::Acc -room [muxRoomOf $rest]} r]} { out "muxinvite error $r"; return 0 }
            out "muxinvite token=[dict get $r token]"
            return 1
        }
        muxjoin {
            set parts [split $rest :]
            set room [muxRoomOf [lindex $parts 0]]
            set token [join [lrange $parts 1 end] :]
            if {[catch {call 60 mux join -acc $::Acc -room $room {*}[expr {$token eq "" ? {} : [list -token $token]}]} r]} { out "muxjoin error $r"; return 0 }
            set ::MuxRoom $room
            out "muxjoined $room"
            return 1
        }
        muxleave {
            set room [muxRoomOf $rest]
            if {[catch {call 60 mux leave -acc $::Acc -room $room} r]} { out "muxleave error $r"; return 0 }
            out "muxleft $room"
            return 1
        }
        megchan {
            lassign [split $rest :] slug kind
            if {$kind eq ""} { set kind text }
            if {[catch {call 90 mux create_channel -acc $::Acc -room $::MuxRoom -slug $slug -name $slug \
                    -kind $kind -requires [list $::NS_MG]} r]} { out "megchan error $r"; return 0 }
            out "megchan asked $slug kind=$kind"
            return [megWait $slug 90]
        }
        outsessions {
            # a first message waits for the members' keys and the claims
            # before its event goes: up to 30 s for one in the console
            set to [regsub {\?join$} [chatOf $rest] {}]
            until 30 {[llength [outSessions $to]] > 0}
            set sids [outSessions $to]
            foreach sid $sids { out "outsession $sid" }
            return [expr {[llength $sids] > 0}]
        }
        claims {
            claims
            return 1
        }
        otk {
            set n 0; set m 0
            foreach f [[C] conn console 1] {
                set x [dict get $f xml]
                if {![string match "*$::NS_MG#otk*" $x]} continue
                if {[string match out* [dict get $f dir]]} {
                    incr n [regexp -all {<publish\s} $x]
                } else {
                    incr m [regexp {^\s*<message\y} $x]
                }
            }
            out "otk published=$n notices=$m"
            return 1
        }
        megwait {
            lassign [split $rest :] slug secs room
            if {$room ne ""} { set ::MuxRoom $room }
            return [megWait $slug [expr {$secs eq "" ? 90 : $secs}]]
        }
        caps {
            set own 0
            if {![catch {[C] caps own} o] && [string first $::NS_MG $o] >= 0} { set own 1 }
            out "caps megolm=$own"
            return 1
        }
        online {
            if {![until $rest {$::Connected}]} { out "timeout online"; return 0 }
            out "online"
            return 1
        }
        sleep {
            pause [expr {int($rest * 1000)}]
            return 1
        }
        default {
            out "unknown step $step"
            return 0
        }
    }
}

proc accept {ch addr port} {
    fconfigure $ch -translation lf -encoding utf-8 -buffering line -blocking 1
    fileevent $ch readable [list command $ch]
}

proc command {ch} {
    fileevent $ch readable {}
    if {[gets $ch line] < 0} { catch {close $ch}; return }
    set ::Out $ch
    set rc 0
    foreach step $line {
        if {[catch {runStep $step} ok opts]} {
            out "error $step: $ok"
            puts stderr [dict get $opts -errorinfo]
            set rc 1
        } elseif {!$ok} {
            set rc 1
        }
    }
    catch {puts $ch "\x04 $rc"}
    catch {close $ch}
    set ::Out ""
}

proc serve {profile} {
    fconfigure stderr -encoding utf-8
    set ::Profile $profile
    set ::Acc [regsub {[0-9]+$} $profile ""]@$::domain
    set ::Out ""
    set ::Connected 0
    set ::Matched [dict create]
    set ::Room ""
    start
    set s [socket -server accept -myaddr 127.0.0.1 0]
    set port [lindex [fconfigure $s -sockname] 2]
    set f [open [file join [profileDir $profile] port] w]
    puts $f $port
    close $f
    puts stderr "listening on $port"
    vwait forever
}

if {[llength $argv] < 2} usage
if {[lindex $argv 0] eq "--serve"} {
    serve [lindex $argv 1]
} else {
    client [lindex $argv 0] [lrange $argv 1 end]
}
