# people::broker (directory/component/broker.tcl): the personal-code lookup
# on a component over fakepeer's component listener, a stand-in broker
# behind -lookup -- disco#info names a user directory that searches, the
# form has the one field, a known code is one row with the JID asked of the
# broker by its lookup URL with the bearer token, an unknown code an empty
# result (the EE prefix and spaces tolerated), not eleven digits
# not-acceptable without asking the broker, the rates per asker, per
# asker's domain and in all, a broker that does not answer
# remote-server-timeout and one that fails internal-server-error, no broker
# service-unavailable, askers aged out forgotten, a malformed asker refused;
# the component's link up only after the handshake, never with a wrong
# secret; and the program's secrets from a file or the environment, never
# left in the environment. (Until libtacky 1.3 these were its
# tests/client/test_directory.tcl and test_directory_link.tcl, over the
# backend's -directory role.)
package require tacky::xmpp::component
package require people::broker
package require tacky::fakepeer

set ::D people.test
set ::SECRET hunter2
set ::alice alice@example.org/desk

# The stand-in broker: records the URLs and tokens asked, answers from
# ::brokerAnswers (personal code -> JID) with 200, else 404, later, like
# tacky::http; ::brokerDown answers nothing completed, ::brokerStatus
# another code.
set ::brokerAnswers {37101010021 yv4whjp5zo4j@example.org}
proc fakeLookup {url token command} {
    lappend ::brokerAsked [list $url $token]
    regexp {personal_code=(\d+)} $url -> code
    after 5 [list apply {{command code} {
        if {$::brokerDown} {
            {*}$command {status 0 error {connection refused} body {}}
        } elseif {$::brokerStatus ne ""} {
            {*}$command [dict create status $::brokerStatus error "" body oops]
        } elseif {[dict exists $::brokerAnswers $code]} {
            {*}$command [dict create status 200 error "" \
                body "{\"jid\":\"[dict get $::brokerAnswers $code]\"}"]
        } else {
            {*}$command {status 404 error {} body {<html>not found</html>}}
        }
    }} $command $code]
}

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}
proc next {type {timeout 3000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::events]} {incr i} {
            set ev [lindex $::events $i]
            if {[dict get $ev type] eq $type} {
                set ::cursor [expr {$i + 1}]
                return $ev
            }
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 20)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}

