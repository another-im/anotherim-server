# people::directory (directory/component): the people directory, its
# store on a scratch SQLite file and its service on a component over
# fakepeer's component listener, as libtacky's test_component_adhoc.tcl drives one --
# phone numbers normalised (with and without the country code, 00, a trunk
# 0), the name's caseless word prefixes, phone and code exact, every
# criterion together, nothing for an empty query, 30 rows at most; a
# listing replacing the last, a code another JID holds refused conflict, the
# registry's rows (import: CSV with quotes and a header, all or nothing, a
# code taken from a self-listed JID, a person's own phone kept) whose name
# and code nobody changes; and on the wire disco#info, the search form, a
# data-form and a legacy search answering jid and name only, the rate
# limits (per searcher, per domain, in all), searching for local users
# only and a name of two letters at least, the listing iq from a local
# user (a foreign one, or one naming someone else, forbidden), a phone or
# code the registry gave another refused and -self-phone/-self-code 0
# keeping them to the registry, unlist, the two ad-hoc commands, and a log
# that holds counts, never a query; and the listing as XEP-0077
# registration (jabber:iq:register advertised, the form prefilled with
# <registered/> once listed, a submit replacing the entry, <remove/>
# unlisting, the same refusals and rate, a malformed iq bad-request).
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require people::directory
package require tacky::fakepeer

set ::D people.example.test
set ::SECRET s3cret
set ::NS https://ns.another.im/directory/0
set ::NS_COMMANDS http://jabber.org/protocol/commands
set ::Dir [file join [file tempdir] people-directory-[pid]]
file mkdir $::Dir
set ::DbN 0

namespace eval ::pd {
    namespace import ::people::directory::*
}
interp alias {} pd {} namespace eval ::pd

proc freshdb {args} {
    set ::S [people::directory::open [file join $::Dir db[incr ::DbN].sqlite] {*}$args]
}
proc closedb {} { catch {people::directory::close $::S} }
proc lst {jid args} { people::directory::listing $::S $jid $args }
proc find {args} { people::directory::search $::S $args }
proc jids {rows} { lmap r $rows {dict get $r jid} }
# The fail condition of SCRIPT, or "ok".
proc refusal {script} {
    if {[catch {uplevel 1 $script} msg opts]} {
        if {[::tacky::xmpp::fail::is $opts]} { return [lindex [::tacky::xmpp::fail::args $opts] 0] }
        return "error: $msg"
    }
    return ok
}
proc importText {text} {
    set f [file join $::Dir import[incr ::DbN].csv]
    set fh [open $f w]
    fconfigure $fh -encoding utf-8
    puts -nonewline $fh $text
    close $fh
    set fh [open $f r]
    fconfigure $fh -encoding utf-8
    try {
        return [people::directory::import $::S $fh]
    } finally {
        close $fh
    }
}

# -- the store -----------------------------------------------------------------------

test people-phone-three-spellings-are-one-number \
    {"+372 5123 4567", "37251234567" and "5123 4567" with country code 372 are one number} -body {
    lmap t {{+372 5123 4567} 37251234567 {5123 4567} 0037251234567 {(0) 5123-4567}} {
        people::directory::phone $t 372
    }
} -result {37251234567 37251234567 37251234567 37251234567 37251234567}

test people-phone-without-a-country-code-is-international \
    {without a country code a number is taken as written, its digits alone} -body {
    list [people::directory::phone 37251234567] [people::directory::phone {+1 (555) 010-9999}]
} -result {37251234567 15550109999}

test people-phone-is-kept-without-a-plus \
    {a phone is kept, shown and matched as digits alone: "+372 5123 4567" is 37251234567, and a search with or without "+" finds it} -setup {
    freshdb -country-code 372
    lst riho@example.test name "Riho Moisaar" phone " +372 5123 4567 "
} -body {
    list [dict get [people::directory::entry $::S riho@example.test] phone] \
        [$::S onecolumn {SELECT phone_normalised FROM people}] \
        [jids [find phone +37251234567]] [jids [find phone " +372 5123 4567"]] [jids [find phone 37251234567]]
} -cleanup closedb -result {37251234567 37251234567 riho@example.test riho@example.test riho@example.test}

test people-phone-plus-of-an-older-file-is-dropped \
    {a version 1 file's "+DIGITS" phones lose the "+" when it is opened: shown and found as digits} -setup {
    set f [file join $::Dir db[incr ::DbN].sqlite]
    sqlite3 old $f
    old eval {
        CREATE TABLE people (jid TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '',
            name_folded TEXT NOT NULL DEFAULT '', phone_normalised TEXT, code TEXT,
            provisioned INTEGER NOT NULL DEFAULT 0, phone_provisioned INTEGER NOT NULL DEFAULT 0,
            listed_at INTEGER NOT NULL);
        INSERT INTO people VALUES ('riho@example.test', 'Riho', 'riho', '+37251234567', NULL, 0, 0, 1);
        INSERT INTO people VALUES ('mari@example.test', 'Mari', 'mari', NULL, NULL, 0, 0, 1);
        PRAGMA user_version = 1;
    }
    old close
    set ::S [people::directory::open $f -country-code 372]
} -body {
    list [dict get [people::directory::entry $::S riho@example.test] phone] \
        [dict get [people::directory::entry $::S mari@example.test] phone] \
        [$::S onecolumn {PRAGMA user_version}] \
        [jids [find phone +37251234567]] [jids [find phone 51234567]]
} -cleanup closedb -result {37251234567 {} 2 riho@example.test riho@example.test}

