# People directory listing (`https://ns.another.im/directory/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/directory/0` (disco feature; `<listing/>` and `<unlist/>` iq payloads) |
| **Status** | Deprecated: superseded by XEP-0077 registration with the directory (§3.2), which the service answers beside it; this namespace's iqs and feature stay answered for one release, for libtacky 1.3.10 and older (service: `people::directory`, this repository's `directory/component/`; client: libtacky's `search listing`, `search unlist`, which speak XEP-0077 since 1.3.11 to a service that advertises it) |
| **Since** | libtacky v1.1.0-beta1; the service lives here since libtacky 1.3.0, which keeps only the client side |
| **Code** | `directory/component/service.tcl`, `store.tcl`, `directory.tcl` (this repository); libtacky's `tacky/xmpp/modules/search.tcl` (the client) |
| **Disco feature** | `jabber:iq:register` and the deprecated `https://ns.another.im/directory/0`, advertised by the directory service (`service.tcl:serve`), not by clients; the first name `urn:tacky:directory:0` (libtacky 1.2.x) is retired |
| **Depends on** | XEP-0030, XEP-0004, XEP-0050 (the same operations as commands), XEP-0055 (the search), XEP-0077 (the listing), XEP-0114 (the service runs as a component) |

The service's operations, options and store are described in
[../README.md](../README.md); this document is the protocol between a client
and such a service, and its single source of truth (libtacky's
docs/protocol/directory-0.md keeps only the client's two iqs and points
here).

## 1. Purpose and requirements

XEP-0055 lets a client search a directory, but says nothing about how a
person gets into one. A *people directory* finds an address by a person's
name, phone number or personal code, over entries people made themselves
(opt-in) or an administrator imported from a registry. This document is
the listing half: an account lists itself, replaces its entry and removes
it, with one iq each. The listing is XEP-0077 addressed to the service (as
one registers with a gateway), so any client with a "register with a
service" screen can list a user; the namespace's own `<listing/>` and
`<unlist/>` (§3.3, §3.4) are deprecated. The search itself is plain
XEP-0055.

Requirements: only the account itself may list or unlist itself, and only
on its own server's directory; phone numbers and codes are never returned by
a search; a registry's entries cannot be changed by the person.

## 2. Version history

- `:0` (v1.1.0-beta1): the only version. Deprecated in favour of XEP-0077
  (§3.2), answered beside it for one release.

