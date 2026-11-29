# broker.tcl - `people::broker`, the personal-code lookup: an XEP-0114
# component (tacky::xmpp::component) that answers XEP-0055 Jabber Search
# with one field, the personal code.
#
# The people directory (directory.tcl) lists what people listed about
# themselves. This component answers a different question: "which account
# is the person with this personal code?", the way isikukood@eesti.ee names
# a mailbox. It does not know: the JID key that turns a code into a
# localpart lives in the broker, the deployment's own service that holds
# it, so this asks the broker's internal lookup over HTTP with a bearer
# token and relays the answer. Nothing is stored here. Until libtacky 1.3
# this was the backend's `-directory` role (libtacky's
# tacky/xmpp/modules/directory.tcl, `tacky_directory`); here it is its own
# program mode, `people-directory broker`, over the public component API.
#
# What it exposes on the wire, all standard: disco#info (identity
# directory/user, features jabber:iq:search, jabber:x:data, urn:xmpp:ping),
# disco#items (empty), jabber:iq:search get (a form with `isikukood`) and
# set (an x:data result with one row, or none), ping. A submit without the
# field or with a code that is not eleven digits is `not-acceptable`, one
# over the rates `resource-constraint`, no broker configured
# `service-unavailable`, a broker that does not answer
# `remote-server-timeout`, one answering other than 200 or 404
# `internal-server-error`.
#
#   people::broker::serve H ?-broker URL? ?-token T? ?-name N? ?-rate 10?
#           ?-domain-rate 30? ?-global-rate 100? ?-lookup CMD?
#       wires the lookup onto a tacky::xmpp::component handle. -broker is the
#       broker's base URL (GET URL/internal/v1/lookup?personal_code=CODE,
#       `Authorization: Bearer T`; the JID is the answer's `jid`); the rates
#       are lookups a minute per asker, per asker's domain and for everyone
#       together. -lookup stands in for the HTTP call: {*}CMD URL TOKEN CB,
#       which later calls {*}CB DONE with tacky::http's done dict (status
#       N, error TEXT, body TEXT); empty: tacky::http::get.
#   people::broker::unserve H
#   people::broker::main ARGV  -> exit status (serves until killed)

package require tacky::xmpp::component
# The program's log and events (Say, OnEvent, Stop) are the directory's.
package require people::directory

namespace eval ::people::broker {
    variable NS_SEARCH jabber:iq:search
    variable NS_DATA jabber:x:data
    variable FIELD isikukood
    # Per handle: {broker URL token T name N rate R domain_rate R
    # global_rate R lookup CMD asked {KEY {MS ..} ..} pruned MS}
    variable Served
    array set Served {}
}

proc ::people::broker::serve {H args} {
    variable Served
    variable NS_SEARCH
    variable NS_DATA
    set opts [dict create -broker "" -token "" -name "People by personal code" \
        -rate 10 -domain-rate 30 -global-rate 100 -lookup ""]
    foreach {k v} $args {
        if {![dict exists $opts $k]} {
            error "serve: unknown option $k ([join [dict keys $opts] {, }])"
        }
        dict set opts $k $v
    }
    foreach k {-rate -domain-rate -global-rate} {
        set v [dict get $opts $k]
        if {![string is entier -strict $v] || $v < 1} { error "serve: $k is a positive count" }
    }
    set Served($H) [dict create broker [dict get $opts -broker] token [dict get $opts -token] \
        name [dict get $opts -name] rate [dict get $opts -rate] \
        domain_rate [dict get $opts -domain-rate] global_rate [dict get $opts -global-rate] \
        lookup [dict get $opts -lookup] asked {} pruned 0]
    set C ::tacky::xmpp::component
    $C disco $H identity directory user -name [dict get $opts -name]
    $C disco $H feature $NS_SEARCH $NS_DATA urn:xmpp:ping
    $C handle $H iq get $NS_SEARCH [list ::people::broker::OnForm]
    $C handle $H iq set $NS_SEARCH [list ::people::broker::OnSearch]
    $C handle $H iq get urn:xmpp:ping [list ::people::broker::OnPing]
    return
}

proc ::people::broker::unserve {H} {
    variable Served
    unset -nocomplain Served($H)
}

proc ::people::broker::OnPing {H req} {
    tacky::xmpp::component reply $H $req
}

# The form: one field, and the instructions say what it is.
proc ::people::broker::OnForm {H req} {
    variable NS_SEARCH
    variable NS_DATA
    variable FIELD
    tacky::xmpp::component reply $H $req [j query -ns $NS_SEARCH {
        j instructions -body "Enter a person's Estonian personal code (isikukood) to find their account."
        j x -ns $NS_DATA -type form {
            j title -body "Find by personal code"
            j field -var FORM_TYPE -type hidden { j value -body $NS_SEARCH }
            j field -var $FIELD -type text-single -label "Personal code" { j required }
        }
    }]
}