test people-phone-refuses-what-is-no-number \
    {letters, too few or too many digits are no phone number} -body {
    lmap t {abc 12a4567 12 +12345 1234567890123456789 {}} {
        expr {[catch {people::directory::phone $t 372}] ? "no" : "yes"}
    }
} -result {no no no no no no}

test people-open-refuses-a-bad-country-code {a country code is one to three digits} -body {
    catch {people::directory::open [file join $::Dir x.sqlite] -country-code 3720} msg
    set msg
} -match glob -result {*one to three digits*}

test people-search-name-is-caseless-word-prefixes \
    {a name matches when each word of the query starts a word of the listed name, case aside} -setup {
    freshdb -country-code 372
    lst riho@example.test name "Riho Moisaar"
    lst toomas@example.test name "Toomas Akkerman"
    lst mari@example.test name "Mari-Liis Õunapuu"
} -body {
    list [jids [find name riho]] [jids [find name MOI]] [jids [find name "moisaar riho"]] \
        [jids [find name "ri ak"]] [jids [find name liis]] [jids [find name õuna]] \
        [jids [find name oisaar]] [jids [find name "%"]] [jids [find name "_iho"]]
} -cleanup closedb -result {riho@example.test riho@example.test riho@example.test {} mari@example.test mari@example.test {} {} {}}

test people-search-phone-and-code-are-exact \
    {a phone matches its normalised form, a code exactly; every criterion given must hold} -setup {
    freshdb -country-code 372
    lst riho@example.test name "Riho Moisaar" phone "+372 5123 4567" code 38001011234
    lst toomas@example.test name "Toomas Akkerman" phone "5555 1111"
} -body {
    list [jids [find phone 37251234567]] [jids [find phone "5123 4567"]] [jids [find phone 5123]] \
        [jids [find code 38001011234]] [jids [find code 3800101123]] \
        [jids [find name riho code 38001011234]] [jids [find name toomas code 38001011234]] \
        [jids [find phone nonsense]]
} -cleanup closedb -result {riho@example.test riho@example.test {} riho@example.test {} riho@example.test {} {}}

test people-search-empty-answers-nothing {a query with every field empty answers nothing, not everyone} -setup {
    freshdb
    lst riho@example.test name "Riho Moisaar"
} -body {
    list [find] [find name "" phone "  " code ""] [find name "   "]
} -cleanup closedb -result {{} {} {}}

test people-search-answers-thirty-at-most {at most 30 rows, sorted by name} -setup {
    freshdb
    for {set i 10} {$i < 50} {incr i} { lst p$i@example.test name "Person $i" }
} -body {
    set rows [find name person]
    list [llength $rows] [dict get [lindex $rows 0] name] [dict keys [lindex $rows 0]]
} -cleanup closedb -result {30 {Person 10} {jid name}}

test people-listing-replaces-and-omits {a listing replaces the last; a field left out is not listed} -setup {
    freshdb -country-code 372
} -body {
    lst riho@example.test name "Riho Moisaar" phone 51234567 code 38001011234
    lst riho@example.test name "Riho M"
    set e [people::directory::entry $::S riho@example.test]
    list [dict get $e name] [dict get $e phone] [dict get $e code] [jids [find code 38001011234]] \
        [refusal {lst riho@example.test}] [refusal {lst riho@example.test name "" phone " "}]
} -cleanup closedb -result {{Riho M} {} {} {} bad-request bad-request}

test people-listing-a-held-code-is-conflict \
    {a code another JID holds is refused conflict and the first keeps it} -setup {
    freshdb
    lst riho@example.test name "Riho Moisaar" code 38001011234
} -body {
    list [refusal {lst mallory@example.test name Mallory code 38001011234}] \
        [jids [find code 38001011234]] [people::directory::entry $::S mallory@example.test] \
        [refusal {lst riho@example.test name "Riho" code 38001011234}]
} -cleanup closedb -result {conflict riho@example.test {} ok}

test people-unlist-removes {unlist removes the entry; unlisting nothing is no error} -setup {
    freshdb
    lst riho@example.test name "Riho Moisaar"
} -body {
    people::directory::unlist $::S riho@example.test
    list [find name riho] [refusal {people::directory::unlist $::S riho@example.test}]
} -cleanup closedb -result {{} ok}

test people-import-keeps-a-phone-without-a-plus \
    {an imported "+372 5123 4567" is kept as 37251234567 and found with or without "+"} -setup {
    freshdb -country-code 372
} -body {
    importText "jid,name,phone,code\nriho@example.test,Riho Moisaar, +372 5123 4567 ,38001011234\n"
    list [dict get [people::directory::entry $::S riho@example.test] phone] \
        [jids [find phone +37251234567]] [jids [find phone 37251234567]]
} -cleanup closedb -result {37251234567 riho@example.test riho@example.test}

test people-import-provisions-rows \
    {an import writes the registry's rows: a header skipped, quoted fields read, phones normalised} -setup {
    freshdb -country-code 372
} -body {
    set r [importText "jid,name,phone,code\r\nriho@example.test,\"Moisaar, Riho\",5123 4567,38001011234\r\nToomas@Example.Test,\"Toomas \"\"T\"\" Akkerman\",,37001011234\r\n"]
    set e [people::directory::entry $::S toomas@example.test]
    list $r [jids [find phone +37251234567]] [jids [find name moisaar]] [dict get $e name] \
        [dict get $e provisioned] [dict get $e phone_provisioned]
} -cleanup closedb -result {{imported 2} riho@example.test riho@example.test {Toomas "T" Akkerman} 1 0}