Unrelated to this namespace: the personal-code lookup
(`component/broker.tcl`, `people-directory broker`; until libtacky 1.3 the
backend's `-directory` role) speaks plain XEP-0055 with one field,
`isikukood`, relayed to an HTTP broker, and has no listing (README,
"The personal-code lookup").

## 3. Wire format

### 3.1 Discovery

The service (usually `people.<domain>`, listed in the server's disco#items)
answers disco#info with identity `directory`/`user` (named by `-name`,
default "People") and the features `jabber:iq:search`, `jabber:x:data`,
`jabber:iq:register`, `https://ns.another.im/directory/0` and
`http://jabber.org/protocol/commands` (`service.tcl:serve`). A client knows
it may list itself on a directory whose disco#info has `jabber:iq:register`
(or, deprecated, `https://ns.another.im/directory/0`). A client must not
take `jabber:iq:register` on its own server's domain for a directory: a
`<remove/>` there cancels the account (libtacky's `search listing` never
registers with its own server, nor with a JID that has a localpart or
resource).

### 3.2 Listing by XEP-0077

A get answers the form:

```xml
<iq type='get' to='people.example.org' id='g1'>
  <query xmlns='jabber:iq:register'/>
</iq>
```

```xml
<iq type='result' from='people.example.org' to='riho@example.org/a1' id='g1'>
  <query xmlns='jabber:iq:register'>
    <registered/>
    <instructions>What others may find you by. A field left empty is not listed.</instructions>
    <x xmlns='jabber:x:data' type='form'>
      <title>List me in People</title>
      <instructions>What others may find you by. A field left empty is not listed.</instructions>
      <field var='FORM_TYPE' type='hidden'><value>jabber:iq:register</value></field>
      <field var='name' type='text-single' label='Name'><value>Riho Moisaar</value></field>
      <field var='phone' type='text-single' label='Phone number'><value>37251234567</value></field>
      <field var='code' type='text-single' label='Personal code'/>
    </x>
  </query>
</iq>
```

`<registered/>` and the values are there when the sender is listed (the
phone as kept, normalised: digits, no `+`); the `phone` or `code` field
is left out under `-self-phone 0` or `-self-code 0`
(`service.tcl:OnRegisterForm`). A set with the submitted form lists:

```xml
<iq type='set' to='people.example.org' id='l1'>
  <query xmlns='jabber:iq:register'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE' type='hidden'><value>jabber:iq:register</value></field>
      <field var='name'><value>Riho Moisaar</value></field>
      <field var='phone'><value>+372 5123 4567</value></field>
      <field var='code'><value>38001011234</value></field>
    </x>
  </query>
</iq>
```

The service reads the `name`, `phone` and `code` fields with non-blank
values and ignores any other; FORM_TYPE may be left out, any other
FORM_TYPE is refused. A submit replaces the entry whole, as §3.3's listing
does (`service.tcl:OnRegister`). `<remove/>`, alone in the query, unlists:

```xml
<iq type='set' to='people.example.org' id='u1'>
  <query xmlns='jabber:iq:register'><remove/></query>
</iq>
```

Both are answered by an empty result; unlisting what is not listed is no
error.

### 3.3 Listing (deprecated)

```xml
<iq type='set' to='people.example.org' id='l1'>
  <listing xmlns='https://ns.another.im/directory/0'>
    <name>Riho Moisaar</name>
    <phone>+372 5123 4567</phone>
    <code>38001011234</code>
  </listing>
</iq>
```

```xml
<iq type='result' from='people.example.org' to='riho@example.org/a1' id='l1'/>
```

The client sends only the children whose value is not empty after trimming
(`search.tcl:listing`). The service reads `name`, `phone` and `code`
children with non-blank text and ignores any other child
(`service.tcl:OnListing`). A listing replaces the last one whole: a field
left out is not listed any more.

### 3.4 Unlisting (deprecated)

```xml
<iq type='set' to='people.example.org' id='u1'>
  <unlist xmlns='https://ns.another.im/directory/0'/>
</iq>
```

Answered by an empty result; unlisting what is not listed is no error
(`store.tcl:unlist`).

### 3.5 Errors

| condition | when (`store.tcl:listing`, `service.tcl:OnRegister`, `OnRegisterForm`, `OnListing`) |
|---|---|
| `forbidden` | the sender is not a user of the service's server domain (a registration get too); or a directory/0 element carries a `jid` attribute naming another bare JID |
| `bad-request` | directory/0: nothing to list; a name over 200 characters or with control characters; a phone that is no number (after normalisation: 7 to 15 digits); a code with white space or control characters, or over 64 characters; a payload element other than `listing`/`unlist`. XEP-0077: a set with no submitted form, a form whose FORM_TYPE is not `jabber:iq:register`, `<remove/>` beside anything else |
| `not-acceptable` | XEP-0077: what directory/0 answers `bad-request` for a value (nothing to list, a bad name, phone or code), as XEP-0077 3.1 answers registration data the service does not take |
| `resource-constraint` | a listing beyond the search rates (§7) |
| `conflict` | another JID holds the personal code (the first lister keeps it); the registry gave the phone number to another JID |
| `not-allowed` | changing a name, code or registry-given phone of a registry entry; unlisting a registry entry; a phone or code of one's own where the service takes them from the registry only (`-self-phone 0`, `-self-code 0`) |

Each refusal carries a `<text/>` the client hands to the user
(`search.tcl:OnListed`).

### 3.6 Search (XEP-0055, for reference)

A get answers a form with FORM_TYPE `jabber:iq:search` and text-single
fields `name`, `phone`, `code`, plus the legacy `<first/>`, `<last/>`,
`<nick/>`, `<email/>` (`service.tcl:OnForm`). A result form reports only
`jid` (jid-single) and `name`, at most 30 rows sorted by name; a legacy
search gets `<item jid=''><nick/></item>` (`service.tcl:OnSearch`).

## 4. Node and configuration

Not applicable: no PEP or pubsub node. The service keeps its entries in its
own SQLite file (README, "The store").

## 5. Processing

### 5.1 Service

- The lister is the stanza's `from` as the server stamped it, reduced to the
  bare JID; it must have a localpart and the server's domain
  (`service.tcl:Lister`, `Local`).
- Values are normalised before they are kept and matched
  (`store.tcl:phone`, `Name`, `Code`): a phone is kept as digits alone, no `+`
  (spaces, dots, hyphens, brackets, slashes dropped); a leading `+` or `00`
  marks it international and is dropped; without one, a number starting
  with the service's country code and long enough is international, any other is national (one trunk
  `0` dropped, the country code put in front). Names collapse white space;
  the search form folds case and splits words on white space and hyphens.
