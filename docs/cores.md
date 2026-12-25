# Cores and components: what stands alone, what needs what

A deployment is built from **core servers**, each keeping accounts or data
of its own, and **components**, each of which joins two of them or adds
something to one. This page says which goes with which. It is the plan the
parts are built to, not a list of what has run: how far each server has
run with each part is in the README, "Tested", and nowhere
else.

For adding a part or a server to the frame, see
[components.md](components.md).

## Core servers

**Today every deployment has an XMPP server**: `make env` refuses
`PROTOCOLS` without it. Mail alone and Matrix alone are plans.

| core | what it is here | its clients | alone |
|---|---|---|---|
| **XMPP** | ejabberd, Prosody or Openfire (`SERVER`), with our modules or without | any XMPP client; another.im's apps | yes: this repository's first purpose |
| **mail** | Postfix and Dovecot, the image `mailhost` of [deltagram](https://dev.another.im/another-im/deltagram) 0.2: mail in (25), sending (465), IMAP (993), a quota per mailbox, web mail as a second image | any mail program; the Delta Chat app | planned, and then **experimental**: accounts in a password file, DKIM by the gateway's engine run as a signer only |
| **Matrix** | a Matrix homeserver of the operator's choice | any Matrix client | planned: nothing of ours is in it, none is chosen or tested |

Accounts when cores stand together:

- **XMPP + mail**: one account and one password. The mail server keeps no
  password: it asks the XMPP server at each sign-in. `ann@example.org` is
  the JID and the mail address.
- **XMPP + Matrix**, **mail + Matrix**: separate accounts. Nothing of ours
  joins their sign-ins.

## Components

| component | joins | needs | optional with it |
|---|---|---|---|
| [apushd](https://dev.another.im/another-im/apushd) | XMPP → the phones' push services | XMPP | |
| [MUX](https://dev.another.im/another-im/mux) (group rooms) | adds rooms to XMPP | XMPP | guests |
| [tackygram](https://dev.another.im/another-im/tackygram) | XMPP ↔ Telegram | XMPP | privileges (XEP-0356) |
| [deltagram](https://dev.another.im/another-im/deltagram) 0.0.6 and 0.1 | XMPP ↔ Delta Chat, over mail it sends and takes itself: no mail core, no mailbox | XMPP | privileges |
| deltagram 0.2 | XMPP ↔ mail: Delta Chat contacts as chats, ordinary mail as messages | XMPP **and** the mail core, in one pod with it | privileges; web mail |
| [matrigram](https://dev.another.im/another-im/matrigram) | XMPP ↔ Matrix | XMPP | |
| web mail (Roundcube) | a browser → the mail core | mail | |

Every gateway is a plain XEP-0114 component of the XMPP server and off
until the operator turns it on. deltagram is a transport **to XMPP only**:
it adds nothing to a mail server that has no XMPP beside it. Neither
deltagram nor matrigram has a released image yet.

## Which goes with which

Rows: what the deployment runs. Columns: what its users get. Only the rows
with XMPP can be made today.

| cores | XMPP chat, rooms, calls | mail in a mail program | mail in the XMPP client | Delta Chat contacts from XMPP | Delta Chat app on our own server | Matrix contacts and rooms from XMPP | a Matrix client on our own server |
|---|---|---|---|---|---|---|---|
| XMPP | yes | | | with deltagram | | with matrigram | |
| mail | | yes | | | yes | | |
| Matrix | | | | | | | yes |
| XMPP + mail | yes | yes | with deltagram 0.2 | with deltagram | yes | with matrigram | |
| XMPP + Matrix | yes | | | with deltagram | | with matrigram (below) | yes |
| mail + Matrix | | yes | | | yes | | yes |
| XMPP + mail + Matrix | yes | yes | with deltagram 0.2 | with deltagram | yes | with matrigram (below) | yes |

- **The mail core is two things at once**: an ordinary mail server, and
  the server a Delta Chat app signs in to.
- **MUX rooms are XMPP rooms.** A gateway carries its own network's groups
  as rooms of the gateway; a MUX room is not mirrored to the other side by
  itself.

## XMPP and Matrix together

Two shapes, one per domain; the two must not be mixed, since two programs
cannot both answer for `example.org` to other Matrix servers.

1. **No homeserver of our own (the default).** matrigram speaks Matrix
   federation itself and *is* the domain's Matrix server:
   `@ann:example.org` is `ann@example.org`. Nobody signs in to it with a
   Matrix client. This is the place the frame keeps for it (`MATRIGRAM=1`).
2. **A homeserver beside the XMPP server**, reached only through a
   gateway, never a shared database. The domain's Matrix name is the
   homeserver's; matrigram has a name of its own (`matrix.example.org`)
   and federates with the homeserver as with any other, so an XMPP user is
   `@ann:matrix.example.org` to Matrix and a local Matrix user is a
   contact under the gateway's component. A gateway of somebody else's
   making fits the same slot. **Planned**: not built, not run.

## Old and foreign XMPP clients

Everything above is ordinary XMPP to the client: a gateway's contact is a
roster entry, its message a `<message>` with a body, a file a link, a
group a XEP-0045 room. Conversations, monocles, Dino or Gajim get that
plain minimum without knowing our parts. What needs one of another.im's
apps is listed, client by client, in the
[interop](https://dev.another.im/another-im/interop) repository.

## What each pair of parts must share

| pair | shared |
|---|---|
| XMPP server + any gateway | a component name and secret; for some features privileges, which that gateway's page in this directory names |
| XMPP server + mail core | the mail core reaches the XMPP client port to check a password. A server that locks an address out after failed sign-ins would have to exempt the mail core's: this repository's ejabberd does so (`mod_fail2ban`: twenty in a row, but never a private address, which the mail core has); Prosody and Openfire are not settled |
| mail core + deltagram 0.2 | one pod: two unix sockets (the mail filter, the delivery of the copy) and the loopback; nothing else joins that pod |
| XMPP server + homeserver | nothing: they meet only through a gateway |
| mail core + homeserver | nothing |

## The backbone, and the holes left for another one

**Nothing of this section is built: it is design.** Today XMPP is the
backbone: accounts, the roster, rooms, push and the user's private store
live there, and every other network is reached from it through a gateway.
Matrix or mail may one day be a deployment's backbone instead. These are
the seams the parts keep to now, so that it stays a change of one side
and not a rewrite.

| seam | today, with XMPP as the backbone | the hole it leaves |
|---|---|---|
| **the frame** | a server's and a part's description say what goes with what: `needs`, `has`, `between`, `serves` ([components.md](components.md)) | it presumes XMPP in three places: `PROTOCOLS` refuses to leave it out, a deployment has one `SERVER` and that is the XMPP server, and a part's secret is an XEP-0114 component's. Another backbone is a second kind of core in the descriptions and a secret that is not a component's. |
| **who has an account, and the password** | the XMPP server; the mail core asks it at each sign-in through a small helper (name and password in; yes, no or later out) and keeps no password | the helper's question does not say "XMPP": the authority may be another core, or one identity provider that every core asks. One authority per domain, never two. |
| **an account's name** | `ann@example.org` is the JID and the mail address; the Matrix id is `@ann:example.org` | one local part per person across the cores, by one rule of allowed characters. A core that cannot carry a name refuses it; none invents another. |
| **a gateway's two halves** | a *far side* (mail, Telegram, Matrix federation) and a *backbone side* (an XEP-0114 component). deltagram's are apart, with a written protocol between them (the JSON frames of its `docs/frames.md`). Whether tackygram's and matrigram's are is for their sessions to say | the far side knows nothing of XMPP; another backbone is another backbone side speaking the same frames. A gateway whose halves are one program keeps that border inside it. |
| **a foreign contact's address** | a reversible escaping under the gateway's name | the rule is per backbone and lives in the backbone side only. |
| **what a gateway keeps for a user** | as little as it can of its own: the user's private store on the XMPP server (PEP, private storage), sealed | "the user's private store" is the interface: Matrix account data, or a folder of the mailbox, can stand behind it. |
| **rooms** | XEP-0045 rooms; MUX for rooms with channels and roles | a gateway carries a group as members, roles, history and messages, not as a MUC. MUX is an XMPP part and stays one. |
| **push** | apushd takes XEP-0357 publishes from an XMPP server, and nothing else | a second input beside that one, for another core's push source. It does not exist. |
| **names in the DNS** | `delta.`, `email.`, `telegram.`, `matrix.`, `mux.`, `upload.`, the MX | one name per part, none shared, so that a part can move to another host or another backbone without renaming the rest. |
| **the client** | another.im's apps speak XMPP and nothing else | the largest hole, and not this repository's: an app on another backbone needs that protocol in the client. Until then a Matrix or mail user uses that network's own clients. |

Rules that follow, for whoever adds a part:

1. A part names the core it needs and nothing else; it never reaches into
   another part's database or files.
2. Two cores meet only through a gateway; the one exception is the
   password question above.
3. One authority for accounts per domain, and one program answering for a
   domain in each network.
4. A gateway's far side is written and tested without the backbone,
   against a stand-in that speaks its frames.