test people-import-is-all-or-nothing {one bad line fails the import, every bad line named, nothing written} -setup {
    freshdb
} -body {
    set rc [catch {importText "a@example.test,A,,1\nnot a jid,B,,2\nc@example.test,C,abc,3\nd@example.test,D\ne@example.test,E,,1\n"} msg opts]
    list $rc [dict get $opts -errorcode] [split $msg \n] [find name a]
} -cleanup closedb -result {1 {PEOPLE DIRECTORY IMPORT} {{line 2: not a bare JID} {line 3: not a phone number} {line 4: 2 fields, not four} {line 5: the code is line 1's too}} {}}

test people-import-takes-a-code-from-a-self-listed-jid \
    {the registry wins a code a self-listed JID holds, which loses it} -setup {
    freshdb
    lst mallory@example.test name Mallory code 38001011234
} -body {
    importText "riho@example.test,Riho Moisaar,,38001011234\n"
    list [jids [find code 38001011234]] [dict get [people::directory::entry $::S mallory@example.test] code] \
        [refusal {lst mallory@example.test name Mallory code 38001011234}]
} -cleanup closedb -result {riho@example.test {} conflict}

test people-provisioned-rows-keep-the-registry-fields \
    {a provisioned name and code stay; a phone may be added when the registry gave none; no unlist} -setup {
    freshdb -country-code 372
    importText "riho@example.test,Riho Moisaar,,38001011234\nmari@example.test,Mari,+3725555,\n"
} -body {
    list [refusal {lst riho@example.test name "Someone Else"}] \
        [refusal {lst riho@example.test code 1}] \
        [refusal {lst riho@example.test name "Riho Moisaar" phone 51234567}] \
        [jids [find phone 51234567]] \
        [refusal {people::directory::unlist $::S riho@example.test}] \
        [refusal {lst mari@example.test phone 1234567}] \
        [refusal {lst mari@example.test phone +3725555}]
} -cleanup closedb -result {not-allowed not-allowed ok riho@example.test not-allowed not-allowed ok}

test people-reimport-keeps-a-persons-own-phone \
    {a line without a phone leaves the phone the person added} -setup {
    freshdb -country-code 372
    importText "riho@example.test,Riho Moisaar,,38001011234\n"
    lst riho@example.test phone 51234567
} -body {
    importText "riho@example.test,Riho Moisaar-Tamm,,38001011234\n"
    set e [people::directory::entry $::S riho@example.test]
    list [dict get $e name] [dict get $e phone] [jids [find name tamm]]
} -cleanup closedb -result {{Riho Moisaar-Tamm} 37251234567 riho@example.test}

# -- unverified claims (the audit of 2026-10-21, Medium 3) --------------------------------

test people-listing-refuses-what-the-registry-gave-another \
    {a self-listed phone the registry gave another JID, or a code a provisioned row holds, is conflict; the registry's own holder lists them; a phone a JID only listed itself is no conflict} -setup {
    freshdb -country-code 372
    importText "riho@example.test,Riho Moisaar,+372 5123 4567,38001011234\nmari@example.test,Mari,,\n"
    lst mari@example.test name Mari phone 5555 5555
} -body {
    list [refusal {lst mallory@example.test name "Bank Support" phone 51234567}] \
        [refusal {lst mallory@example.test name "Bank Support" code 38001011234}] \
        [refusal {lst riho@example.test name "Riho Moisaar" phone 51234567 code 38001011234}] \
        [refusal {lst eve@example.test name Eve phone 55555555}] \
        [jids [find phone 51234567]] [people::directory::entry $::S mallory@example.test]
} -cleanup closedb -result {conflict conflict ok ok riho@example.test {}}

test people-import-takes-a-phone-from-self-listers \
    {a phone the registry gives is taken from every JID that listed it as its own, and is theirs no more} -setup {
    freshdb -country-code 372
    lst mallory@example.test name "Bank Support" phone 51234567
    lst eve@example.test name Eve phone 51234567
} -body {
    importText "riho@example.test,Riho Moisaar,5123 4567,\n"
    list [jids [find phone 51234567]] [dict get [people::directory::entry $::S mallory@example.test] phone] \
        [jids [find name bank]] [refusal {lst mallory@example.test name "Bank Support" phone 51234567}]
} -cleanup closedb -result {riho@example.test {} mallory@example.test conflict}

test people-listing-self-phone-and-code-off \
    {with -self-phone 0 and -self-code 0 a listing with a phone or code of one's own is not-allowed; the registry's own phone and code, or a listing without them, pass} -setup {
    freshdb -country-code 372
    importText "riho@example.test,Riho Moisaar,+372 5123 4567,38001011234\nmari@example.test,Mari,,\n"
} -body {
    set off {-self-phone 0 -self-code 0}
    list [refusal {people::directory::listing $::S eve@example.test {name Eve phone 55555555} {*}$off}] \
        [refusal {people::directory::listing $::S eve@example.test {name Eve code 49001011234} {*}$off}] \
        [refusal {people::directory::listing $::S mari@example.test {name Mari phone 55555555} {*}$off}] \
        [refusal {people::directory::listing $::S mari@example.test {name Mari code 49001011234} {*}$off}] \
        [refusal {people::directory::listing $::S riho@example.test {name {Riho Moisaar} phone 51234567 code 38001011234} {*}$off}] \
        [refusal {people::directory::listing $::S eve@example.test {name Eve} {*}$off}] \
        [refusal {people::directory::listing $::S eve@example.test {name Eve phone 55555555} -self-phone 1 -self-code 0}] \
        [catch {people::directory::listing $::S eve@example.test {name Eve} -bogus 1}] \
        [jids [find phone 55555555]]
} -cleanup closedb -result {not-allowed not-allowed not-allowed not-allowed ok ok ok 1 eve@example.test}

test people-main-imports-a-file {`directory import FILE` imports and says how many; a bad line exits 1} -setup {
    set f [file join $::Dir main.csv]
    set fh [open $f w]; puts $fh "riho@example.test,Riho,,1"; close $fh
    set g [file join $::Dir bad.csv]
    set fh [open $g w]; puts $fh "nobody,x,,"; close $fh
    set db [file join $::Dir main.sqlite]
} -body {
    set a [people::directory::main [list import $f -db $db]]
    set b [people::directory::main [list import $g -db $db]]
    set c [people::directory::main {frobnicate}]
    set S2 [people::directory::open $db]
    set rows [people::directory::search $S2 {code 1}]
    people::directory::close $S2
    list $a $b $c [jids $rows]
} -output {directory: imported 1 rows into *} -match glob -errorOutput * -result {0 1 2 riho@example.test}

# -- the service on the wire ------------------------------------------------------------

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
    freshdb -country-code 372
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    people::directory::serve $::H $::S {*}$args
    tacky::xmpp::component connect $::H
    if {[next ready] eq ""} { error "the component never became ready" }
    peer wait ready 2000
    peer forget
}
proc down {} {
    catch {people::directory::unserve $::H}
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
    closedb
}
proc got {{timeout 2000}} {
    set e [peer wait stanza $timeout]
    if {$e eq ""} { return "" }
    return [lindex $e 1]
}
proc attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}
proc condition {node} {
    if {[attr $node type] ne "error"} { return [attr $node type] }
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        foreach k [dict get $c children] {
            if {[dict get $k tag] ne "text"} { return [dict get $k tag] }
        }
    }
    return ""
}
proc ask {xml} {
    peer send-stanza $xml
    return [got]
}
proc searchXml {id from fields} {
    set f ""
    foreach {var val} $fields { append f "<field var='$var'><value>$val</value></field>" }
    return "<iq type='set' id='$id' from='$from' to='$::D'><query xmlns='jabber:iq:search'>\
        <x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>\
        <value>jabber:iq:search</value></field>$f</x></query></iq>"
}
# {reported-vars {{var value ..} ..}} of a search result.
proc rows {r} {
    set x [xsearch $r query x -ns jabber:x:data -get node]
    set form [::tacky::forms::parse $x]
    set rep [lmap c [dict get $form reported] {dict get $c var}]
    set items [lmap it [dict get $form items] {
        concat {*}[lmap f $it {list [dict get $f var] [lindex [dict get $f value] 0]}]
    }]
    list $rep $items
}
proc listingXml {id from inner {attrs ""}} {
    return "<iq type='set' id='$id' from='$from' to='$::D'><listing xmlns='$::NS' $attrs>$inner</listing></iq>"
}

