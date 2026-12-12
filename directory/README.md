# directory: the people directory, people.<domain>

A server-side XEP-0114 component on libtacky's public component API
(`tacky::xmpp::component`) that finds a person's address by name, phone
number or personal code. People list themselves (opt-in); an admin may
import a registry. Until libtacky 1.3 it was libtacky's
`tacky::xmpp::directory` (`tackyd directory`); here it is the package
`people::directory` and the program `people-directory`: component/
appended to a copy of libtacky's `dist/tackyd` (Dockerfile).
component/directory.tcl's header is the package's command contract,
docs/directory-0.md the protocol; this file is the wire in short and the
operations.

## Files

| file | holds |
|---|---|
| component/main.tcl | the program: `run`, `import`, `broker` |
| component/directory.tcl | the package, its contract, run and import (`main`) and the log |
| component/store.tcl | the SQLite file: open, phone normalisation, search, listing, unlist, the CSV import |
| component/service.tcl | the component side: disco, the XEP-0055 search, the listing (XEP-0077, and the deprecated directory/0 iq), the ad-hoc commands, who may search, the rate limits and the counts |
| component/broker.tcl | `people::broker`, the personal-code lookup through the broker (below) |
| component/pkgIndex.tcl | the two packages, for main.tcl and the suites |
| docs/directory-0.md | the protocol |
| tests/ | the unit suites (`make directory-test`); tests/integration the rig suite |
| Dockerfile | the image: libtacky's tackyd at LIBTACKY_REF with component/ appended |

## On the wire

The service is `people.<domain>`. disco#info: identity `directory`/`user`
named "People" (`-name`), features `jabber:iq:search`, `jabber:x:data`,
`jabber:iq:register`, `https://ns.another.im/directory/0` (deprecated) and
`http://jabber.org/protocol/commands`.
The namespace's first name, `urn:tacky:directory:0` (libtacky 1.2.x), is
retired: neither advertised nor taken.

Search (XEP-0055). `<query xmlns='jabber:iq:search'/>` in an iq get
answers the form: FORM_TYPE `jabber:iq:search`, fields `name`, `phone`
and `code` (text-single), and the legacy `first`/`last`/`nick`/`email`.
A submitted form:

    <iq type='set' to='people.example.com' id='s1'>
      <query xmlns='jabber:iq:search'>
        <x xmlns='jabber:x:data' type='submit'>
          <field var='FORM_TYPE'><value>jabber:iq:search</value></field>
          <field var='name'><value>riho</value></field>
          <field var='phone'><value>+372 5123 4567</value></field>
          <field var='code'><value>38001011234</value></field>
        </x>
      </query>
    </iq>

- `name`: each word of the query starts a word of the listed name, case
  aside (`riho`, `Moi`, `riho moi` all find "Riho Moisaar"). The legacy
  fields and elements are searched as a name. The query's longest word
  must have at least 2 letters (`-min-name`), else the answer is
  `not-acceptable`: one letter would page through the directory.
- `phone`: exact after normalisation: digits only, kept and matched
  without `+`; a leading `+` (or `00`) marks the number international;
  a number with neither is taken in the service's country code
  (`-country-code`), one trunk `0` dropped, so `+372 5123 4567`,
  `37251234567` and `5123 4567` (with 372) are one entry.
- `code`: exact.
- Every field given must hold. All fields empty answers no rows (never a
  dump). At most 30 rows, sorted by name.

The answer is a result form whose reported fields are `jid` (jid-single)
and `name`, one `<item/>` per row; phone and code are never in a result.
A legacy search (no data form) is answered with legacy `<item jid=''>`
elements carrying `<nick/>`.

Who may search, and how often. By default only a user of the server's
own domain may search (`-local-only 1`); anyone else is answered
`forbidden`. A phone or personal-code search is an oracle over a small,
structured space (a national number range, a birth date and a serial), so
searches are bounded per minute three ways: 30 per searcher's bare JID
(`-rate`), 90 per searcher's domain (`-domain-rate`) and 300 in all
(`-global-rate`); beyond any of them the answer is `resource-constraint`,
and a refused search counts against nothing. A listing (iq or the `list`
command) is charged to the same three bounds, since its `conflict` answer
says whether a code is taken. `-domain-rate 0` and
`-global-rate 0` lift those two bounds. A server with many users raises
`-domain-rate` (its own users share one domain) and `-global-rate`;
`-local-only 0` opens the directory to every federated server, whose
domains are then bounded by `-domain-rate` alone.

Listing, by the person themself, is XEP-0077 registration with the
service, as with a gateway. A get answers the form (FORM_TYPE
`jabber:iq:register`, text-single `name`, `phone` and `code`; `phone` or
`code` left out under `-self-phone 0` or `-self-code 0`), with
`<registered/>` and the current values once listed. A set with the
submitted form lists; `<remove/>` unlists:

    <iq type='set' to='people.example.com' id='l1'>
      <query xmlns='jabber:iq:register'>
        <x xmlns='jabber:x:data' type='submit'>
          <field var='FORM_TYPE'><value>jabber:iq:register</value></field>
          <field var='name'><value>Riho Moisaar</value></field>
          <field var='phone'><value>+37251234567</value></field>
          <field var='code'><value>38001011234</value></field>
        </x>
      </query>
    </iq>

    <iq type='set' to='people.example.com' id='u1'>
      <query xmlns='jabber:iq:register'><remove/></query>
    </iq>