# One asker gets -rate lookups a minute, its domain -domain-rate and
# everyone together -global-rate: the answer is an oracle over a small,
# structured space, so nobody may run through it - not from many accounts,
# nor from a federated domain minting them. A refused lookup counts against
# nothing.
proc ::people::broker::Allowed {H from {now ""}} {
    variable Served
    if {![jid valid $from]} { return 0 }
    set asker [jid norm [jid bare $from]]
    if {$now eq ""} { set now [tacky::clock milliseconds] }
    Prune $H $now
    set limits [list jid:$asker [dict get $Served($H) rate] \
        domain:[jid domain $asker] [dict get $Served($H) domain_rate] \
        * [dict get $Served($H) global_rate]]
    foreach {key limit} $limits {
        if {[llength [Recent $H $key $now]] >= $limit} { return 0 }
    }
    set asked [dict get $Served($H) asked]
    foreach {key limit} $limits { dict lappend asked $key $now }
    dict set Served($H) asked $asked
    return 1
}

# The times under KEY still inside the minute; the key goes when none is.
proc ::people::broker::Recent {H key now} {
    variable Served
    set asked [dict get $Served($H) asked]
    if {![dict exists $asked $key]} { return {} }
    set recent {}
    foreach t [dict get $asked $key] { if {$now - $t < 60000} { lappend recent $t } }
    if {[llength $recent]} { dict set asked $key $recent } else { dict unset asked $key }
    dict set Served($H) asked $asked
    return $recent
}

# Once a minute, every key: an asker who never comes back is dropped too.
proc ::people::broker::Prune {H now} {
    variable Served
    if {$now - [dict get $Served($H) pruned] < 60000} return
    dict set Served($H) pruned $now
    foreach key [dict keys [dict get $Served($H) asked]] { Recent $H $key $now }
}

# The keys whose lookups are still counted (for the suites).
proc ::people::broker::Askers {H} {
    variable Served
    return [lsort [dict keys [dict get $Served($H) asked]]]
}

proc ::people::broker::OnSearch {H req} {
    variable Served
    variable NS_DATA
    variable FIELD
    set C ::tacky::xmpp::component
    set from [xsearch $req -get @from]
    set payload [xsearch $req 0 -get node]
    set code ""
    set x [xsearch $payload x -ns $NS_DATA -get node]
    if {$x ne ""} {
        xsearch $x field -script f {
            if {[xsearch $f -get @var] eq $FIELD} { set code [xsearch $f value -get body] }
        }
    } else {
        # A client without data forms may put the field as a child.
        set code [xsearch $payload $FIELD -get body]
    }
    set code [string map {" " ""} [string trim $code]]
    regsub -nocase {^EE} $code {} code
    if {![regexp {^\d{11}$} $code]} {
        $C error $H $req not-acceptable -type modify -text "A personal code is eleven digits"
        return
    }
    if {![Allowed $H $from]} {
        $C error $H $req resource-constraint -type wait -text "Too many lookups; wait a minute"
        return
    }
    set broker [dict get $Served($H) broker]
    if {$broker eq ""} {
        $C error $H $req service-unavailable -type cancel -text "No lookup service configured"
        return
    }
    set url "[string trimright $broker /]/internal/v1/lookup?personal_code=$code"
    set token [dict get $Served($H) token]
    set lookup [dict get $Served($H) lookup]
    if {[catch {
        if {$lookup ne ""} {
            {*}$lookup $url $token [list ::people::broker::OnAnswer $H $req]
        } else {
            tacky::http::get $url -headers [list Authorization "Bearer $token"] \
                -timeout-ms 10000 -max-bytes 65536 \
                -command [list ::people::broker::OnAnswer $H $req]
        }
    } err]} {
        Log $H warn "broker: lookup failed to start: $err"
        $C error $H $req remote-server-timeout -type wait
    }
}