set wire {-setup up -cleanup down}

test people-wire-disco-names-the-directory \
    {disco#info: directory/user named People; search, data forms, commands and the listing namespace} \
    {*}$wire -body {
    set r [ask "<iq type='get' id='d1' from='u@example.test/r' to='$::D'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"]
    set q [lindex [dict get $r children] 0]
    set ids [lmap c [xsearch $q identity] {list [attr $c category] [attr $c type] [attr $c name]}]
    set feats [lsort [lmap c [xsearch $q feature] {attr $c var}]]
    list $ids [expr {"jabber:iq:search" in $feats}] [expr {"jabber:x:data" in $feats}] \
        [expr {$::NS_COMMANDS in $feats}] [expr {$::NS in $feats}]
} -result {{{directory user People}} 1 1 1 1}

test people-wire-the-search-form {the search form: name, phone and code, and the legacy fields} {*}$wire -body {
    set r [ask "<iq type='get' id='f1' from='u@example.test/r' to='$::D'><query xmlns='jabber:iq:search'/></iq>"]
    set q [xsearch $r query -ns jabber:iq:search -get node]
    set form [::tacky::forms::parse [xsearch $q x -ns jabber:x:data -get node]]
    list [lmap f [dict get $form fields] {dict get $f var}] \
        [lmap c [dict get $q children] {expr {[dict get $c tag] in {first last nick email} ? [dict get $c tag] : [continue]}}]
} -result {{FORM_TYPE name phone code} {first last nick email}}

test people-wire-search-by-each-key {a search by name, phone or code answers jid and name, never phone or code} \
    {*}$wire -body {
    lst riho@example.test name "Riho Moisaar" phone "+372 5123 4567" code 38001011234
    lst toomas@example.test name "Toomas Akkerman"
    list [rows [ask [searchXml s1 toomas@example.test/r {name riho}]]] \
        [rows [ask [searchXml s2 toomas@example.test/r {phone 37251234567}]]] \
        [rows [ask [searchXml s3 toomas@example.test/r {phone {5123 4567}}]]] \
        [rows [ask [searchXml s4 toomas@example.test/r {code 38001011234}]]] \
        [rows [ask [searchXml s5 toomas@example.test/r {code 1}]]]
} -result {{{jid name} {{jid riho@example.test name {Riho Moisaar}}}} {{jid name} {{jid riho@example.test name {Riho Moisaar}}}} {{jid name} {{jid riho@example.test name {Riho Moisaar}}}} {{jid name} {{jid riho@example.test name {Riho Moisaar}}}} {{jid name} {}}}

test people-wire-search-from-anyone-answers-only-the-sender \
    {with -local-only 0 anyone may search, and the answer goes back to the asker with the asker's id} \
    -setup {up -local-only 0} -cleanup down -body {
    lst riho@example.test name "Riho"
    set r [ask [searchXml s9 someone@elsewhere.test/x {name riho}]]
    list [attr $r type] [attr $r id] [attr $r to] [attr $r from]
} -result [list result s9 someone@elsewhere.test/x $::D]

test people-wire-empty-search-answers-nothing {a submit with every field empty is an empty result} {*}$wire -body {
    lst riho@example.test name "Riho"
    rows [ask [searchXml e1 u@example.test/r {name {} phone {} code {}}]]
} -result {{jid name} {}}

test people-wire-legacy-search {the legacy fields search the name and answer legacy items} {*}$wire -body {
    lst riho@example.test name "Riho Moisaar"
    set r [ask "<iq type='set' id='l1' from='u@example.test/r' to='$::D'><query xmlns='jabber:iq:search'><first>Riho</first><last>moi</last></query></iq>"]
    lmap it [xsearch $r query item] {list [attr $it jid] [xsearch $it nick -get body]}
} -result {{riho@example.test {Riho Moisaar}}}

test people-wire-rate-limit {beyond -rate searches a minute a searcher is answered resource-constraint} \
    -setup {up -rate 2} -cleanup down -body {
    list [condition [ask [searchXml r1 u@example.test/a {name xy}]]] \
        [condition [ask [searchXml r2 u@example.test/b {name xy}]]] \
        [condition [ask [searchXml r3 u@example.test/c {name xy}]]] \
        [condition [ask [searchXml r4 v@example.test/c {name xy}]]] \
        [people::directory::status $::H]
} -result {result result resource-constraint result {searches 3 limited 1 listings 0 unlistings 0}}

test people-wire-listing-and-unlist {a local user lists, is found, and unlists} {*}$wire -body {
    set a [ask [listingXml li1 riho@example.test/phone "<name>Riho Moisaar</name><phone>+37251234567</phone><code>38001011234</code><phone/>"]]
    set found [rows [ask [searchXml s1 u@example.test/r {code 38001011234}]]]
    set b [ask "<iq type='set' id='ul1' from='riho@example.test/phone' to='$::D'><unlist xmlns='$::NS'/></iq>"]
    set gone [rows [ask [searchXml s2 u@example.test/r {code 38001011234}]]]
    list [attr $a type] [dict get $a children] $found [attr $b type] $gone
} -result {result {} {{jid name} {{jid riho@example.test name {Riho Moisaar}}}} result {{jid name} {}}}

test people-wire-the-first-name-is-retired \
    {urn:tacky:directory:0, the namespace's first name (libtacky 1.2.x): neither advertised nor taken} \
    {*}$wire -body {
    set old urn:tacky:directory:0
    set r [ask "<iq type='get' id='d2' from='u@example.test/r' to='$::D'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"]
    set feats [lmap c [xsearch [lindex [dict get $r children] 0] feature] {attr $c var}]
    set a [ask "<iq type='set' id='lo1' from='riho@example.test/phone' to='$::D'><listing xmlns='$old'><name>Riho Moisaar</name><code>38001011234</code></listing></iq>"]
    set found [rows [ask [searchXml so1 u@example.test/r {code 38001011234}]]]
    list [expr {$old in $feats}] [expr {$::NS in $feats}] [attr $a type] $found [people::directory::status $::H]
} -result {0 1 error {{jid name} {}} {searches 1 limited 0 listings 0 unlistings 0}}

test people-wire-listing-refusals \
    {a foreign user, a listing naming someone else, a held code: forbidden, forbidden, conflict} {*}$wire -body {
    lst riho@example.test name Riho code 38001011234
    list [condition [ask [listingXml x1 eve@elsewhere.test/r "<name>Eve</name>"]]] \
        [condition [ask [listingXml x2 mallory@example.test/r "<name>Riho</name>" "jid='riho@example.test'"]]] \
        [condition [ask [listingXml x3 mallory@example.test/r "<name>Mallory</name><code>38001011234</code>"]]] \
        [condition [ask [listingXml x4 riho@example.test/r "<name>Riho</name><code>38001011234</code>" "jid='Riho@example.test'"]]] \
        [condition [ask [listingXml x5 example.test "<name>Server</name>"]]] \
        [jids [find code 38001011234]]
} -result {forbidden forbidden conflict result forbidden riho@example.test}

# -- enumeration (the audit of 2026-10-21, Medium 2) ------------------------------------

test people-wire-domain-and-global-rates \
    {beyond -domain-rate a minute every searcher of that domain is refused, others not; beyond -global-rate everyone is; a refused search counts against nothing} \
    -setup {up -local-only 0 -rate 5 -domain-rate 2 -global-rate 4} -cleanup down -body {
    set out {}
    foreach {id from} {d1 a@far.test/r d2 b@far.test/r d3 c@far.test/r d4 c@far.test/r
                       d5 u@example.test/r d6 v@other.test/r d7 w@third.test/r} {
        lappend out [condition [ask [searchXml $id $from {name riho}]]]
    }
    lappend out [dict get [people::directory::status $::H] limited]
} -result {result result resource-constraint resource-constraint result result resource-constraint 3}

test people-wire-zero-rates-are-unbounded {-domain-rate 0 and -global-rate 0 bound nothing but the searcher} \
    -setup {up -local-only 0 -rate 1 -domain-rate 0 -global-rate 0} -cleanup down -body {
    lmap {id from} {z1 a@far.test/r z2 b@far.test/r z3 c@far.test/r z4 c@far.test/x} {
        condition [ask [searchXml $id $from {name riho}]]
    }
} -result {result result result resource-constraint}

test people-wire-only-local-users-search-by-default \
    {by default a foreign searcher is refused forbidden, and a local one answered} {*}$wire -body {
    lst riho@example.test name "Riho Moisaar" phone "+372 5123 4567"
    list [condition [ask [searchXml o1 mallory@elsewhere.test/r {phone 37251234567}]]] \
        [condition [ask [searchXml o2 mallory@people.example.test/r {phone 37251234567}]]] \
        [rows [ask [searchXml o3 u@example.test/r {phone 37251234567}]]] \
        [people::directory::status $::H]
} -result {forbidden forbidden {{jid name} {{jid riho@example.test name {Riho Moisaar}}}} {searches 1 limited 0 listings 0 unlistings 0}}

test people-wire-a-name-needs-two-letters \
    {a name whose longest word is one letter is refused not-acceptable, in a form or legacy, and counts against nothing; two letters, or a short word beside a longer, is searched; -min-name changes the bound} \
    -setup {up -rate 3} -cleanup down -body {
    lst riho@example.test name "Riho Moisaar"
    set out {}
    lappend out [condition [ask [searchXml m1 u@example.test/r {name r}]]]
    lappend out [condition [ask [searchXml m2 u@example.test/r {name {r m}}]]]
    lappend out [condition [ask "<iq type='set' id='m3' from='u@example.test/r' to='$::D'><query xmlns='jabber:iq:search'><first>R</first></query></iq>"]]
    lappend out [lindex [rows [ask [searchXml m4 u@example.test/r {name ri}]]] 1 0 1]
    lappend out [lindex [rows [ask [searchXml m5 u@example.test/r {name {r moisaar}}]]] 1 0 1]
    lappend out [condition [ask [searchXml m6 u@example.test/r {name {} phone 51234567}]]]
    lappend out [condition [ask [searchXml m7 u@example.test/r {name riho}]]]
    down
    up -min-name 4
    lappend out [condition [ask [searchXml m8 u@example.test/r {name rih}]]] \
        [condition [ask [searchXml m9 u@example.test/r {name riho}]]]
} -result {not-acceptable not-acceptable not-acceptable riho@example.test riho@example.test result resource-constraint not-acceptable result}

test people-serve-refuses-bad-options {serve names its options and refuses a bad value} -setup {
    freshdb
} -body {
    list [catch {people::directory::serve h $::S -domain-rate -1} e1] \
        [catch {people::directory::serve h $::S -local-only maybe} e2] \
        [catch {people::directory::serve h $::S -min-name x} e3] \
        [string match "*unknown option -bogus*-domain-rate*" [lindex [list [catch {people::directory::serve h $::S -bogus 1} e4] $e4] 1]]
} -cleanup closedb -result {1 1 1 1}

proc commandXml {id from node args} {
    array set a {-sessionid "" -action "" -values {}}
    array set a $args
    set attrs "node='$node'"
    if {$a(-sessionid) ne ""} { append attrs " sessionid='$a(-sessionid)'" }
    if {$a(-action) ne ""} { append attrs " action='$a(-action)'" }
    set x ""
    if {[llength $a(-values)]} {
        set fields ""
        foreach {var val} $a(-values) { append fields "<field var='$var'><value>$val</value></field>" }
        set x "<x xmlns='jabber:x:data' type='submit'>$fields</x>"
    }
    return "<iq type='set' id='$id' from='$from' to='$::D'><command xmlns='$::NS_COMMANDS' $attrs>$x</command></iq>"
}

test people-wire-adhoc-list-and-unlist \
    {the commands list (a form with the current values, then listed) and unlist} {*}$wire -body {
    lst riho@example.test name "Riho"
    set r [ask [commandXml c1 riho@example.test/r list]]
    set cmd [xsearch $r command -ns $::NS_COMMANDS -get node]
    set sid [attr $cmd sessionid]
    set form [::tacky::forms::parse [xsearch $cmd x -ns jabber:x:data -get node]]
    set shown [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f value]}]
    set r2 [ask [commandXml c2 riho@example.test/r list -sessionid $sid -action complete \
        -values {name {Riho Moisaar} phone {5123 4567} code 38001011234}]]
    set done [attr [xsearch $r2 command -ns $::NS_COMMANDS -get node] status]
    set found [jids [find phone +37251234567]]
    set r3 [ask [commandXml c3 riho@example.test/r unlist]]
    list $shown $done $found [attr [xsearch $r3 command -ns $::NS_COMMANDS -get node] status] \
        [people::directory::entry $::S riho@example.test]
} -result {{{name Riho} {phone {}} {code {}}} completed riho@example.test completed {}}