- A registry (provisioned) entry: name and code stay the registry's; a phone
  the registry gave stays too, else the person may set or clear their own.
- The ad-hoc commands `list` (one stage, a form prefilled with the current
  entry) and `unlist` do the same as the iqs, offered only to the
  server's own users (`service.tcl:CmdList`, `CmdUnlist`, `Allow`).

### 5.2 Client

`search listing -service J ?-name? ?-phone? ?-code?` and
`search unlist -service J` (`search.tcl:listing`, `unlist`): since libtacky
1.3.11 XEP-0077 (a submitted form; `<remove/>`) when the service's
disco#info has `jabber:iq:register`, else the deprecated iqs; the answer
is `{}`; a refusal reaches `-onerror` with the service's text.

## 6. Business rules

- Opt-in: nobody is in the directory until they list themselves or the
  registry is imported.
- Searches are bounded per minute per searcher (30), per searcher's domain
  (90) and in all (300); beyond, `resource-constraint`. By default only the
  server's own users may search (`-local-only 1`). A name's longest word must
  have 2 letters at least (`not-acceptable`). An empty search answers no
  rows (`service.tcl:Allowed`, `OnSearch`).
- A personal code is unique: the first JID to list it holds it until a
  registry import gives it to its JID.

## 7. Security considerations

- A self-listed phone number or code is a claim nobody checked: the service
  does not verify that it is the person's. A search by phone finds whoever
  typed that number. Deployments that need verified values import a registry
  and run with `-self-phone 0 -self-code 0`.
- Phone and code searches are an oracle over a small, structured space; the
  three rate limits bound enumeration, and a result never contains a phone
  or a code. A listing is an oracle too (`conflict` tells a code or a
  registry phone held by another JID from a free one), so since 1.1.5 every
  listing, by iq or by the `list` command, is charged to the same three
  limits and answered `resource-constraint` beyond them; so is an XEP-0077
  submit.
- The listing is not end-to-end protected: the server and the service see it.
  The service stores names, normalised phones and codes in clear; nothing of
  a query is logged, only counts.
- Identity rests on the server's `from` stamping; the service accepts no
  `jid` attribute naming anyone else.

## 8. Interoperability

Any XEP-0055 client can search the service (data form or legacy fields).
Any XEP-0077 client that registers with services (Gajim, Psi) can list
itself through registration; a client with neither can still list itself
through the XEP-0050 `list` and `unlist` commands. Other directories
(ejabberd's vjud, Prosody's mod_vjud) advertise neither
`jabber:iq:register` nor `https://ns.another.im/directory/0`; `search
listing` does not check them itself, so a host offers it only for a
service whose disco#info (`search services`) names one.