proc up {args} {
    set ::events {}
    set ::cursor 0
    set ::brokerAsked {}
    set ::brokerDown 0
    set ::brokerStatus ""
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    if {![llength $args]} {
        set args {-broker http://broker.test:8080 -token t0ken -rate 3 -domain-rate 5 -global-rate 8}
    }
    people::broker::serve $::H -lookup fakeLookup {*}$args
    tacky::xmpp::component connect $::H
    if {[next ready] eq ""} { error "the component never became ready" }
    peer wait ready 2000
    peer forget
}
proc down {} {
    catch {people::broker::unserve $::H}
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
}
proc got {{timeout 2000}} {
    set e [peer wait stanza $timeout]
    if {$e eq ""} { return "" }
    return [lindex $e 1]
}
proc ask {xml} {
    peer send-stanza $xml
    return [got]
}
proc condition {node} {
    if {[xsearch $node -get @type] ne "error"} { return [xsearch $node -get @type] }
    return [xsearch $node error * -get tag]
}
# Ask for CODE as ASKER; the answer stanza.
proc lookup {code {asker ""}} {
    if {$asker eq ""} { set asker $::alice }
    ask "<iq type='set' id='q[incr ::qn]' from='$asker' to='$::D'><query xmlns='jabber:iq:search'>\
        <x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>\
        <value>jabber:iq:search</value></field><field var='isikukood'><value>$code</value></field>\
        </x></query></iq>"
}

set wire {-setup up -cleanup down}

test broker-disco {disco#info names a user directory that searches and answers pings} {*}$wire -body {
    set s [ask "<iq type='get' id='d1' from='$::alice' to='$::D'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"]
    set feats [xsearch $s query feature -gather @var]
    set p [ask "<iq type='get' id='p1' from='$::alice' to='$::D'><ping xmlns='urn:xmpp:ping'/></iq>"]
    list [xsearch $s -get @type] [xsearch $s query identity -get @category] \
        [xsearch $s query identity -get @type] [xsearch $s query identity -get @name] \
        [expr {"jabber:iq:search" in $feats}] [expr {"urn:xmpp:ping" in $feats}] [xsearch $p -get @type]
} -result {result directory user {People by personal code} 1 1 result}

test broker-form {the search form has the one field, required} {*}$wire -body {
    set s [ask "<iq type='get' id='f1' from='$::alice' to='$::D'><query xmlns='jabber:iq:search'/></iq>"]
    list [xsearch $s -get @type] [lmap f [xsearch $s query x field] {xsearch $f -get @var}] \
        [expr {[xsearch $s query x field @var isikukood required] ne ""}]
} -result {result {FORM_TYPE isikukood} 1}

test broker-known-code {a known code is one row with the JID, asked of the broker by its URL with the token} {*}$wire -body {
    set s [lookup 37101010021]
    list [xsearch $s -get @type] [xsearch $s query x item field @var jid value -get body] \
        [lindex $::brokerAsked end]
} -result {result yv4whjp5zo4j@example.org {http://broker.test:8080/internal/v1/lookup?personal_code=37101010021 t0ken}}

test broker-unknown-code {an unknown code is an empty result, not an error; EE prefix and spaces are tolerated} {*}$wire -body {
    set s [lookup "EE 471 0101 0033"]
    list [xsearch $s -get @type] [llength [xsearch $s query x item]] \
        [string match {*personal_code=47101010033} [lindex $::brokerAsked end 0]]
} -result {result 0 1}

test broker-bad-code {not eleven digits is not-acceptable, and the broker is not asked} {*}$wire -body {
    set s [lookup 12345]
    list [condition $s] [llength $::brokerAsked]
} -result {not-acceptable 0}

test broker-rate {the fourth lookup within a minute is resource-constraint} {*}$wire -body {
    lookup 37101010021; lookup 37101010021; lookup 37101010021
    condition [lookup 37101010021]
} -result {resource-constraint}

test broker-down {a broker that does not answer is remote-server-timeout} {*}$wire -body {
    set ::brokerDown 1
    condition [lookup 37101010021]
} -result {remote-server-timeout}

test broker-fails {a broker answering other than 200 or 404 is internal-server-error} {*}$wire -body {
    set ::brokerStatus 500
    condition [lookup 37101010021]
} -result {internal-server-error}

test broker-none {with no broker configured a lookup is service-unavailable} -setup {
    up -broker ""
} -cleanup down -body {
    list [condition [lookup 37101010021]] [llength $::brokerAsked]
} -result {service-unavailable 0}

test broker-domain-rate {one domain gets domain-rate lookups a minute, however many accounts it asks from} {*}$wire -body {
    lmap i {1 2 3 4 5 6} { condition [lookup 37101010021 asker$i@evil.example/r] }
} -result {result result result result result resource-constraint}

test broker-global-rate {the lookup as a whole gets global-rate lookups a minute, however many domains ask} {*}$wire -body {
    set out {}
    foreach d {a b c} {
        foreach i {1 2 3} { lappend out [condition [lookup 37101010021 u$i@$d.example/r]] }
    }
    set out
} -result {result result result result result result result result resource-constraint}

test broker-forgets {an asker whose lookups have aged out is forgotten, not kept for ever} {*}$wire -body {
    set t0 [clock milliseconds]
    people::broker::Allowed $::H once@gone.example/r $t0
    people::broker::Allowed $::H other@here.example/r [expr {$t0 + 120000}]
    people::broker::Askers $::H
} -result {* domain:here.example jid:other@here.example}

test broker-malformed-asker {a malformed asker is refused, not an error} {*}$wire -body {
    people::broker::Allowed $::H @@@
} -result 0

test broker-serve-refuses-bad-options {serve names its options and refuses a bad rate} -body {
    list [catch {people::broker::serve h0 -frob 1} e1] [string match "serve: unknown option -frob*" $e1] \
        [catch {people::broker::serve h0 -rate 0} e2] $e2
} -result {1 1 1 {serve: -rate is a positive count}}

# The link: ready only after the XEP-0114 handshake; a secret the server
# refuses never.
test broker-link-up {the component is ready once the handshake is done} -setup {
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::events {}; set ::cursor 0
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    people::broker::serve $::H -lookup fakeLookup
} -cleanup down -body {
    set before [dict get [tacky::xmpp::component status $::H] ready]
    tacky::xmpp::component connect $::H
    list $before [expr {[next ready] ne ""}] [dict get [tacky::xmpp::component status $::H] ready]
} -result {0 1 1}

test broker-link-wrong-secret {a component whose secret the server refuses never becomes ready} -setup {
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::events {}; set ::cursor 0
    set ::H [tacky::xmpp::component new -domain $::D -secret wrong -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    people::broker::serve $::H -lookup fakeLookup
} -cleanup down -body {
    tacky::xmpp::component connect $::H
    list [next ready 500] [dict get [tacky::xmpp::component status $::H] ready]
} -result {{} 0}

# The program's secrets: a file wins over the environment, and the
# environment never keeps them.
test broker-secret-from-file-or-env {a secret comes from its file or the environment, which is scrubbed} -setup {
    set f [makeFile "tok-123\n" broker-token.txt]
} -cleanup {
    removeFile broker-token.txt
    unset -nocomplain ::env(BROKER_TOKEN)
} -body {
    set ::env(BROKER_TOKEN) fromenv
    set a [people::broker::Secret "" BROKER_TOKEN]
    set b [info exists ::env(BROKER_TOKEN)]
    set ::env(BROKER_TOKEN) fromenv
    set c [people::broker::Secret $f BROKER_TOKEN]
    list $a $b $c [info exists ::env(BROKER_TOKEN)] \
        [catch {people::broker::Secret /nonexistent/secret BROKER_TOKEN}]
} -result {fromenv 0 tok-123 0 1}

test broker-main-refuses {the program wants a domain and a secret, and names an unknown option} -cleanup {
    unset -nocomplain ::env(COMPONENT_SECRET)
} -body {
    unset -nocomplain ::env(COMPONENT_SECRET) ::env(BROKER_DOMAIN)
    list [people::broker::main {-domain people.test}] [people::broker::main {-secret s}] \
        [people::broker::main {-secret-file}]
} -errorOutput * -match glob -result {2 2 2}