test people-wire-adhoc-list-shows-the-phone-without-a-plus \
    {the list command's form shows a phone listed as "+372 5123 4567" as 37251234567, and one listed through it with "+" is kept so} \
    {*}$wire -body {
    lst riho@example.test name "Riho Moisaar" phone "+372 5123 4567"
    set r [ask [commandXml c1 riho@example.test/r list]]
    set cmd [xsearch $r command -ns $::NS_COMMANDS -get node]
    set form [::tacky::forms::parse [xsearch $cmd x -ns jabber:x:data -get node]]
    set shown [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f value]}]
    set r2 [ask [commandXml c2 mari@example.test/r list]]
    set sid [attr [xsearch $r2 command -ns $::NS_COMMANDS -get node] sessionid]
    ask [commandXml c3 mari@example.test/r list -sessionid $sid -action complete \
        -values {name Mari phone {+372 5555 1111}}]
    list $shown [dict get [people::directory::entry $::S mari@example.test] phone] \
        [jids [find phone +37255551111]]
} -result {{{name {{Riho Moisaar}}} {phone 37251234567} {code {}}} 37255551111 mari@example.test}

test people-wire-adhoc-is-for-local-users {a foreign user is refused the commands} {*}$wire -body {
    condition [ask [commandXml c1 eve@elsewhere.test/r list]]
} -result forbidden