The same two through the deprecated `https://ns.another.im/directory/0`,
kept for one release for libtacky 1.3.10 and older:
`<listing xmlns='https://ns.another.im/directory/0'>` with `<name/>`,
`<phone/>` and `<code/>` children, and an empty `<unlist/>`.

The identity is the `from` the server stamps: only a local user of the
server's domain (the component's domain minus its first label) may list,
and only themself (a directory/0 `jid` attribute naming anyone else is
`forbidden`). A field left out or empty is not listed; a listing replaces
the last. Both answer an empty result. Refusals: `bad-request` (nothing to
list, a phone that is no number, a name over 200 characters, a code with
spaces or over 64; by XEP-0077 these are `not-acceptable`, and
`bad-request` is a set with no submitted form, a form of another
FORM_TYPE, or `<remove/>` beside anything else), `conflict` (another JID holds the personal code: the first
keeps it; or the registry gave the phone number to another JID),
`not-allowed` (a registry field changed, a registry entry unlisted, or a
phone or code of one's own where the service takes them from the
registry only). Unlisting what is not listed is no error.

A self-listed phone number or personal code is a claim nobody checked:
the service does not verify that the number or the code is the person's.
A search by phone can find whoever typed that number, and a free code is
whoever's lists it first, until a registry import gives it to its JID. A
phone or code the registry gave is refused to everyone else, and the
import takes a registry phone from every row that listed it as its own.
A deployment with a registry can take both from the import only:
`-self-phone 0` and `-self-code 0` refuse a phone or code in a listing
(`not-allowed`) unless it is the one the registry gave that person, and
the `list` command then asks for neither.

The same two operations as XEP-0050 commands on the service: `list` (one
stage: a form with `name`, `phone` and `code`, prefilled with the current
entry; `phone` or `code` left out under `-self-phone 0` or `-self-code
0`) and `unlist`, offered to local users only.

## The store

One SQLite file (`-db`, default `people.db`), WAL mode, one table:

    people(jid PRIMARY KEY, name, name_folded, phone_normalised, code UNIQUE,
           provisioned, phone_provisioned, listed_at)

The data is kept unencrypted at rest: names, normalised phone numbers and
personal codes in plain SQLite. Protect the file as the server's own data.
Nothing of a query is logged: the log says that a search answered N rows,
and `status` counts searches, rate refusals, listings and unlistings.

## The registry import

    people-directory import FILE.csv|- ?-db people.db? ?-country-code 372?

The CSV is `jid,name,phone,code` (RFC 4180 quoting; a first line starting
`jid` is a header). Rows are written in one transaction as *provisioned*:
the person cannot change or remove their name and code, nor a phone the
registry gave; with no phone in the registry they can add their own
(unless `-self-phone 0`). A code a self-listed JID held goes to the
registry's JID, and a phone the registry gives is taken from every row
that listed it as its own. Any bad line (not
four fields, no bare JID, a bad phone or code, a code twice, a code
another provisioned row holds) fails the whole import, every bad line
named, nothing written. The import may run while the service serves the
same file.

## Running

    people-directory run -domain people.example.com -secret S \
        ?-host 127.0.0.1? ?-port 5347? ?-db people.db? ?-country-code 372? \
        ?-rate 30? ?-domain-rate 90? ?-global-rate 300? ?-local-only 1? \
        ?-min-name 2? ?-self-phone 1? ?-self-code 1? ?-name People? \
        ?-log info?

The environment gives the same: `DIRECTORY_DOMAIN`, `COMPONENT_SECRET`,
`DIRECTORY_HOST`, `DIRECTORY_PORT`, `DIRECTORY_DB`,
`DIRECTORY_COUNTRY_CODE`, `DIRECTORY_LOCAL_ONLY`, `DIRECTORY_SELF_PHONE`,
`DIRECTORY_SELF_CODE`. The server declares the component on its
component listener with that secret and lists it in its disco#items.

## The personal-code lookup

`people-directory broker` is another component, beside or instead of the
directory: XEP-0055 with one field, `isikukood`, answered by asking the
deployment's broker, which holds the key that turns a code into a
localpart (`GET BROKER/internal/v1/lookup?personal_code=CODE` with
`Authorization: Bearer TOKEN`; 200 `{"jid": ...}` is one row, 404 none).
Nothing is stored. Until libtacky 1.3 it was the backend's `-directory`
role; component/broker.tcl's header has the wire and the errors.

    people-directory broker -domain code.example.com ?-secret-file PATH? \
        ?-host 127.0.0.1? ?-port 5347? ?-broker URL? ?-token-file PATH? \
        ?-name N? ?-rate 10? ?-domain-rate 30? ?-global-rate 100? ?-log info?

The secret and the token never go on the command line: a file each, or
`COMPONENT_SECRET` and `BROKER_TOKEN`, read once and removed from the
environment. `BROKER_DOMAIN`, `BROKER_HOST`, `BROKER_PORT` and
`BROKER_URL` give the rest. The broker is http only on this machine,
https anywhere else (libtacky's tacky::http).

## Tests

`make directory-test` runs tests/test_*.tcl in libtacky's build image
against a built libtacky checkout (`LIBTACKY=...`, by default
`../libtacky`): tacky::xmpp::component, libtacky's extensions and
fakepeer from its tests/client. tests/integration/test_people_directory.tcl
drives the directory through a real server on libtacky's rigs (its header
says how).
