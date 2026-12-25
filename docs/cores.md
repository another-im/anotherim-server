# One main protocol, and transports beside it

A deployment has **one main protocol**: people's accounts, contacts and rooms
live there, and their apps speak it. The others are **transports**: a part beside
the main server carries messages between it and another network.

**Today the main one is XMPP**, always: ejabberd, Prosody or Openfire (`SERVER`).

| transport | part | what people get |
|---|---|---|
| Telegram | [tackygram](https://dev.another.im/another-im/tackygram), `TACKYGRAM=1` | their Telegram chats in their XMPP app |
| Delta Chat and mail | [deltagram](https://dev.another.im/another-im/deltagram), `DELTAGRAM=1` | Delta Chat users as contacts |
| Matrix | [matrigram](https://dev.another.im/another-im/matrigram), `MATRIGRAM=1` | people on Matrix servers as contacts |

Which of them can be had now: [not-yet.md](not-yet.md). `PROTOCOLS` names the
protocols instead of the parts; it refuses to leave `xmpp` out.

## Later

Some day a deployment may have another main protocol, and no XMPP server:

- **mail alone**: a mail server with ordinary IMAP, for Thunderbird and any other
  mail program;
- **Matrix alone**: a Matrix server (Synapse), first of all for our own tests.

Nothing of this is built, and there is no date. The parts `mailhost` and
`synapse` in `components/` only hold the place: asked for, they answer "not
available yet".

## For whoever adds a part

So that this stays possible:

1. A part says in its description what it needs of the main server (`needs=`,
   [components.md](components.md)). It does not take an XMPP server for granted.
2. Accounts, certificates, DNS records, the database, backup and single sign-on
   belong to the deployment, not to XMPP. New code for them must make sense
   without an XMPP server.
3. A transport keeps its two sides apart: the one towards its network knows
   nothing of XMPP.
4. One place holds the accounts of a domain. Everybody else asks it.
5. In each network one program answers for a domain. A gateway that is the
   domain's Matrix server cannot stand beside a Synapse of the same name.