test people-wire-adhoc-conflict-is-an-error {a held code through the command is the conflict error} {*}$wire -body {
    lst riho@example.test name Riho code 38001011234
    set r [ask [commandXml c1 mallory@example.test/r list]]
    set sid [attr [xsearch $r command -ns $::NS_COMMANDS -get node] sessionid]
    condition [ask [commandXml c2 mallory@example.test/r list -sessionid $sid -action complete \
        -values {name Mallory code 38001011234}]]
} -result conflict

test people-wire-listings-count-against-the-search-rates \
    {a listing, by iq or by the list command, is charged to the searcher's buckets: walking the code space by conflict answers stops at -rate a minute, and a search after it is refused too (the audit of 2026-10-26 #15)} \
    -setup {up -rate 3} -cleanup down -body {
    lst riho@example.test name Riho code 38001011234
    set out {}
    foreach {id code} {w1 38001011230 w2 38001011234} {
        lappend out [condition [ask [listingXml $id mallory@example.test/r "<name>M</name><code>$code</code>"]]]
    }
    set r [ask [commandXml c1 mallory@example.test/r list]]
    set sid [attr [xsearch $r command -ns $::NS_COMMANDS -get node] sessionid]
    lappend out [condition [ask [commandXml c2 mallory@example.test/r list -sessionid $sid \
        -action complete -values {name M code 38001011235}]]]
    lappend out [condition [ask [listingXml w3 mallory@example.test/r "<name>M</name><code>38001011234</code>"]]]
    lappend out [condition [ask [searchXml s1 mallory@example.test/r {code 38001011234}]]]
    lappend out [condition [ask [listingXml w4 eve@example.test/r "<name>Eve</name>"]]]
    lappend out [dict get [people::directory::status $::H] limited]
} -result {result conflict result resource-constraint resource-constraint result 2}