# DONE is tacky::http's done dict: status is the HTTP code of a completed
# exchange (0 when nothing completed, `error` saying why); the broker's
# 404 is an answer (nobody with that code), not a fault.
proc ::people::broker::OnAnswer {H req done} {
    variable Served
    variable NS_SEARCH
    variable NS_DATA
    if {![info exists Served($H)]} return
    set C ::tacky::xmpp::component
    set status [expr {[dict exists $done status] ? [dict get $done status] : 0}]
    if {$status == 0} {
        set why [expr {[dict exists $done error] ? [dict get $done error] : "no answer"}]
        Log $H warn "broker: unreachable: $why"
        $C error $H $req remote-server-timeout -type wait
        return
    }
    set jid ""
    if {$status == 200} {
        catch { set jid [dict get [::tacky::core::json::parse [dict get $done body]] jid] }
    } elseif {$status != 404} {
        Log $H warn "broker: answered $status"
        $C error $H $req internal-server-error -type cancel
        return
    }
    $C reply $H $req [j query -ns $NS_SEARCH {
        j x -ns $NS_DATA -type result {
            j field -var FORM_TYPE -type hidden { j value -body $NS_SEARCH }
            j reported {
                j field -var jid -type jid-single -label "Jabber ID"
            }
            if {$jid ne ""} {
                j item {
                    j field -var jid { j value -body $jid }
                }
            }
        }
    }]
}

proc ::people::broker::Log {H level text} {
    ::people::directory::Say $level $text
}

# -- the program --------------------------------------------------------------

set ::people::broker::USAGE {usage:
  people-directory broker ?-domain D? ?-secret-file PATH? ?-host 127.0.0.1?
                       ?-port 5347? ?-server S? ?-broker URL? ?-token-file PATH?
                       ?-name N? ?-rate 10? ?-domain-rate 30? ?-global-rate 100?
                       ?-log info?
-broker is the broker's base URL (http only to this machine, else https);
-rate, -domain-rate and -global-rate are lookups a minute per asker, per
asker's domain and in all. The XEP-0114 secret and the broker's bearer
token are never on the command line: a file each (-secret-file,
-token-file) or the environment (COMPONENT_SECRET, BROKER_TOKEN), read
once and removed from it.
Environment: BROKER_DOMAIN, COMPONENT_SECRET, BROKER_HOST, BROKER_PORT,
BROKER_URL, BROKER_TOKEN.}

proc ::people::broker::Env {name {default ""}} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

# A secret: the file's first line when a file is named, else the
# environment's; the variable is removed either way, so no child inherits it.
proc ::people::broker::Secret {file envName} {
    set value [Env $envName]
    unset -nocomplain ::env($envName)
    if {$file ne ""} {
        set f [open $file r]
        set value [string trim [read $f] "\r\n"]
        close $f
    }
    return $value
}

proc ::people::broker::main {argv} {
    variable USAGE
    array set opt [list -domain [Env BROKER_DOMAIN] -secret-file "" \
        -host [Env BROKER_HOST 127.0.0.1] -port [Env BROKER_PORT 5347] -server "" \
        -broker [Env BROKER_URL] -token-file "" -name "People by personal code" \
        -rate 10 -domain-rate 30 -global-rate 100 -log info]
    if {[llength $argv] % 2} { puts stderr $USAGE; return 2 }
    foreach {k v} $argv {
        if {![info exists opt($k)]} { puts stderr "unknown option $k\n$USAGE"; return 2 }
        set opt($k) $v
    }
    if {[catch {
        set secret [Secret $opt(-secret-file) COMPONENT_SECRET]
        set token [Secret $opt(-token-file) BROKER_TOKEN]
    } err]} {
        puts stderr "broker: $err"
        return 1
    }
    if {$opt(-domain) eq ""} { puts stderr "-domain is required\n$USAGE"; return 2 }
    if {$secret eq ""} { puts stderr "a secret is required (-secret-file or COMPONENT_SECRET)\n$USAGE"; return 2 }
    set levels {debug 0 info 1 warn 2 error 3}
    if {![dict exists $levels $opt(-log)]} { puts stderr "-log is debug, info, warn or error"; return 2 }
    set ::people::directory::LogLevel [dict get $levels $opt(-log)]
    set server [expr {$opt(-server) ne "" ? [list -server $opt(-server)] : {}}]
    set H [tacky::xmpp::component new -domain $opt(-domain) -secret $secret \
        -host $opt(-host) -port $opt(-port) {*}$server -name $opt(-name) \
        -command ::people::directory::OnEvent]
    if {[catch {serve $H -broker $opt(-broker) -token $token -name $opt(-name) \
            -rate $opt(-rate) -domain-rate $opt(-domain-rate) \
            -global-rate $opt(-global-rate)} err]} {
        puts stderr "broker: $err"
        tacky::xmpp::component destroy $H
        return 2
    }
    if {$opt(-broker) eq ""} { Log $H warn "broker: no -broker: every lookup is service-unavailable" }
    package require tacky::http
    tacky::xmpp::component connect $H
    vwait ::people::directory::Stop
    return $::people::directory::Stop
}

package provide people::broker 0.1