test people-wire-registry-only-phone-and-code \
    {under -self-phone 0 -self-code 0 the list command asks for the name only, and a listing iq with a phone is not-allowed} \
    -setup {up -self-phone 0 -self-code 0} -cleanup down -body {
    set r [ask [commandXml c1 riho@example.test/r list]]
    set form [::tacky::forms::parse [xsearch $r command x -ns jabber:x:data -get node]]
    list [lmap f [dict get $form fields] {dict get $f var}] \
        [condition [ask [listingXml p1 eve@example.test/r "<name>Eve</name><phone>55555555</phone>"]]] \
        [condition [ask [listingXml p2 eve@example.test/r "<name>Eve</name><code>49001011234</code>"]]] \
        [condition [ask [listingXml p3 eve@example.test/r "<name>Eve</name>"]]]
} -result {name not-allowed not-allowed result}

test people-wire-logs-no-query {the log holds counts, never what was searched or listed} {*}$wire -body {
    ask [listingXml li1 riho@example.test/r "<name>Riho Moisaar</name><code>38001011234</code>"]
    ask [searchXml s1 u@example.test/r {name moisaar code 38001011234}]
    set ::settled 0; after 200 {set ::settled 1}; vwait ::settled
    set texts [lmap ev $::events {expr {[dict get $ev type] eq "log" ? [dict get $ev text] : [continue]}}]
    list [lsearch -all -inline -regexp $texts {(?i)moisaar|38001011234}] \
        [lsearch -inline -glob $texts {*answered 1 rows*}]
} -result {{} {directory: a search answered 1 rows}}

# -- the listing as XEP-0077 registration -----------------------------------------------

set ::NS_REG jabber:iq:register
proc regGet {id from} {
    return "<iq type='get' id='$id' from='$from' to='$::D'><query xmlns='$::NS_REG'/></iq>"
}
proc regSet {id from fields {formType jabber:iq:register}} {
    set f ""
    if {$formType ne ""} { append f "<field var='FORM_TYPE' type='hidden'><value>$formType</value></field>" }
    foreach {var val} $fields { append f "<field var='$var'><value>$val</value></field>" }
    return "<iq type='set' id='$id' from='$from' to='$::D'><query xmlns='$::NS_REG'><x xmlns='jabber:x:data' type='submit'>$f</x></query></iq>"
}
proc regRemove {id from {extra ""}} {
    return "<iq type='set' id='$id' from='$from' to='$::D'><query xmlns='$::NS_REG'><remove/>$extra</query></iq>"
}
# {registered 0|1 fields {{var value} ..}} of a registration get's answer.
proc regForm {r} {
    set q [xsearch $r query -ns $::NS_REG -get node]
    set form [::tacky::forms::parse [xsearch $q x -ns jabber:x:data -get node]]
    list [expr {[xsearch $q registered -get node] ne ""}] \
        [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f value]}]
}

test people-wire-disco-advertises-registration \
    {disco#info has jabber:iq:register beside the deprecated listing namespace} {*}$wire -body {
    set r [ask "<iq type='get' id='d3' from='u@example.test/r' to='$::D'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"]
    set feats [lmap c [xsearch [lindex [dict get $r children] 0] feature] {attr $c var}]
    list [expr {$::NS_REG in $feats}] [expr {$::NS in $feats}]
} -result {1 1}

test people-wire-register-form-shows-the-entry \
    {a registration get answers the form (FORM_TYPE jabber:iq:register, name, phone, code), empty and without <registered/> before a listing, prefilled with <registered/> after} \
    {*}$wire -body {
    set before [regForm [ask [regGet g1 riho@example.test/r]]]
    lst riho@example.test name "Riho Moisaar" phone "+372 5123 4567" code 38001011234
    set after [regForm [ask [regGet g2 riho@example.test/r]]]
    list $before $after
} -result {{0 {{FORM_TYPE jabber:iq:register} {name {}} {phone {}} {code {}}}} {1 {{FORM_TYPE jabber:iq:register} {name {{Riho Moisaar}}} {phone 37251234567} {code 38001011234}}}}

test people-wire-register-keeps-a-phone-without-a-plus \
    {a registration with "+372 5123 4567" is kept as 37251234567, shown so in the form, found with or without "+"} \
    {*}$wire -body {
    ask [regSet p1 riho@example.test/r {name {Riho Moisaar} phone {+372 5123 4567}}]
    list [dict get [people::directory::entry $::S riho@example.test] phone] \
        [regForm [ask [regGet p2 riho@example.test/r]]] \
        [jids [find phone +37251234567]] [rows [ask [searchXml p3 u@example.test/r {phone {+372 5123 4567}}]]]
} -result {37251234567 {1 {{FORM_TYPE jabber:iq:register} {name {{Riho Moisaar}}} {phone 37251234567} {code {}}}} riho@example.test {{jid name} {{jid riho@example.test name {Riho Moisaar}}}}}

test people-wire-register-lists-replaces-and-removes \
    {a submitted registration form lists the sender, a second replaces it whole (a field left out is not listed), and <remove/> unlists} \
    {*}$wire -body {
    set a [ask [regSet r1 riho@example.test/phone {name {Riho Moisaar} phone {5123 4567} code 38001011234}]]
    set first [list [jids [find phone +37251234567]] [jids [find code 38001011234]]]
    set b [ask [regSet r2 riho@example.test/phone {name {Riho M} code {}}]]
    set e [people::directory::entry $::S riho@example.test]
    set second [list [dict get $e name] [dict get $e phone] [dict get $e code]]
    set c [ask [regRemove r3 riho@example.test/phone]]
    set d [ask [regRemove r4 riho@example.test/phone]]
    list [attr $a type] [dict get $a children] $first [attr $b type] $second [attr $c type] \
        [people::directory::entry $::S riho@example.test] [attr $d type] [people::directory::status $::H]
} -result {result {} {riho@example.test riho@example.test} result {{Riho M} {} {}} result {} result {searches 0 limited 0 listings 2 unlistings 2}}

test people-wire-register-refusals \
    {a foreign user is forbidden (get and set), a held code is conflict, nothing to list or no phone number is not-acceptable, a registry entry's removal not-allowed} \
    {*}$wire -body {
    lst riho@example.test name Riho code 38001011234
    importText "jid,name,phone,code\nreg@example.test,Reg Istry,,49001011234\n"
    list [condition [ask [regGet f1 eve@elsewhere.test/r]]] \
        [condition [ask [regSet f2 eve@elsewhere.test/r {name Eve}]]] \
        [condition [ask [regSet f3 mallory@example.test/r {name Mallory code 38001011234}]]] \
        [condition [ask [regSet f4 mallory@example.test/r {name {} phone { }}]]] \
        [condition [ask [regSet f5 mallory@example.test/r {name Mallory phone abc}]]] \
        [condition [ask [regRemove f6 reg@example.test/r]]] \
        [condition [ask [regSet f7 example.test {name Server}]]] \
        [jids [find code 38001011234]] [jids [find name mallory]]
} -result {forbidden forbidden conflict not-acceptable not-acceptable not-allowed forbidden riho@example.test {}}

test people-wire-register-malformed-is-bad-request \
    {<remove/> beside anything else, a set without a submitted form and a form of another FORM_TYPE are bad-request, and nothing changes} \
    {*}$wire -body {
    lst riho@example.test name Riho
    list [condition [ask [regRemove m1 riho@example.test/r "<name>Riho</name>"]]] \
        [condition [ask "<iq type='set' id='m2' from='riho@example.test/r' to='$::D'><query xmlns='$::NS_REG'><name>Riho</name></query></iq>"]] \
        [condition [ask [regSet m3 riho@example.test/r {name Other} jabber:iq:search]]] \
        [condition [ask [regSet m4 riho@example.test/r {name Other} ""]]] \
        [dict get [people::directory::entry $::S riho@example.test] name]
} -result {bad-request bad-request bad-request result Other}

test people-wire-register-registry-only-phone-and-code \
    {under -self-phone 0 -self-code 0 the registration form asks for the name only, and a submit with a phone or code is not-allowed} \
    -setup {up -self-phone 0 -self-code 0} -cleanup down -body {
    list [regForm [ask [regGet p0 eve@example.test/r]]] \
        [condition [ask [regSet p1 eve@example.test/r {name Eve phone 55555555}]]] \
        [condition [ask [regSet p2 eve@example.test/r {name Eve code 49001011234}]]] \
        [condition [ask [regSet p3 eve@example.test/r {name Eve}]]]
} -result {{0 {{FORM_TYPE jabber:iq:register} {name {}}}} not-allowed not-allowed result}

test people-wire-registrations-count-against-the-search-rates \
    {a registration submit is charged to the searcher's buckets like a listing: beyond -rate a minute it is resource-constraint} \
    -setup {up -rate 2} -cleanup down -body {
    list [condition [ask [regSet w1 mallory@example.test/r {name M code 1}]]] \
        [condition [ask [regSet w2 mallory@example.test/r {name M code 2}]]] \
        [condition [ask [regSet w3 mallory@example.test/r {name M code 3}]]] \
        [dict get [people::directory::status $::H] limited]
} -result {result result resource-constraint 1}
